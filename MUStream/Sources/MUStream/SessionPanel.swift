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
    private var top: NSStackView!, row: NSStackView!
    private var nameWidth: NSLayoutConstraint!, barWidth: NSLayoutConstraint!
    /// Кнопки з їхніми назвами й кольорами: шрифт перебудовується з масштабом.
    private var titled: [(NSButton, String, NSColor)] = []
    /// Масштаб плашки. На весь екран MU Stream вмикає режим 1:1 (1280×832 pt замість 1710×1112 pt): точки там більші,
    /// і плашка в тих самих точках виросла б у 1,34 раза. Вікно ставить відношення режимів — плашка фізично та сама.
    var scale: CGFloat = 1 {
        didSet { if scale != oldValue { applyScale() } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x17 / 255, blue: 0x1A / 255, alpha: 0.96).cgColor
        name.textColor = NSColor(white: 0.94, alpha: 1)
        name.lineBreakMode = .byTruncatingTail
        nameWidth = name.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
        nameWidth.isActive = true
        stats.textColor = NSColor(white: 0.72, alpha: 1)
        let full = button("Повний екран", color: NSColor(white: 0.94, alpha: 1), action: #selector(fullScreen))
        let mouse = button("Захопити мишу", color: NSColor(white: 0.94, alpha: 1), action: #selector(captureMouse))
        mouse.toolTip = "⌃⌥⇧M — захопити й відпустити"
        let off = button("Відключитися", color: NSColor(srgbRed: 1, green: 0.55, blue: 0.49, alpha: 1), action: #selector(disconnect))
        buttons = [mouse, full, off]
        top = NSStackView(views: [name, stats, mouse, full, off])
        filesText.textColor = NSColor(white: 0.85, alpha: 1)
        filesText.lineBreakMode = .byTruncatingMiddle
        filesText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filesBar.style = .bar
        filesBar.controlSize = .small
        filesBar.minValue = 0
        filesBar.maxValue = 1
        barWidth = filesBar.widthAnchor.constraint(equalToConstant: 120)
        barWidth.isActive = true
        filesCancel = button("Скасувати", color: NSColor(srgbRed: 1, green: 0.55, blue: 0.49, alpha: 1), action: #selector(cancelFiles))
        filesRow = NSStackView(views: [filesText, filesBar, filesCancel])
        filesRow.isHidden = true
        row = NSStackView(views: [top, filesRow])
        row.orientation = .vertical
        row.alignment = .leading
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
        applyScale()
    }

    /// Шрифти, відступи й ширини — від масштабу; за 1 — як завжди.
    private func applyScale() {
        let k = scale
        name.font = .systemFont(ofSize: 12.5 * k, weight: .bold)
        stats.font = .monospacedDigitSystemFont(ofSize: 12.5 * k, weight: .medium)
        filesText.font = .monospacedDigitSystemFont(ofSize: 12 * k, weight: .medium)
        for (button, title, color) in titled {
            button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 12.5 * k, weight: .semibold)])
            // Рамка кнопки не масштабується шрифтом: менша плашка — менший розмір елемента, інакше кнопки її розпирають.
            button.controlSize = k < 0.8 ? .mini : k < 0.95 ? .small : .regular
        }
        nameWidth.constant = 220 * k
        barWidth.constant = 120 * k
        top.spacing = 10 * k
        filesRow.spacing = 10 * k
        row.spacing = 4 * k
        row.edgeInsets = NSEdgeInsets(top: 6 * k, left: 16 * k, bottom: 6 * k, right: 8 * k)
        needsLayout = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Кнопка панелі; шрифт ставить `applyScale`.
    private func button(_ title: String, color: NSColor, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .accessoryBarAction
        button.refusesFirstResponder = true
        titled.append((button, title, color))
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
