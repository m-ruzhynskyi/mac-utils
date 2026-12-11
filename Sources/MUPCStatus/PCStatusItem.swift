import AppKit
import Combine
import MUDesign

/// Подпись рядом со значком ПК («нет 47 мин» про свет дома): что писать, решает приложение.
package struct PCStatusItemExtra: Equatable, Sendable {
    package enum Tone: Sendable { case plain, warning, alert, muted }
    /// nil — подписи нет, но значок нужен.
    package var text: String?
    package var tone: Tone
    package var accessibility: String

    package init(text: String?, tone: Tone = .plain, accessibility: String) {
        self.text = text; self.tone = tone; self.accessibility = accessibility
    }
}

/// Значок ПК в строке меню с точкой состояния (доска «Строка меню»): зелёная — в сети, жёлтая — Sunshine не отвечает,
/// серая — пропал, нет сети на Mac или ещё проверяем. Виден, если значок включён и адрес ПК известен или есть `extra`
/// (тогда без адреса — без точки). Клик — `onClick` (приложение открывает свою панель под этим значком).
@MainActor
package final class PCStatusItem {
    private let monitor: PCStatusMonitor
    private let defaults: UserDefaults
    private var item: NSStatusItem?
    private var dot: StatusDot?
    private var observers: Set<AnyCancellable> = []
    private var defaultsObserver: NSObjectProtocol?
    package var extra: PCStatusItemExtra? {
        didSet { if extra != oldValue, !observers.isEmpty { sync() } }
    }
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

    package nonisolated static func shouldShow(iconOn: Bool, state: PCState, hasExtra: Bool = false) -> Bool {
        iconOn && (state != .noAddress || hasExtra)
    }

    private func sync() {
        guard Self.shouldShow(iconOn: PCStatusPrefs.bool(PCStatusPrefs.icon, default: true, in: defaults), state: monitor.state,
                              hasExtra: extra != nil) else {
            return remove()
        }
        if item == nil { create() }
        update()
    }

    private func create() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "MacUtilsPCStatus"
        guard let button = item.button else { return }
        button.target = handler
        button.action = #selector(ClickHandler.clicked(_:))
        dot = Self.decorate(button)
        self.item = item
    }

    private func update() {
        guard let button = item?.button else { return }
        dot?.color = Self.dotColor(monitor.state)
        dot?.isHidden = monitor.state == .noAddress
        let name = monitor.target?.name ?? L("ПК")
        var parts = monitor.state == .noAddress ? [] : ["\(name): \(PCStatusMonitor.describe(monitor.state))"]
        if let extra { parts.append(extra.accessibility) }
        let text = parts.joined(separator: ". ")
        button.toolTip = text
        button.setAccessibilityLabel(text)
        // Без подписи — место под точку справа от значка.
        item?.length = Self.show(extra, on: button) ? NSStatusItem.variableLength : 30
    }

    /// Значок ПК и место для точки состояния — для настоящей кнопки и для снимков.
    static func decorate(_ button: NSButton) -> StatusDot {
        let image = NSImage(systemSymbolName: "pc", accessibilityDescription: L("ПК"))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        let dot = StatusDot(frame: .zero)
        dot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7),
            // От левого края: справа может стоять подпись.
            dot.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 20),
            dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3),
        ])
        return dot
    }

    /// false — подписи нет.
    @discardableResult
    static func show(_ extra: PCStatusItemExtra?, on button: NSButton) -> Bool {
        guard let extra, let label = extra.text else {
            button.title = ""
            return false
        }
        button.attributedTitle = title(label, tone: extra.tone)
        return true
    }

    /// Подпись в стиле строки меню: обычный текст без заливки, цвет — только в маленьком значке перед ним.
    static func title(_ text: String, tone: PCStatusItemExtra.Tone) -> NSAttributedString {
        let size = NSFont.menuBarFont(ofSize: 0).pointSize
        // Цифры одной ширины — значок не «дышит», пока идёт счёт минут.
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                         .foregroundColor: tone == .muted ? NSColor.secondaryLabelColor : .labelColor]
        let out = NSMutableAttributedString(string: " ", attributes: attributes)
        if let (name, color) = glyph(tone),
           let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
               .withSymbolConfiguration(.init(pointSize: size - 2, weight: .semibold).applying(.init(paletteColors: [color]))) {
            let attachment = NSTextAttachment()
            attachment.image = image
            // По середине заглавных букв.
            attachment.bounds = NSRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(), width: image.size.width,
                                       height: image.size.height)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: "\u{2009}", attributes: attributes))
        }
        out.append(NSAttributedString(string: text, attributes: attributes))
        return out
    }

    /// Значок перед подписью; у обычной («свет есть столько-то») его нет.
    nonisolated static func glyph(_ tone: PCStatusItemExtra.Tone) -> (symbol: String, color: NSColor)? {
        switch tone {
        case .plain: return nil
        case .warning: return ("clock.fill", .systemOrange)
        case .alert: return ("bolt.slash.fill", .systemRed)
        case .muted: return ("bolt.fill", .secondaryLabelColor)
        }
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
final class StatusDot: NSView {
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
