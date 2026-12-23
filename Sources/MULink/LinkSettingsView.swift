import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Блок «Связь с ПК» на странице «Windows-ПК» (макет: доска «Настройки»): состояние канала, связанный ПК и сопряжение
/// по коду с экрана ПК. Сам блок ничего не хранит: пара — в `LinkClient`.
package struct LinkSettingsView: View {
    @ObservedObject private var client: LinkClient
    private let defaultHost: String?
    @State private var host = ""
    @State private var code = ""
    @State private var busy = false
    @State private var result: LinkClient.PairOutcome?
    @State private var showForm = false
    @State private var renaming = false
    @State private var newName = ""
    /// Проверка адреса (только Tailscale, аудит F1) и имя узла — до ввода кода; nil — ещё проверяется.
    @State private var check: LinkTailscale.Check?

    /// `defaultHost` — адрес ПК из Moonlight (если есть), подставляется в «Адрес ПК».
    package init(client: LinkClient, defaultHost: String?) {
        self.client = client
        self.defaultHost = defaultHost
    }

    package var body: some View {
        GroupLabel(L("Связь с ПК"))
        ListCard {
            FeatureStatusRow(tone: tone, label: client.state.text, detail: detail)
            if let protection { FeatureStatusRow(tone: protection.tone, label: protection.text, detail: nil) }
            if let pair = client.pair {
                Row(pair.displayName,
                    subtitle: LinkCrypto.fingerprint(pair.pcKey).map { L("%@ · ключ %@", pair.host, $0) } ?? pair.host, systemImage: "pc") {
                    HStack(spacing: 8) {
                        if case .offline = client.state {
                            Button(L("Повторить")) { client.retryNow() }.buttonStyle(.graphite(.secondary, size: .compact))
                        }
                        Button(L("Переименовать")) { newName = pair.displayName; renaming = true }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                        Button(L("Отвязать")) { client.forget(); showForm = true }.buttonStyle(.graphite(.secondary, size: .compact))
                            .disabled(client.state == .pairing)
                    }
                }
            }
        }

        if client.pair == nil || showForm || client.state == .offline(.forgotten, retryIn: nil) {
            GroupLabel(client.pair == nil ? L("Связать с ПК") : L("Связать заново"))
            Card {
                Text(L("На ПК: значок %@ в трее → «Связать с Mac…». Появится код из 6 цифр, он действует 2 минуты.", PCAppName.current))
                    .font(DS.Font.caption).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                Text(L("Адрес ПК")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                TextField("", text: $host, prompt: Text(L("100.x.y.z или имя в Tailscale")))
                    .textFieldStyle(.graphiteMono)
                    .frame(maxWidth: 320, alignment: .leading)
                    .accessibilityLabel(L("Адрес ПК"))
                    .task(id: host) {
                        check = nil
                        let (client, typed) = (client, host)
                        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        try? await Task.sleep(for: .milliseconds(400))
                        await Self.watch({ client.pairingCheck(host: typed) }) { if check != $0 { check = $0 } }
                    }
                if let line = Self.checkLine(check) {
                    Text(line.text).font(DS.Font.caption)
                        .foregroundStyle(line.ok ? Color.dsMute : Color.dsRecInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(L("Код с ПК")).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                HStack(spacing: 10) {
                    TextField("", text: $code, prompt: Text("000000"))
                        .textFieldStyle(.graphiteMono)
                        .frame(width: 120, alignment: .leading)
                        .accessibilityLabel(L("Код с ПК"))
                        .onChange(of: code) { let digits = String(code.filter(\.isNumber).prefix(6)); if digits != code { code = digits } }
                        .onSubmit(pair)
                    Button(busy ? L("Связываю…") : L("Связать"), action: pair)
                        .buttonStyle(.graphite(.primary, size: .compact))
                        .disabled(busy || code.count != 6 || host.trimmingCharacters(in: .whitespaces).isEmpty || check?.isOK != true)
                }
                if let result {
                    Text(result.text).font(DS.Font.caption)
                        .foregroundStyle(result.isSuccess ? Color.dsText : Color.dsRecInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Footnote(L("Связь идёт напрямую Mac ↔ ПК через Tailscale, без серверов. Mac только подключается к ПК; Sunshine, AnyDesk и Tailscale Mac Utils не меняет. Общий буфер, файлы, ссылки и блокировка на ПК работают только с этим связанным Mac."))
            .onAppear { if host.isEmpty { host = client.pair?.host ?? defaultHost ?? "" } }
            .alert(L("Имя ПК на этом Mac"), isPresented: $renaming) {
                TextField(L("Например, Рабочий ПК"), text: $newName)
                Button(L("Сохранить")) { client.rename(newName) }
                Button(L("Как на ПК")) { client.rename("") }
                Button(L("Отмена"), role: .cancel) {}
            } message: {
                Text(L("Видно только на этом Mac. Пусто — имя из настроек %@ на ПК.", PCAppName.current))
            }
    }

    private func pair() {
        // Enter в поле кода — по тем же правилам, что и кнопка.
        guard !busy, code.count == 6, case let .ok(address, _) = check else { return }
        busy = true
        result = nil
        showForm = true // прежняя пара остаётся до успеха: форма и ответ не должны пропасть
        let (host, code) = (host, code)
        Task { @MainActor in
            let outcome = await client.pair(host: host, code: code, address: address)
            busy = false
            result = outcome
            if outcome.isSuccess { self.code = ""; showForm = false }
        }
    }

    /// Проверять адрес, пока не станет можно: человек включил Tailscale — «Связать» оживает сама, адрес менять не нужно.
    /// Кончается на `ok` или с отменой задачи (адрес изменили, окно закрыли).
    package static func watch(every pause: Duration = .seconds(2), _ probe: @escaping @Sendable () -> LinkTailscale.Check,
                              update: @MainActor (LinkTailscale.Check) -> Void) async {
        while !Task.isCancelled {
            let result = await Task.detached(operation: probe).value
            guard !Task.isCancelled else { return }
            await update(result)
            if result.isOK { return }
            try? await Task.sleep(for: pause)
        }
    }

    /// Строка под адресом: имя узла Tailscale, с которым Mac свяжется, или почему нельзя.
    package static func checkLine(_ check: LinkTailscale.Check?) -> (text: String, ok: Bool)? {
        guard let check else { return nil }
        if case let .ok(address, node) = check { 
            // Адрес — всегда: к нему Mac и подключится. Имя — только из обратного запроса, не то, что введено.
            return (L("Узел Tailscale: %@", node.map { "\($0) · \(address)" } ?? address), true)
        }
        return check.refusal.map { ($0, false) }
    }

    /// Защита сеанса, пока ПК на связи: v2 — защищён, старый ПК — предупреждение.
    private var protection: (tone: DS.Tone, text: String)? { Self.protection(client.isProtected) }

    package static func protection(_ isProtected: Bool?) -> (tone: DS.Tone, text: String)? {
        switch isProtected {
        case nil: return nil
        case true?: return (.success, L("Связь защищена"))
        case false?: return (.warning, L("%@ на ПК устарела — связь без защиты сеанса. Обновите %@", PCAppName.current, PCAppName.current))
        }
    }

    private var tone: DS.Tone {
        switch client.state {
        case .online: return .success
        case .connecting, .pairing: return .info
        case .notPaired: return .neutral
        case .offline(.forgotten, _), .offline(.otherPC, _), .offline(.downgraded, _): return .warning
        case .offline: return .danger
        }
    }

    private var detail: String? {
        switch client.state {
        case .notPaired: return L("Свяжите Mac с ПК один раз — дальше связь поднимается сама")
        case .online:
            guard let s = client.status else { return nil }
            return L("%@ · работает %@ · %@ %@", s.os, Self.uptime(s.uptime), s.app.isEmpty ? PCAppName.current : s.app, s.version)
        case .offline(_, let retry?) where retry > 0: return L("Повтор через %lld с", Int(retry.rounded()))
        case .connecting(let attempt) where attempt > 1: return L("Попытка %lld", attempt)
        default: return nil
        }
    }

    /// «3 ч 12 мин», «2 дн 4 ч», «45 с».
    package static func uptime(_ seconds: Int) -> String {
        let d = seconds / 86_400, h = seconds % 86_400 / 3600, m = seconds % 3600 / 60
        if d > 0 { return L("%lld дн %lld ч", d, h) }
        if h > 0 { return L("%lld ч %lld мин", h, m) }
        if m > 0 { return L("%lld мин", m) }
        return L("%lld с", seconds)
    }
}

extension LinkClient.PairOutcome {
    package var isSuccess: Bool { if case .paired = self { return true }; return false }
}
