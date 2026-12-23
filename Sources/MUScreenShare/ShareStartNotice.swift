import AppKit
import SwiftUI
import MUCore
import MUDesign

/// Кто начал трансляцию, по редким опросам (`ShareStartNotice.pollInterval`). Первый опрос — только точка отсчёта: о тех, кто показывал экран и до запуска,
/// не сообщаем. Короткий обрыв у ведущего (relay ждёт его 45 с) новой трансляцией не считается.
package struct ShareStartWatch {
    /// Сколько человека не должно быть в эфире, чтобы его появление было новой трансляцией: больше двух опросов — один мог
    /// попасть на обрыв.
    package static let gap: TimeInterval = 270
    private var seen: [String: Date]?

    package init() {}

    /// ID тех, кто начал с прошлого опроса.
    package mutating func update(live: Set<String>, now: Date = Date()) -> Set<String> {
        let before = seen
        var next = before ?? [:]
        for id in live { next[id] = now }
        seen = next.filter { now.timeIntervalSince($0.value) < Self.gap }
        guard let before else { return [] }
        return live.filter { id in before[id].map { now.timeIntervalSince($0) >= Self.gap } ?? true }
    }
}

/// «Саша показывает экран»: карточки в правом верхнем углу, без звука и без фокуса. В собственную трансляцию не попадают
/// (`ScreenShare.hiddenWindowNumbers`).
@MainActor
package final class ShareStartNotice: ObservableObject {
    package static let shared = ShareStartNotice()

    package struct Item: Identifiable, Equatable {
        package let id: String
        package let name: String
    }

    /// Каждый опрос тратит дневной лимит сервера (по запросу на человека), поэтому не чаще.
    package static let pollInterval: TimeInterval = 120
    /// Карточку не тронули — уходит сама.
    package static let lifetime: TimeInterval = 30

    @Published package private(set) var items: [Item] = []
    private var watch = ShareStartWatch()
    private var timer: Timer?
    private var panel: NSPanel?

    package var windowNumber: Int? { panel?.windowNumber }

    /// Включить или выключить вместе с функцией «Трансляция экрана».
    package func sync(enabled: Bool) {
        guard enabled != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard enabled else {
            items = []
            present()
            return
        }
        watch = ShareStartWatch()
        // Relay отвечает «кто в эфире» только на подписанный запрос. Ключ берём, лишь если его файл уже есть: опрос не должен
        // создавать ключ и вызывать запрос Связки ключей.
        if ShareHistory.statusIdentity == nil, (try? FileKeyStore.standard.load()) != nil { ShareHistory.statusIdentity = .shared }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated { ShareHistory.shared.refreshInBackground() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        ShareHistory.shared.refreshInBackground()
    }

    /// Свежий ответ сервера (фоновый опрос или открытый список истории).
    package func liveChanged(_ live: Set<String>, now: Date = Date()) {
        guard timer != nil else { return }
        let started = watch.update(live: live, now: now)
        items.removeAll { !live.contains($0.id) }
        for item in Self.toAnnounce(started, entries: ShareHistory.shared.visitedEntries, watching: ShareViewer.shared.watchingCode) { add(item) }
        present()
    }

    /// О ком сообщать: люди из истории, кроме отключённых и того, кого уже смотрим.
    package static func toAnnounce(_ started: Set<String>, entries: [ShareHistory.Entry], watching: String?) -> [Item] {
        entries.filter { started.contains($0.id) && $0.id != watching && !$0.isMuted }.map { Item(id: $0.id, name: $0.title) }
    }

    private func add(_ item: Item) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        if items.count > 3 { items.removeFirst(items.count - 3) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime) { MainActor.assumeIsolated { ShareStartNotice.shared.dismiss(item.id) } }
    }

    package func dismiss(_ id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        present()
    }

    private func present() {
        guard !items.isEmpty else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        let host = FirstMouseHostingView(rootView: ShareStartCards(items: items) { item, action in
            ShareStartNotice.shared.dismiss(item.id)
            switch action {
            case .watch: ShareViewer.shared.watch(code: item.id)
            case .later: break
            case .mute: ShareHistory.shared.setMuted(item.id, true)
            }
        })
        let size = host.fittingSize
        let panel = self.panel ?? HUDPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        if let frame = (panel.isVisible ? panel.screen : NSScreen.withMouse ?? NSScreen.main)?.visibleFrame {
            panel.setFrame(NSRect(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 16, width: size.width, height: size.height), display: true)
        }
        let isNew = self.panel == nil
        self.panel = panel
        // Имя человека: прозрачной, пока окно не исключено из картинки для зрителей своей трансляции.
        if isNew { panel.alphaValue = 0 }
        panel.orderFrontRegardlessOnScreen()
        if isNew { ScreenShare.shared.hideFromViewers { [weak panel] in panel?.alphaValue = 1 } }
    }
}

package struct ShareStartCards: View {
    package enum Action { case watch, later, mute }

    package let items: [ShareStartNotice.Item]
    package let run: (ShareStartNotice.Item, Action) -> Void

    package init(items: [ShareStartNotice.Item], run: @escaping (ShareStartNotice.Item, Action) -> Void) {
        self.items = items
        self.run = run
    }

    package var body: some View {
        VStack(spacing: DS.Space.s) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text(L("%@ показывает экран", item.name)).font(DS.Font.dialogTitle).foregroundStyle(.dsText).lineLimit(2)
                    Text(L("Можно подключиться.")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    HStack(spacing: DS.Space.s) {
                        Button(L("Смотреть")) { run(item, .watch) }.buttonStyle(.graphite(.primary, size: .compact))
                        Button(L("Не сейчас")) { run(item, .later) }.buttonStyle(.graphite(.secondary, size: .compact))
                        Button(L("Больше не сообщать")) { run(item, .mute) }.buttonStyle(.graphite(.secondary, size: .compact))
                            .accessibilityHint(L("Об этом человеке; вернуть можно в истории трансляций"))
                    }
                }
                .frame(width: 380, alignment: .leading)
                .padding(DS.Space.l)
                .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
                .accessibilityElement(children: .contain)
            }
        }
    }
}
