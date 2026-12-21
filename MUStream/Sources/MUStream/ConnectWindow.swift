import AppKit
import MUStreamCore

/// Вікно прототипу: адреса ПК і параметри. У готовій версії їх передаватиме Mac Utils.
final class ConnectWindow: NSWindow {
    private let host = NSTextField(), size = NSPopUpButton(), fps = NSPopUpButton(), bitrate = NSPopUpButton(), codec = NSPopUpButton(), mode = NSPopUpButton()
    private let yuv = NSButton(checkboxWithTitle: "Чіткий кольоровий текст (4:4:4)", target: nil, action: nil)
    private let keys = NSButton(checkboxWithTitle: "Клавіатура Mac: ⌘C → Ctrl+C", target: nil, action: nil)
    private let sound = NSButton(checkboxWithTitle: "Звук", target: nil, action: nil)
    private var sizes: [(Int, Int)] = []
    var onConnect: ((String, StreamSettings) -> Void)?
    var onForget: ((String) -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 380), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        title = "MU Stream — прототип"
        isReleasedWhenClosed = false
        host.placeholderString = "Адреса ПК"
        host.setAccessibilityLabel("Адреса ПК")
        fps.addItems(withTitles: ["30", "60", "120"])
        bitrate.addItems(withTitles: ["Авто"] + Self.rates.map { "\($0) Мбіт/с" })
        for control in [size, fps] as [NSControl] + [yuv] { (control.target, control.action) = (self, #selector(refreshAuto)) }
        codec.addItems(withTitles: ["Авто", "HEVC", "H.264"])
        mode.addItems(withTitles: ["Вікно", "Повний екран", "Поверх усього екрана"])
        let connect = NSButton(title: "Підключитися", target: self, action: #selector(connectPressed))
        connect.keyEquivalent = "\r"
        let forget = NSButton(title: "Забути ПК", target: self, action: #selector(forgetPressed))
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "ПК"), host], [NSTextField(labelWithString: "Роздільність"), size], [NSTextField(labelWithString: "Кадрів за секунду"), fps],
            [NSTextField(labelWithString: "Бітрейт"), bitrate], [NSTextField(labelWithString: "Кодек"), codec], [NSTextField(labelWithString: "Вікно"), mode],
            [NSGridCell.emptyContentView, yuv], [NSGridCell.emptyContentView, keys], [NSGridCell.emptyContentView, sound],
        ])
        grid.rowSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        host.widthAnchor.constraint(equalToConstant: 230).isActive = true
        let buttons = NSStackView(views: [forget, connect])
        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                                     content.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 24), content.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: 20)])
        contentView = content
        setContentSize(content.fittingSize)
    }

    private static let rates = [5, 10, 15, 20, 25, 30, 40, 50, 80, 100, 120, 150]

    /// «Авто» — як у Moonlight: від роздільності, кадрів і 4:4:4; число в назві стежить за ними.
    @objc private func refreshAuto() {
        let s = settings
        bitrate.item(at: 0)?.title = "Авто — \(StreamSettings.autoBitrate(width: s.width, height: s.height, fps: s.fps, yuv444: s.yuv444) / 1000) Мбіт/с"
    }

    /// Рідна роздільність панелі головного екрана (як «Як цей екран» у Moonlight), а не масштабована macOS.
    static func nativePixels(_ screen: NSScreen? = NSScreen.main) -> (Int, Int)? {
        guard let screen, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).map {
            NativeMode.Mode(width: $0.pixelWidth, height: $0.pixelHeight, flags: $0.ioFlags)
        }
        if let native = NativeMode.pick(modes) { return (native.width, native.height) }
        return (Int(screen.frame.width * screen.backingScaleFactor) & ~1, Int(screen.frame.height * screen.backingScaleFactor) & ~1)
    }

    func fill(host text: String, settings s: StreamSettings) {
        host.stringValue = text
        sizes = [(2560, 1664), (2560, 1440), (1920, 1200), (1920, 1080), (1280, 720)]
        var titles = sizes.map { "\($0.0)×\($0.1)" }
        if let pixels = Self.nativePixels() {
            sizes.removeAll { $0 == pixels }
            titles = sizes.map { "\($0.0)×\($0.1)" }
            sizes.insert(pixels, at: 0)
            titles.insert("Як цей екран (\(pixels.0)×\(pixels.1))", at: 0)
        }
        // Збережена роздільність, якої в списку немає (інший екран, старіша збірка): лишається вибраною, доки людина не змінить.
        if !sizes.contains(where: { $0 == (s.width, s.height) }) {
            sizes.append((s.width, s.height))
            titles.append("\(s.width)×\(s.height)")
        }
        size.removeAllItems()
        size.addItems(withTitles: titles)
        setContentSize(contentView?.fittingSize ?? frame.size)
        size.selectItem(at: sizes.firstIndex { $0 == (s.width, s.height) } ?? 0)
        fps.selectItem(withTitle: "\(s.fps)")
        if fps.selectedItem == nil { fps.selectItem(withTitle: "60") }
        // Вибране самим — найближче не менше в списку; інакше «Авто».
        bitrate.selectItem(at: s.customBitrate ? (Self.rates.firstIndex { $0 * 1000 >= s.bitrateKbps } ?? Self.rates.count - 1) + 1 : 0)
        codec.selectItem(at: StreamSettings.Codec.allCases.firstIndex(of: s.codec) ?? 0)
        mode.selectItem(at: StreamSettings.WindowMode.allCases.firstIndex(of: s.window) ?? 0)
        yuv.state = s.yuv444 ? .on : .off
        keys.state = s.macKeys ? .on : .off
        sound.state = s.sound ? .on : .off
        refreshAuto()
    }

    /// Що піде в «Підключитися» (для тестів).
    var chosen: StreamSettings { settings }

    private var settings: StreamSettings {
        var s = StreamSettings()
        if sizes.indices.contains(size.indexOfSelectedItem) { (s.width, s.height) = sizes[size.indexOfSelectedItem] }
        s.fps = Int(fps.titleOfSelectedItem ?? "") ?? 60
        s.codec = StreamSettings.Codec.allCases[max(0, codec.indexOfSelectedItem)]
        s.window = StreamSettings.WindowMode.allCases[max(0, mode.indexOfSelectedItem)]
        s.yuv444 = yuv.state == .on
        let rate = bitrate.indexOfSelectedItem - 1
        s.customBitrate = Self.rates.indices.contains(rate)
        s.bitrateKbps = s.customBitrate ? Self.rates[rate] * 1000 : StreamSettings.autoBitrate(width: s.width, height: s.height, fps: s.fps, yuv444: s.yuv444)
        s.macKeys = keys.state == .on
        s.sound = sound.state == .on
        return s.sanitized
    }

    @objc private func connectPressed() {
        guard HostAddress(host.stringValue) != nil else { NSAccessibility.post(element: host, notification: .valueChanged); makeFirstResponder(host); return }
        onConnect?(host.stringValue, settings)
    }

    @objc private func forgetPressed() { onForget?(host.stringValue) }
}
