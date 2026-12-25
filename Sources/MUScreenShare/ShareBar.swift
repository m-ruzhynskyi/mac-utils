import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import MUCore
import MUDesign

/// Плашка транслирующего поверх экрана: кто смотрит, рисование, источник, звук, «Скрыть», «Завершить». Зрители её не видят
/// (`ScreenShare.hiddenWindowNumbers`). Скрытая плашка исчезает целиком до конца этой трансляции; то, что эфир идёт,
/// всегда видно по значку «Эфир» в строке меню, оттуда же (и сочетанием) она возвращается.
@MainActor
package final class ShareBar: NSObject, ObservableObject {
    package static let shared = ShareBar()

    /// Что раскрыто под кнопками. Внутри плашки, а не меню: окно меню попало бы в картинку зрителям.
    package enum Section { case viewers, sound, hideHint, oneWindow }

    @Published package private(set) var section: Section?
    @Published package private(set) var hidden = false
    private var panel: NSPanel?
    private var statusItem: NSStatusItem?
    private var place: ShareBarPlace?
    /// Монитор, где плашка появилась: «Сменить экран» её за собой не тянет.
    private var home = ""
    private var drag: ShareBarDrag?
    private var changes: Set<AnyCancellable> = []

    package var windowNumber: Int? { panel?.windowNumber }

    /// Обрыв связи виден и при скрытой плашке; запросы и «Трансляция остановилась» — в своих окнах, их скрытие не касается.
    package nonisolated static func isShown(hidden: Bool, reconnecting: Bool) -> Bool { !hidden || reconnecting }

    /// Сочетание, если оно действительно работает: занято другой программой — не обещаем.
    package var hotKeyTitle: String? { HotKeyCenter.shared.active[HotKeyID.shareBar]?.title }

    // MARK: Трансляция началась и закончилась

    package func begin() {
        end()
        HotKeyCenter.shared.register(id: HotKeyID.shareBar, keyCode: kVK_ANSI_B, modifiers: controlKey | optionKey) {
            AppRouter.shared.runHotKey(HotKeyID.shareBar)
        }
        place = ShareBarPlace.decode(UserDefaults.standard.data(forKey: Pref.shareBarPlace))
        makePanel()
        makeStatusItem()
        let share = ScreenShare.shared
        // @Published сообщает до изменения: размер и меню — на следующем проходе, когда содержимое уже новое.
        for change in [share.$reconnecting.map { _ in () }.eraseToAnyPublisher(), share.$audience.map { _ in () }.eraseToAnyPublisher(),
                       share.$watchers.map { _ in () }.eraseToAnyPublisher(), ShareRequestQueue.shared.$items.map { _ in () }.eraseToAnyPublisher(),
                       share.$reconnectAttempt.map { _ in () }.eraseToAnyPublisher()] {
            change.sink { DispatchQueue.main.async { MainActor.assumeIsolated { ShareBar.shared.refresh() } } }.store(in: &changes)
        }
        // Монитор отключили или поменяли масштаб. Второй раз — когда система закончит переставлять окна сама.
        let screens = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in () }
        screens.merge(with: screens.delay(for: .milliseconds(700), scheduler: DispatchQueue.main))
            .sink { DispatchQueue.main.async { MainActor.assumeIsolated { ShareBar.shared.screensChanged() } } }.store(in: &changes)
        refresh()
    }

    package func end() {
        changes = []
        drag = nil
        HotKeyCenter.shared.unregister(id: HotKeyID.shareBar)
        panel?.orderOut(nil)
        panel = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        section = nil
        hidden = false
    }

    // MARK: Скрыть и вернуть

    /// Кнопка «Скрыть». Первый раз — сначала показать, как вернуть.
    package func hide() {
        guard UserDefaults.standard.bool(forKey: Pref.shareBarHideExplained) else { return open(.hideHint) }
        section = nil
        hidden = true
        refresh()
    }

    package func confirmHide() {
        UserDefaults.standard.set(true, forKey: Pref.shareBarHideExplained)
        hide()
    }

    package func show() {
        section = nil
        hidden = false
        refresh()
    }

    /// Сочетание клавиш: скрытая — вернуть, видимая — скрыть.
    package func toggle() {
        guard ScreenShare.shared.isLive else { return }
        hidden ? show() : hide()
    }

    package func open(_ section: Section?) {
        self.section = section
        relayout()
    }

    // MARK: Кнопки

    package func draw() {
        // Окно захватывается отдельно от экрана: рисунок поверх него зрители не увидят — говорим сразу.
        guard ScreenShare.shared.broadcastScreen != nil else { return open(.oneWindow) }
        section = nil
        relayout()
        AppRouter.shared.drawOnScreen(ScreenShare.shared.broadcastScreen)
    }

    package func showWholeScreenAndDraw() {
        open(nil)
        Task {
            guard await ScreenShare.shared.showWholeScreen() else {
                Toast.show(L("Не получилось переключить монитор"), symbol: "exclamationmark.triangle.fill", tint: .orange)
                return
            }
            draw()
        }
    }

    /// Идёт рисование: холст накрывает экран, плашка и запросы должны быть над ним, иначе на них не нажать.
    package func drawingChanged(_ active: Bool) {
        let level: NSWindow.Level = active ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1) : .statusBar
        panel?.level = level
        ShareRequestQueue.shared.setLevel(level)
        ScreenShare.shared.refreshVideoFilter()
    }

    // MARK: Окно

    private func makePanel() {
        guard let screen = currentScreen else { return }
        home = ShareBarPlace.key(screen)
        let host = FirstMouseHostingView(rootView: ShareBarContent())
        guard let frame = frame(for: host.fittingSize) else { return }
        let panel = HUDPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = false // тянет ShareBarDragArea: держит край и помнит место
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        self.panel = panel
    }

    private func refresh() {
        guard let panel else { return }
        if Self.isShown(hidden: hidden, reconnecting: ScreenShare.shared.reconnecting) {
            if !panel.isVisible {
                // Прозрачной — пока окно не исключено из картинки для зрителей.
                panel.alphaValue = 0
                panel.orderFrontRegardlessOnScreen()
                ScreenShare.shared.hideFromViewers { [weak panel] _ in panel?.alphaValue = 1 }
            }
        } else if panel.isVisible {
            panel.orderOut(nil)
        }
        statusItem?.menu = menu()
        relayout()
    }

    private var currentScreen: NSScreen? { ScreenShare.shared.broadcastScreen ?? NSScreen.withMouse ?? NSScreen.main }

    /// Монитора, где стояла, сейчас нет — то же место на мониторе эфира; вернётся монитор — вернётся и плашка.
    private func frame(for size: NSSize) -> NSRect? {
        let key = place?.screen ?? home
        guard let screen = NSScreen.screens.first(where: { ShareBarPlace.key($0) == key }) ?? currentScreen else { return nil }
        let area = screen.visibleFrame
        return (place ?? .standard(screen: key, area: area)).frame(size: size, area: area)
    }

    private func screensChanged() {
        drag = nil
        relayout()
    }

    // MARK: Перетаскивание

    func dragBegan(at mouse: NSPoint) {
        guard let panel else { return }
        drag = ShareBarDrag(mouse: mouse, frame: panel.frame)
    }

    func dragMoved(to mouse: NSPoint) {
        guard let drag, let panel, let screen = NSScreen.withMouse ?? panel.screen else { return }
        let moved = drag.place(mouse: mouse, screen: ShareBarPlace.key(screen), area: screen.visibleFrame)
        place = moved
        panel.setFrame(moved.frame(size: panel.frame.size, area: screen.visibleFrame), display: true)
    }

    func dragEnded() {
        guard drag != nil else { return }
        drag = nil
        if let place, let data = try? JSONEncoder().encode(place) { UserDefaults.standard.set(data, forKey: Pref.shareBarPlace) }
    }

    /// Размер — по содержимому; верхний край и середина на месте, чтобы плашка не прыгала.
    private func relayout() {
        DispatchQueue.main.async { MainActor.assumeIsolated {
            guard let panel = ShareBar.shared.panel, let host = panel.contentView else { return }
            host.invalidateIntrinsicContentSize()
            host.layoutSubtreeIfNeeded()
            guard let frame = ShareBar.shared.frame(for: host.fittingSize), frame != panel.frame else { return }
            panel.setFrame(frame, display: true)
        } }
    }

    // MARK: Значок «Эфир» в строке меню

    private func makeStatusItem() {
        guard ScreenOutput.mayShow("Значок «Эфир»") else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "MacUtilsShareLive"
        let title = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuBarFont(ofSize: 10)])
        title.append(NSAttributedString(string: L("Эфир"), attributes: [.font: NSFont.menuBarFont(ofSize: 0)]))
        item.button?.attributedTitle = title
        item.button?.toolTip = L("Ваш экран транслируется")
        item.button?.setAccessibilityLabel(L("Ваш экран транслируется"))
        statusItem = item
    }

    package func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let key = hotKeyTitle.map { " (\($0))" } ?? ""
        if hidden { add(L("Показать плашку") + key, #selector(menuShow)) } else { add(L("Скрыть плашку") + key, #selector(menuHide)) }
        let requests = ShareRequestQueue.shared.items.count
        if requests > 0 { add(L("Запросов: %lld", requests), #selector(menuRequests)) }
        menu.addItem(.separator())
        add(L("Завершить трансляцию"), #selector(menuStop))
        return menu
    }

    @objc private func menuShow() { show() }
    @objc private func menuHide() { hide() }
    @objc private func menuRequests() { ShareRequestQueue.shared.show() }
    @objc private func menuStop() { ScreenShare.shared.stop() }
}

/// Плашка с данными трансляции.
private struct ShareBarContent: View {
    @ObservedObject private var share = ScreenShare.shared
    @ObservedObject private var queue = ShareRequestQueue.shared
    @ObservedObject private var bar = ShareBar.shared

    var body: some View {
        if case .live(let code, let viewers) = share.state {
            ShareBarView(code: code, viewers: viewers, names: share.watchers, requests: queue.items.count,
                         attempt: share.reconnecting ? share.reconnectAttempt : nil, section: bar.section, hotKey: bar.hotKeyTitle,
                         soundOn: UserDefaults.standard.bool(forKey: Pref.shareAudio)) { action in
                switch action {
                case .draw: bar.draw()
                case .section(let section): bar.open(bar.section == section ? nil : section)
                case .changeSource: bar.open(nil); share.changeSource()
                case .hide: bar.hide()
                case .confirmHide: bar.confirmHide()
                case .closeSection: bar.open(nil)
                case .wholeScreen: bar.showWholeScreenAndDraw()
                case .copy: share.copyCode()
                case .requests: queue.show()
                case .stop: share.stop()
                }
            }
        } else {
            Color.clear.frame(width: 10, height: 10)
        }
    }
}

/// Вид плашки: значения готовые, без модели (снимки интерфейса). Без `.help`: подсказка — отдельное окно, её увидели бы зрители.
/// `attempt` — номер попытки, когда связь пропала.
package struct ShareBarView: View {
    package enum Action { case draw, section(ShareBar.Section), changeSource, hide, confirmHide, closeSection, wholeScreen, copy, requests, stop }

    package let code: String
    package let viewers: Int
    package var names: [String] = []
    package var requests = 0
    package var attempt: Int?
    package var section: ShareBar.Section?
    package var hotKey: String?
    package var soundOn = true
    package var demo = false
    package let run: (Action) -> Void

    package init(code: String, viewers: Int, names: [String] = [], requests: Int = 0, attempt: Int? = nil, section: ShareBar.Section? = nil,
                 hotKey: String? = nil, soundOn: Bool = true, demo: Bool = false, run: @escaping (Action) -> Void) {
        self.code = code
        self.viewers = viewers
        self.names = names
        self.requests = requests
        self.attempt = attempt
        self.section = section
        self.hotKey = hotKey
        self.soundOn = soundOn
        self.demo = demo
        self.run = run
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                PulsingDot(color: attempt == nil ? .dsRec : DS.Tone.warning.text).allowsHitTesting(false)
                if let attempt {
                    Text(L("Нет связи. Пробую снова, %lld из %lld", attempt, ShareHostReconnect.delays.count)).font(DS.Font.bodyStrong).foregroundStyle(.dsText).allowsHitTesting(false)
                } else {
                    Text(L("Вас видят: %lld", viewers)).font(DS.Font.bodyStrong).foregroundStyle(.dsText).allowsHitTesting(false)
                    if requests > 0 { button(L("Запросов: %lld", requests), .primary, .requests).accessibilityHint(L("Показать запросы на подключение")) }
                    button(L("Рисовать"), requests > 0 ? .secondary : .primary, .draw)
                    button(L("Зрители"), .secondary, .section(.viewers))
                    button(L("Сменить экран"), .secondary, .changeSource).accessibilityHint(L("Показать другой экран или окно"))
                    button(L("Звук"), .secondary, .section(.sound))
                    button(L("Скрыть"), .secondary, .hide).accessibilityHint(L("Убрать плашку с экрана, трансляция продолжится"))
                }
                button(L("Завершить"), .danger, .stop)
            }
            .fixedSize()
            if attempt == nil, let section { details(section) }
        }
        .padding(DS.Space.s)
        .padding(.leading, DS.Space.xs)
        .background(ShareBarDragArea())
        .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1).allowsHitTesting(false))
    }

    private func button(_ title: String, _ kind: GraphiteButtonStyle.Kind, _ action: Action) -> some View {
        Button(title) { run(action) }.buttonStyle(.graphite(kind, size: .compact))
    }

    @ViewBuilder private func details(_ section: ShareBar.Section) -> some View {
        switch section {
        case .viewers:
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack(spacing: DS.Space.s) {
                    Text(L("Ваш ID")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    Text(ShareCode.display(code)).font(DS.Font.mono(13, relativeTo: .caption)).foregroundStyle(.dsText)
                    button(L("Скопировать"), .secondary, .copy)
                }
                if names.isEmpty {
                    Text(L("Пока никто не смотрит.")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
                ForEach(Array(names.prefix(12).enumerated()), id: \.offset) { Text($0.element).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1) }
            }
            .padding(.bottom, DS.Space.xs)
        case .sound:
            Group {
                if soundOn {
                    MutedAppsList(demo: demo)
                } else {
                    Text(L("Звук не передаётся: он выключен в настройках трансляции.")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
            }
            .frame(width: 560, alignment: .leading)
        case .hideHint:
            card(L("Скрыть плашку?"),
                 hotKey.map { L("Трансляция продолжится. Вернуть плашку: значок «Эфир» в строке меню или %@.", $0) }
                    ?? L("Трансляция продолжится. Вернуть плашку: значок «Эфир» в строке меню."),
                 yes: L("Скрыть"), .confirmHide, no: L("Не скрывать"))
        case .oneWindow:
            card(L("Зрители не увидят рисунок"), L("Вы показываете одно окно. Чтобы рисовать для зрителей, покажите весь экран."),
                 yes: L("Показать весь экран"), .wholeScreen, no: L("Не рисовать"))
        }
    }

    private func card(_ title: String, _ text: String, yes: String, _ action: Action, no: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).font(DS.Font.dialogTitle).foregroundStyle(.dsText).allowsHitTesting(false)
            Text(text).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true).allowsHitTesting(false)
            HStack(spacing: DS.Space.s) {
                button(yes, .primary, action)
                button(no, .secondary, .closeSection)
            }
        }
        .frame(width: 460, alignment: .leading)
        .padding(.bottom, DS.Space.xs)
    }
}
