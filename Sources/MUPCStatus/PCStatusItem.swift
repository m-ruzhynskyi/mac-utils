import AppKit
import Combine
import MUDesign

/// Значок ПК в строке меню с точкой состояния (доска «Строка меню»): зелёная — в сети, жёлтая — Sunshine не отвечает,
/// серая — пропал, нет сети на Mac или ещё проверяем. Виден, только если значок включён и адрес ПК известен.
/// Клик — `onClick` (приложение открывает поповер Mac Utils на вкладке «ПК» под этим значком).
@MainActor
package final class PCStatusItem {
    private let monitor: PCStatusMonitor
    private let defaults: UserDefaults
    private var item: NSStatusItem?
    private var dot: StatusDot?
    private var observers: Set<AnyCancellable> = []
    private var defaultsObserver: NSObjectProtocol?
    private let handler = ClickHandler()

    package var onClick: ((NSStatusBarButton) -> Void)? {
        get { handler.onClick }
        set { handler.onClick = newValue }
    }

    /// Кнопка значка (для поповера под ним); nil — значка нет.
    package var button: NSStatusBarButton? { item?.button }

    package init(monitor: PCStatusMonitor, defaults: UserDefaults = .standard) {
        self.monitor = monitor
        self.defaults = defaults
    }

    /// Начать следить: состояние ПК и настройка значка.
    package func start() {
        monitor.$state.combineLatest(monitor.$target)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } }
            .store(in: &observers)
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        sync()
    }

    package func stop() {
        observers.removeAll()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        remove()
    }

    package nonisolated static func shouldShow(iconOn: Bool, state: PCState) -> Bool { iconOn && state != .noAddress }

    private func sync() {
        guard Self.shouldShow(iconOn: PCStatusPrefs.bool(PCStatusPrefs.icon, default: true, in: defaults), state: monitor.state) else {
            return remove()
        }
        if item == nil { create() }
        update()
    }

    private func create() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "MacUtilsPCStatus"
        guard let button = item.button else { return }
        let image = NSImage(systemSymbolName: "pc", accessibilityDescription: "ПК")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.target = handler
        button.action = #selector(ClickHandler.clicked(_:))
        let dot = StatusDot(frame: .zero)
        dot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7),
            dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
            dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3),
        ])
        // Место под точку справа от значка.
        item.length = 30
        self.dot = dot
        self.item = item
    }

    private func update() {
        guard let button = item?.button else { return }
        dot?.color = Self.dotColor(monitor.state)
        let name = monitor.target?.name ?? "ПК"
        let text = "\(name): \(PCStatusMonitor.describe(monitor.state))"
        button.toolTip = text
        button.setAccessibilityLabel(text)
    }

    package nonisolated static func dotColor(_ state: PCState) -> NSColor {
        switch state {
        case .online: return .systemGreen
        case .sunshineDown: return .systemYellow
        case .gone, .macOffline, .tailscaleOff, .checking, .noAddress: return .systemGray
        }
    }

    private func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        dot = nil
    }
}

/// Точка состояния: цвет пересчитывается при смене светлой и тёмной темы (системные цвета зависят от вида).
private final class StatusDot: NSView {
    var color: NSColor = .systemGray { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 3.5
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // Внутри updateLayer текущий вид — вид этого окна: cgColor берётся для него.
        layer?.backgroundColor = color.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
private final class ClickHandler: NSObject {
    var onClick: ((NSStatusBarButton) -> Void)?
    @objc func clicked(_ sender: NSStatusBarButton) { onClick?(sender) }
}
