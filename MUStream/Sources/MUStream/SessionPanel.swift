import AppKit

/// Панель угорі вікна сеансу: ПК, справжні цифри, повний екран, відключення.
final class SessionPanel: NSView {
    private let name = NSTextField(labelWithString: "")
    private let stats = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    var onFullScreen: (() -> Void)?
    var onMouse: (() -> Void)?
    var onDisconnect: (() -> Void)?
    /// «Скасувати» передачу файлів (рядок прогресу від Mac Utils).
    var onCancelFiles: (() -> Void)?
    private let filesText = NSTextField(labelWithString: "")
    private let filesBar = NSProgressIndicator()
    private var filesCancel: NSButton!
    private var filesRow: NSStackView!
    /// Рядок прогресу показано: панель тоді не ховається.
    var showsFiles: Bool { !filesRow.isHidden }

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
        let top = NSStackView(views: [name, stats, mouse, full, off])
        top.spacing = 10
        filesText.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        filesText.textColor = NSColor(white: 0.85, alpha: 1)
        filesText.lineBreakMode = .byTruncatingMiddle
        filesText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filesBar.style = .bar
        filesBar.controlSize = .small
        filesBar.minValue = 0
        filesBar.maxValue = 1
        filesBar.widthAnchor.constraint(equalToConstant: 120).isActive = true
        filesCancel = Self.button("Скасувати", color: NSColor(srgbRed: 1, green: 0.55, blue: 0.49, alpha: 1), target: self, action: #selector(cancelFiles))
        filesRow = NSStackView(views: [filesText, filesBar, filesCancel])
        filesRow.spacing = 10
        filesRow.isHidden = true
        let row = NSStackView(views: [top, filesRow])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 4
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

    /// Прогрес передачі файлів від Mac Utils; `text == nil` — сховати.
    func files(text: String?, fraction: Double?, cancel: Bool) {
        filesRow.isHidden = text == nil
        filesText.stringValue = text ?? ""
        filesBar.isIndeterminate = fraction == nil
        if let fraction { filesBar.doubleValue = fraction } else { filesBar.startAnimation(nil) }
        filesCancel.isHidden = !cancel
    }

    @objc private func cancelFiles() { onCancelFiles?() }
    @objc private func captureMouse() { onMouse?() }
    @objc private func fullScreen() { onFullScreen?() }
    @objc private func disconnect() { onDisconnect?() }
}

/// Підказка внизу вікна, поки над ним тягнуть файли: куди вони підуть (текст від Mac Utils).
final class DropHint: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x17 / 255, blue: 0x1A / 255, alpha: 0.94).cgColor
        layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = NSColor(white: 0.94, alpha: 1)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: 16),
                                     label.topAnchor.constraint(equalTo: topAnchor, constant: 9), bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: 9)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Мишу й перетягування пропускає до картинки під собою.
    override func hitTest(_: NSPoint) -> NSView? { nil }

    var text: String? { isHidden ? nil : label.stringValue }

    func show(_ text: String?) {
        label.stringValue = text ?? ""
        isHidden = text == nil
    }
}
