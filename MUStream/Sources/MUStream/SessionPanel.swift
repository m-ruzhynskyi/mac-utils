import AppKit

/// Панель угорі вікна сеансу: ПК, справжні цифри, повний екран, відключення.
final class SessionPanel: NSView {
    private let name = NSTextField(labelWithString: "")
    private let stats = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    var onFullScreen: (() -> Void)?
    var onMouse: (() -> Void)?
    var onDisconnect: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x17 / 255, blue: 0x1A / 255, alpha: 0.96).cgColor
        name.font = .systemFont(ofSize: 12.5, weight: .bold)
        name.textColor = NSColor(white: 0.94, alpha: 1)
        name.lineBreakMode = .byTruncatingTail
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        stats.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        stats.textColor = NSColor(white: 0.72, alpha: 1)
        let full = Self.button("Повний екран", color: NSColor(white: 0.94, alpha: 1), target: self, action: #selector(fullScreen))
        let mouse = Self.button("Захопити мишу", color: NSColor(white: 0.94, alpha: 1), target: self, action: #selector(captureMouse))
        mouse.toolTip = "⌃⌥⇧M — захопити й відпустити"
        let off = Self.button("Відключитися", color: NSColor(srgbRed: 1, green: 0.55, blue: 0.49, alpha: 1), target: self, action: #selector(disconnect))
        buttons = [mouse, full, off]
        let row = NSStackView(views: [name, stats, mouse, full, off])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func button(_ title: String, color: NSColor, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .accessoryBarAction
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold)])
        button.refusesFirstResponder = true
        return button
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    // Клацання по панелі не йде на картинку під нею.
    override func mouseDown(with event: NSEvent) {}

    /// Поки мишу захоплено, кнопки мишею не натиснути: замість них підказка.
    func update(name: String, stats: String, captured: Bool) {
        self.name.stringValue = name
        self.stats.stringValue = captured ? [stats, "⌃⌥⇧M — відпустити мишу"].filter { !$0.isEmpty }.joined(separator: " · ") : stats
        buttons.forEach { $0.isHidden = captured }
    }

    @objc private func captureMouse() { onMouse?() }
    @objc private func fullScreen() { onFullScreen?() }
    @objc private func disconnect() { onDisconnect?() }
}
