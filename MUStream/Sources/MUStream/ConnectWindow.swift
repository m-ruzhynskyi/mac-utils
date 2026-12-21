import AppKit
import MUStreamCore

/// Вікно окремої MU Stream: збережені ПК ліворуч (останній — вибраний), параметри вибраного праворуч.
/// Додати, перейменувати, видалити — у самому вікні, без системних діалогів. Під керуванням Mac Utils не з’являється.
final class ConnectWindow: NSWindow, NSTextFieldDelegate {
    /// Що показати про ПК: зв’язано (ключ є) і коли; назва, яку повідомив ПК.
    struct Pairing: Equatable { var paired: Bool, date: Date?, name: String }

    private let size = NSPopUpButton(), fps = NSPopUpButton(), bitrate = NSPopUpButton(), codec = NSPopUpButton(), mode = NSPopUpButton()
    private let yuv = NSButton(checkboxWithTitle: "Чіткий кольоровий текст (4:4:4)", target: nil, action: nil)
    private let keys = NSButton(checkboxWithTitle: "Клавіатура Mac: ⌘C → Ctrl+C", target: nil, action: nil)
    private let sound = NSButton(checkboxWithTitle: "Звук", target: nil, action: nil)
    private var sizes: [(Int, Int)] = []

    /// Підключитися: адреса й параметри цього ПК.
    var onConnect: ((String, StreamSettings) -> Void)?
    /// Додали ПК (адреса, назва — може бути порожня); далі одразу `onConnect`.
    var onAdd: ((String, String) -> Void)?
    var onRename: ((String, String) -> Void)?
    /// Видалити зі списку разом із ключем зв’язування.
    var onDelete: ((String) -> Void)?

    // Список
    private let rows = NSStackView()
    private let addButton = NSButton(title: "＋ Додати ПК", target: nil, action: nil)
    private(set) var hosts = SavedHosts()
    private var pairing: (String) -> Pairing = { _ in Pairing(paired: false, date: nil, name: "") }
    private(set) var selected: Int?
    /// Параметри, змінені, але ще не використані: повертаються, якщо вибрати ПК знову.
    private var drafts: [String: StreamSettings] = [:]

    // Праворуч
    private let hostTitle = NSTextField(labelWithString: ""), hostSubtitle = NSTextField(labelWithString: "")
    private let renameButton = NSButton(title: "✎ Перейменувати", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Видалити…", target: nil, action: nil)
    private let connectButton = NSButton(title: "Підключитися", target: nil, action: nil)
    private let detail = NSStackView()
    private let confirm = NSStackView(), confirmText = NSTextField(wrappingLabelWithString: ""), confirmTitle = NSTextField(labelWithString: "")
    // Додати ПК
    private let addForm = NSStackView()
    let addAddress = NSTextField(), addName = NSTextField()
    private let addError = NSTextField(labelWithString: "")
    private let addCancel = NSButton(title: "Скасувати", target: nil, action: nil)
    // Перейменування в рядку
    private var renaming: (index: Int, field: NSTextField)?
    private let renameHint = NSTextField(labelWithString: "↩ — зберегти, Esc — скасувати")

    private static func red(_ button: NSButton) {
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [.foregroundColor: NSColor.systemRed, .font: button.font ?? .systemFont(ofSize: 13)])
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 790, height: 470), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        title = "MU Stream"
        isReleasedWhenClosed = false
        fps.addItems(withTitles: ["30", "60", "120"])
        bitrate.addItems(withTitles: ["Авто"] + Self.rates.map { "\($0) Мбіт/с" })
        for control in [size, fps] as [NSControl] + [yuv] { (control.target, control.action) = (self, #selector(refreshAuto)) }
        codec.addItems(withTitles: ["Авто", "HEVC", "H.264"])
        mode.addItems(withTitles: ["Вікно", "Повний екран", "Поверх усього екрана"])

        // Ліворуч: «ПК», рядки, «Додати ПК».
        let header = NSTextField(labelWithString: "ПК")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.widthAnchor.constraint(equalToConstant: 266).isActive = true
        let document = FlippedView()
        document.addSubview(rows)
        rows.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor), rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor), rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        (addButton.target, addButton.action) = (self, #selector(beginAdd))
        addButton.bezelStyle = .accessoryBarAction
        renameHint.textColor = .secondaryLabelColor
        renameHint.font = .systemFont(ofSize: 11)
        renameHint.isHidden = true
        let left = NSStackView(views: [header, scroll, renameHint, addButton])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 8
        left.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        scroll.widthAnchor.constraint(equalTo: left.widthAnchor, constant: -24).isActive = true
        left.widthAnchor.constraint(equalToConstant: 290).isActive = true

        // Праворуч: назва, адреса, дії; параметри; «Підключитися».
        hostTitle.font = .systemFont(ofSize: 17, weight: .bold)
        hostTitle.lineBreakMode = .byTruncatingTail
        hostSubtitle.textColor = .secondaryLabelColor
        for (button, action) in [(renameButton, #selector(beginRename)), (deleteButton, #selector(beginDelete))] {
            (button.target, button.action) = (self, action)
            button.bezelStyle = .accessoryBarAction
        }
        Self.red(deleteButton)
        let names = NSStackView(views: [hostTitle, hostSubtitle])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 2
        names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [names, NSView(), renameButton, deleteButton])
        top.alignment = .top

        confirmTitle.font = .systemFont(ofSize: 13, weight: .bold)
        confirmText.preferredMaxLayoutWidth = 380
        let keep = NSButton(title: "Скасувати", target: self, action: #selector(cancelDelete))
        let remove = NSButton(title: "Видалити", target: self, action: #selector(confirmDelete))
        remove.hasDestructiveAction = true
        Self.red(remove)
        let confirmButtons = NSStackView(views: [NSView(), keep, remove])
        confirm.orientation = .vertical
        confirm.alignment = .leading
        confirm.spacing = 8
        confirm.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        confirm.wantsLayer = true
        confirm.layer?.cornerRadius = 10
        confirm.layer?.borderWidth = 1
        confirm.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.45).cgColor
        confirm.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.06).cgColor
        for view in [confirmTitle, confirmText, confirmButtons] { confirm.addArrangedSubview(view) }
        confirmButtons.widthAnchor.constraint(equalTo: confirm.widthAnchor, constant: -28).isActive = true
        confirm.isHidden = true

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Роздільність"), size], [NSTextField(labelWithString: "Кадрів за секунду"), fps],
            [NSTextField(labelWithString: "Бітрейт"), bitrate], [NSTextField(labelWithString: "Кодек"), codec], [NSTextField(labelWithString: "Вікно"), mode],
            [NSGridCell.emptyContentView, sound], [NSGridCell.emptyContentView, yuv], [NSGridCell.emptyContentView, keys],
        ])
        grid.rowSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        size.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        (connectButton.target, connectButton.action) = (self, #selector(connectPressed))
        connectButton.keyEquivalent = "\r"
        let bottom = NSStackView(views: [NSView(), connectButton])
        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 18
        for view in [top, confirm, grid, NSView(), bottom] { detail.addArrangedSubview(view) }
        for view in [top, confirm, bottom] { view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true }

        // «Додати ПК» — на місці параметрів.
        let addTitle = NSTextField(labelWithString: "Додати ПК")
        addTitle.font = .systemFont(ofSize: 17, weight: .bold)
        let addHint = NSTextField(labelWithString: "Адреса ПК із Sunshine: IP, ім’я в мережі або Tailscale.")
        addHint.textColor = .secondaryLabelColor
        addAddress.placeholderString = "Адреса ПК"
        addAddress.setAccessibilityLabel("Адреса ПК")
        addName.placeholderString = "Назва — необов’язково"
        addName.setAccessibilityLabel("Назва ПК")
        for field in [addAddress, addName] { field.widthAnchor.constraint(equalToConstant: 330).isActive = true }
        let nameHint = NSTextField(labelWithString: "Без назви візьмемо ту, яку повідомить ПК.")
        nameHint.textColor = .secondaryLabelColor
        nameHint.font = .systemFont(ofSize: 11)
        addError.textColor = .systemRed
        addError.isHidden = true
        (addCancel.target, addCancel.action) = (self, #selector(cancelAdd))
        let addGo = NSButton(title: "Додати й підключитися", target: self, action: #selector(confirmAddPressed))
        addGo.keyEquivalent = "\r"
        addCancel.keyEquivalent = "\u{1b}"
        let addButtons = NSStackView(views: [NSView(), addCancel, addGo])
        addForm.orientation = .vertical
        addForm.alignment = .leading
        addForm.spacing = 10
        for view in [addTitle, addHint, addAddress, addName, nameHint, addError, NSView(), addButtons] { addForm.addArrangedSubview(view) }
        addButtons.widthAnchor.constraint(equalTo: addForm.widthAnchor).isActive = true
        addForm.isHidden = true

        let right = NSView()
        for part in [detail, addForm] {
            part.translatesAutoresizingMaskIntoConstraints = false
            right.addSubview(part)
            NSLayoutConstraint.activate([part.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 26), right.trailingAnchor.constraint(equalTo: part.trailingAnchor, constant: 24),
                                         part.topAnchor.constraint(equalTo: right.topAnchor, constant: 20), right.bottomAnchor.constraint(equalTo: part.bottomAnchor, constant: 20)])
        }
        let divider = NSBox()
        divider.boxType = .separator
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        left.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(left)
        NSLayoutConstraint.activate([left.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor), left.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
                                     left.topAnchor.constraint(equalTo: sidebar.topAnchor), left.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor)])
        let content = NSStackView(views: [sidebar, divider, right])
        content.spacing = 0
        content.alignment = .height
        right.widthAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true
        content.heightAnchor.constraint(greaterThanOrEqualToConstant: 430).isActive = true
        contentView = content
        setContentSize(content.fittingSize)
    }

    private static let rates = [5, 10, 15, 20, 25, 30, 40, 50, 80, 100, 120, 150]

    // MARK: Список

    /// Показати збережені ПК; вибрано останній. Порожньо (перший запуск) — одразу «Додати ПК».
    func show(_ list: SavedHosts, pairing: @escaping (String) -> Pairing) {
        (hosts, self.pairing) = (list, pairing)
        endRename(save: false)
        confirm.isHidden = true
        drafts = [:]
        selected = nil
        reloadRows()
        if list.hosts.isEmpty { beginAdd() } else { cancelAdd(); select(0) }
    }

    /// Назви в списку, як їх видно (для тестів).
    var listedNames: [String] { hosts.hosts.map(displayName) }
    var selectedAddress: String? { selected.map { hosts.hosts[$0].address } }

    func displayName(_ host: SavedHost) -> String {
        if !host.name.isEmpty { return host.name }
        let reported = pairing(host.address).name
        return reported.isEmpty ? host.address : reported
    }

    private func reloadRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, host) in hosts.hosts.enumerated() {
            let row = HostRow(name: displayName(host), address: host.address, pairing: pairing(host.address), used: host.lastUsed)
            row.onClick = { [weak self] count in
                self?.select(i)
                if count == 2 { self?.connectPressed() }
            }
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    func select(_ index: Int) {
        guard hosts.hosts.indices.contains(index) else { return }
        if let old = selected, hosts.hosts.indices.contains(old) { drafts[hosts.hosts[old].address.lowercased()] = settings }
        endRename(save: true)
        confirm.isHidden = true
        selected = index
        let host = hosts.hosts[index]
        for (i, row) in rows.arrangedSubviews.enumerated() { (row as? HostRow)?.isSelected = i == index }
        hostTitle.stringValue = displayName(host)
        let info = pairing(host.address)
        hostSubtitle.stringValue = host.address + " · " + (info.paired ? "зв’язано" + (info.date.map { " " + Self.day($0) } ?? "") : "не зв’язано")
        fill(settings: drafts[host.address.lowercased()] ?? host.settings)
    }

    override func keyDown(with event: NSEvent) {
        guard renaming == nil, addForm.isHidden, let selected else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 125: select(min(selected + 1, hosts.hosts.count - 1))  // ↓
        case 126: select(max(selected - 1, 0))  // ↑
        default: super.keyDown(with: event)
        }
    }

    /// «18 грудня», «сьогодні», «учора».
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "сьогодні" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "учора" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "uk_UA")
        format.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "dMMMM" : "dMMMMy")
        return format.string(from: date)
    }

    // MARK: Додати

    @objc func beginAdd() {
        endRename(save: true)
        confirm.isHidden = true
        (addAddress.stringValue, addName.stringValue, addError.isHidden) = ("", "", true)
        addCancel.isHidden = hosts.hosts.isEmpty  // перший запуск: скасовувати нема куди
        (detail.isHidden, addForm.isHidden) = (true, false)
        makeFirstResponder(addAddress)
    }

    @objc func cancelAdd() {
        guard !hosts.hosts.isEmpty else { return }
        (detail.isHidden, addForm.isHidden) = (false, true)
    }

    var isAdding: Bool { !addForm.isHidden }

    @objc private func confirmAddPressed() { confirmAdd(address: addAddress.stringValue, name: addName.stringValue) }

    /// Додати й одразу підключитися (PIN — як зараз). Нова — з параметрами останнього ПК.
    func confirmAdd(address: String, name: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HostAddress(address) != nil else {
            (addError.stringValue, addError.isHidden) = ("Це не схоже на адресу ПК", false)
            makeFirstResponder(addAddress)
            return
        }
        // Новий ПК бере параметри останнього (перший — ті, що у формі).
        let host = hosts.add(address, name: name, fallback: settings)
        onAdd?(address, name)
        onConnect?(host.address, host.settings)
    }

    // MARK: Перейменувати

    @objc func beginRename() {
        guard let selected, renaming == nil, let row = rows.arrangedSubviews[selected] as? HostRow else { return }
        let field = row.beginEditing()
        field.delegate = self
        renaming = (selected, field)
        renameHint.isHidden = false
        makeFirstResponder(field)
    }

    var renameField: NSTextField? { renaming?.field }

    /// ↩ — зберегти, Esc — скасувати; клацання деінде — зберегти.
    func endRename(save: Bool) {
        guard let (index, field) = renaming else { return }
        renaming = nil
        renameHint.isHidden = true
        (rows.arrangedSubviews[index] as? HostRow)?.endEditing()
        guard save, hosts.hosts.indices.contains(index) else { return }
        let address = hosts.hosts[index].address, name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Не змінили — нічого; порожня — знову назва від ПК.
        guard name != displayName(hosts.hosts[index]) else { return }
        hosts.rename(address, to: name)
        onRename?(address, name)
        (rows.arrangedSubviews[index] as? HostRow)?.name = displayName(hosts.hosts[index])
        if index == selected { hostTitle.stringValue = displayName(hosts.hosts[index]) }
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming != nil else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) { endRename(save: true); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { endRename(save: false); return true }
        return false
    }

    // MARK: Видалити

    @objc func beginDelete() {
        guard let selected else { return }
        endRename(save: true)
        confirmTitle.stringValue = "Видалити «\(displayName(hosts.hosts[selected]))»?"
        // Ключ зв’язування один на обидва режими: «Робочий стіл» у Mac Utils теж попросить PIN.
        confirmText.stringValue = "Зникне зі списку разом із ключем зв’язування — і для «Робочого столу» в Mac Utils: "
            + "наступного разу знадобиться PIN. Sunshine на ПК не змінюється."
        confirm.isHidden = false
    }

    var isConfirmingDelete: Bool { !confirm.isHidden }

    @objc func cancelDelete() { confirm.isHidden = true }

    @objc func confirmDelete() {
        guard let selected, !confirm.isHidden else { return }
        confirm.isHidden = true
        let address = hosts.hosts[selected].address
        drafts[address.lowercased()] = nil
        hosts.remove(address)
        onDelete?(address)
        reloadRows()
        self.selected = nil
        if hosts.hosts.isEmpty { beginAdd() } else { select(min(selected, hosts.hosts.count - 1)) }
    }

    // MARK: Параметри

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

    /// Лише параметри (без списку): тести й ПК без запису.
    func fill(host _: String = "", settings s: StreamSettings) { fill(settings: s) }

    private func fill(settings s: StreamSettings) {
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

    @objc func connectPressed() {
        if isAdding { return confirmAddPressed() }
        endRename(save: true)
        guard let selected else { return }
        onConnect?(hosts.hosts[selected].address, settings)
    }
}

/// Рядок списку ПК: значок, назва, адреса, «зв’язано» й коли підключалися.
final class HostRow: NSView {
    private let nameLabel = NSTextField(labelWithString: ""), addressLabel = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: ""), when = NSTextField(labelWithString: "")
    private let editor = NSTextField()
    var onClick: ((Int) -> Void)?

    var name: String {
        get { nameLabel.stringValue }
        set { nameLabel.stringValue = newValue }
    }

    var isSelected = false {
        didSet { layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor : NSColor.clear.cgColor }
    }

    init(name: String, address: String, pairing: ConnectWindow.Pairing, used: Date?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        nameLabel.stringValue = name
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        addressLabel.stringValue = address
        addressLabel.font = .systemFont(ofSize: 11.5)
        addressLabel.textColor = .secondaryLabelColor
        addressLabel.lineBreakMode = .byTruncatingMiddle
        badge.stringValue = pairing.paired ? "зв’язано" : "не зв’язано"
        badge.font = .systemFont(ofSize: 10.5, weight: .semibold)
        badge.textColor = pairing.paired ? .systemGreen : .systemOrange
        when.stringValue = used.map { ConnectWindow.day($0) } ?? ""
        when.font = .systemFont(ofSize: 10.5)
        when.textColor = .tertiaryLabelColor
        editor.isHidden = true
        editor.font = nameLabel.font
        editor.setAccessibilityLabel("Назва ПК")
        let icon = NSImageView(image: NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let names = NSStackView(views: [nameLabel, editor, addressLabel])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.widthAnchor.constraint(equalToConstant: 150).isActive = true
        for label in [badge, when] { label.setContentCompressionResistancePriority(.required, for: .horizontal) }
        let marks = NSStackView(views: [badge, when])
        marks.orientation = .vertical
        marks.alignment = .trailing
        marks.spacing = 2
        let row = NSStackView(views: [icon, names, NSView(), marks])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel("\(name), \(address), \(badge.stringValue)")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { onClick?(event.clickCount) }

    func beginEditing() -> NSTextField {
        editor.stringValue = nameLabel.stringValue
        (editor.isHidden, nameLabel.isHidden) = (false, true)
        return editor
    }

    func endEditing() { (editor.isHidden, nameLabel.isHidden) = (true, false) }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
