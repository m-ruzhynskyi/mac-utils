import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUFeatureCatalog

/// «Поиск функций ⌃⌥⌘K» (экран e макета): строки — `FeaturePalette` (MUFeatureCatalog), действия — здесь.
@MainActor
final class FeaturePaletteModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { refresh() } } }
    @Published private(set) var result = FeatureSearch.Result(sections: [], available: [])
    @Published private(set) var rows: [FeaturePalette.Row] = []
    @Published var selection: Int?
    /// Выключенная функция, у которой раскрыто «macOS спросит: …» (↩ ещё раз — включить и разрешить).
    @Published var expanded: String?
    /// Каждый показ палитры — курсор в поле (панель переиспользуется, `onAppear` — только в первый раз).
    @Published private(set) var focusRequest = 0
    var close: () -> Void = {}

    /// Открыть раздел настроек (тесты подменяют).
    static var openSection: (SettingsSection) -> Void = { SettingsWindowController.shared.show(section: $0) }
    /// Строки-действия функций (этап ③: «Подключиться к …») и их выполнение. Тесты подменяют.
    static var actions: () -> [FeaturePalette.Action] = { PCRemoteCenter.paletteActions() }
    static var runAction: (String) -> Void = { PCRemoteCenter.runPaletteAction($0) }

    init(query: String = "") {
        self.query = query
        refresh()
    }

    func reset() {
        query = ""
        refresh()
        focusRequest += 1
    }

    func refresh() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        result = trimmed.isEmpty ? FeatureSearch.Result(sections: [], available: [])
            : FeatureSearch.ranked(SettingsSearch.results(trimmed), query: trimmed, catalog: FeatureGlue.catalog)
        rows = FeaturePalette.rows(result, actions: trimmed.isEmpty ? [] : FeaturePalette.actions(Self.actions(), query: trimmed))
        selection = rows.isEmpty ? nil : 0
        expanded = nil
    }

    func move(_ step: Int) {
        selection = FeaturePalette.move(selection, by: step, count: rows.count)
        expanded = nil
    }

    /// ↩ (или ⌘↩ — только описание) на выбранной строке.
    func activateSelection(command: Bool) {
        guard let selection, rows.indices.contains(selection) else { return }
        activate(rows[selection], command: command)
    }

    func activate(_ row: FeaturePalette.Row, command: Bool = false) {
        var missing: [FeaturePermission] = []
        if case .feature(let id) = row { missing = FeatureGlue.missingPermissions(id) }
        let confirmed = expanded != nil && row == .feature(expanded!)
        switch FeaturePalette.activation(row, command: command, missing: missing, confirmed: confirmed) {
        case .open(let section):
            close()
            Self.openSection(section)
        case .run(let id):
            close()
            Self.runAction(id)
        case .enable(let id):
            close()
            // Сначала включить, потом её страница — без мелькания «Функция выключена».
            FeatureGlue.enableFromSearch(id)
            Self.openSection(Self.page(of: id))
        case .confirmPermissions(let id):
            if let index = rows.firstIndex(of: row) { selection = index }
            expanded = id
        case .describe(let id):
            close()
            FeatureFocus.shared.id = FeatureGlue.catalog.feature(id)?.section == nil ? id : nil
            Self.openSection(Self.page(of: id))
        }
    }

    /// Страница функции; у функции без своей страницы — каталог (с подсветкой карточки).
    static func page(of id: String) -> SettingsSection {
        FeatureGlue.catalog.feature(id)?.settingsSection ?? .features
    }
}

/// Окно палитры: над всеми, по центру сверху, закрывается по Esc и когда уходит фокус.
@MainActor
final class FeaturePaletteWindow: NSObject, NSWindowDelegate {
    static let shared = FeaturePaletteWindow()
    static let size = NSSize(width: 640, height: 440)

    let model = FeaturePaletteModel()
    private var panel: NSPanel?
    private var monitor: Any?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { if isVisible { close() } else { show() } }

    func show() {
        guard ScreenOutput.mayShow("Поиск функций") else { return }
        model.reset()
        model.close = { [weak self] in self?.close() }
        let panel = self.panel ?? makePanel()
        panel.title = L("Поиск функций")  // при каждом показе: язык мог смениться
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - Self.size.width / 2, y: frame.maxY - frame.height * 0.22 - Self.size.height))
        }
        ScreenOutput.activateApp()
        panel.makeKeyAndOrderFrontOnScreen("Поиск функций")
        installKeys()
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { panel.standardWindowButton($0)?.isHidden = true }
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: FeaturePaletteView(model: model, focusOnAppear: true).followsAppLanguage())
        panel.setContentSize(Self.size)
        self.panel = panel
        return panel
    }

    /// Стрелки, ↩, ⌘↩ и Esc — пока палитра в фокусе (поле ввода их не использует).
    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, event.window === panel else { return event }
                // Незавершённый ввод (японский, китайский…): ↩ и стрелки — ему, а не палитре.
                if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
                switch Int(event.keyCode) {
                case 126: self.model.move(-1)
                case 125: self.model.move(1)
                case 36, 76: self.model.activateSelection(command: event.modifierFlags.contains(.command))
                case 53: if self.model.expanded != nil { self.model.expanded = nil } else { self.close() }
                default: return event
                }
                return nil
            }
        }
    }
}
