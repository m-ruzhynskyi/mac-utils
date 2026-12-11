import AppKit
import SwiftUI
import MUCore
import MUDesign

/// Итог отправки ссылки на ПК (приложение переводит итог MU Link).
package enum PCLinkSendResult: Equatable, Sendable {
    case done
    case notConnected
    case unsupported
    case noAnswer
    case failed(String)
}

/// Ссылки Mac → ПК (MOON-5): «Открыть на ПК» из службы macOS, ⌥⌘O на выделенной ссылке и поле на странице «Windows-ПК».
/// Открытие ссылок на ПК выключено, пока ПК не связан. Уведомления — тосты Mac Utils.
@MainActor
package final class PCLinkService: ObservableObject {
    package static let shared = PCLinkService()

    /// ПК связан (пара есть) — функция доступна; на связи ли он сейчас — `online`.
    @Published package private(set) var linked = false
    @Published package private(set) var online = false
    /// Ссылок ждут ПК («Открыть, когда вернётся»).
    @Published package private(set) var waiting = 0

    /// Отправить ссылку (уже проверенную) по MU Link.
    package var send: (String) async -> PCLinkSendResult = { _ in .notConnected }
    /// Тост; в тестах подменяется.
    package var toast: (String, Bool, Toast.Action?) -> Void = { text, ok, action in
        _ = Toast.show(text, symbol: ok ? "safari" : "exclamationmark.triangle.fill", tint: ok ? .green : .orange, action: action)
    }
    package var now: () -> Date = Date.init

    private var queue = PCLinkQueue()
    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    package var enabled: Bool { defaults.object(forKey: Pref.pcLinks) as? Bool ?? true }
    /// Можно ли сейчас предлагать «Открыть на ПК» (служба, ⌥⌘O, поле).
    package var available: Bool { enabled && linked }

    /// Связь с ПК: от приложения. ПК вернулся — уходят ждущие ссылки.
    package func update(linked: Bool, online: Bool) {
        let cameOnline = online && !self.online
        self.linked = linked
        self.online = online
        if !linked { queue = PCLinkQueue(); waiting = 0 }
        if cameOnline { Task { await flushQueue() } }
    }

    /// Открыть ссылку на ПК: проверка, отправка, тост. Возвращает итог (для поля и тестов).
    @discardableResult
    package func open(_ raw: String) async -> PCLinkSendResult? {
        guard available else {
            toast(enabled ? L("Сначала свяжите ПК — «Windows-ПК» в настройках") : L("Ссылки на ПК выключены в настройках"), false, nil)
            return nil
        }
        let url: String
        switch PCLinkRules.parse(raw) {
        case .success(let u): url = u
        case .failure(let problem):
            Log.moonlight.info("ссылка на ПК: не отправлена — \(String(describing: problem), privacy: .public)")
            toast(problem.text, false, nil)
            return nil
        }
        let result = await send(url)
        Log.moonlight.info("ссылка на ПК (\(PCLinkService.hostOf(url), privacy: .public)): \(String(describing: result), privacy: .public)")
        switch result {
        case .done:
            toast(L("Открыто на ПК — %@", PCLinkService.hostOf(url)), true, nil)
        case .notConnected:
            toast(L("ПК не на связи"), false, Toast.Action(title: L("Открыть, когда вернётся")) { [weak self] in self?.enqueue(url) })
        case .unsupported:
            toast(L("%@ на ПК не умеет открывать ссылки — обновите его", PCAppName.current), false, nil)
        case .noAnswer:
            toast(L("ПК не подтвердил — ссылка могла не открыться"), false, nil)
        case .failed(let why):
            toast(why == "bad-url" ? L("ПК не принял ссылку: только http и https") : (why == "disabled" ? L("Открытие ссылок выключено в %@ на ПК", PCAppName.current) : L("ПК не открыл ссылку (%@)", why)), false, nil)
        }
        return result
    }

    package func enqueue(_ url: String) {
        queue.add(url, at: now())
        waiting = queue.count
        Log.moonlight.info("ссылка на ПК: ждёт ПК (\(self.waiting, privacy: .public))")
    }

    private func flushQueue() async {
        let urls = queue.drain(now: now())
        waiting = 0
        guard !urls.isEmpty else { return }
        var opened = 0
        for url in urls where await send(url) == .done { opened += 1 }
        toast(opened == urls.count ? L("ПК вернулся — открыто ссылок: %lld", opened) : L("ПК вернулся — открыто %lld из %lld", opened, urls.count), opened == urls.count, nil)
    }

    /// Для журнала и тоста — только хост, без пути и параметров.
    package nonisolated static func hostOf(_ url: String) -> String { URL(string: url)?.host ?? L("ссылка") }
}

/// Поле «Открыть ссылку на ПК» (макет: вкладка «ПК» строки меню и страница «Windows-ПК»).
package struct PCLinkField: View {
    @ObservedObject var service: PCLinkService
    @State private var text = ""
    @State private var sending = false

    package init(service: PCLinkService) { self.service = service }

    package var body: some View {
        HStack(spacing: DS.Space.s) {
            TextField(L("Вставьте ссылку"), text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(open)
                .accessibilityLabel(L("Ссылка для ПК"))
            Button(L("Открыть"), action: open)
                .buttonStyle(.graphite(.secondary))
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || sending || !service.available)
        }
        .disabled(!service.available)
    }

    private func open() {
        let value = text
        sending = true
        Task { @MainActor in
            if await service.open(value) == .done { text = "" }
            sending = false
        }
    }
}
