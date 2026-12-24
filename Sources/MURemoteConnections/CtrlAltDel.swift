import Foundation

/// Как в AnyDesk и TeamViewer называется их собственное действие «Отправить Ctrl+Alt+Del» и меню, где оно лежит.
/// Надписи — из файлов установленной программы на всех её языках плюс встроенные en/ru/uk.
public struct CtrlAltDelLabels: Equatable, Sendable {
    let items: Set<String>
    let menus: Set<String>
    /// `AXIdentifier` кнопки меню: от языка не зависит.
    let menuIdentifiers: Set<String>

    // l10n: data — надписи самих программ
    public static func builtIn(_ program: RemoteProgram) -> CtrlAltDelLabels {
        switch program {
        case .anyDesk:
            return make([["ad.menu.action.ctrlaltdel": "Send Ctrl+Alt+Del"], ["ad.menu.action.ctrlaltdel": "Ctrl + Alt + Del"]], program)
        case .teamViewer:
            return make([[tvItem: "Send Ctrl + Alt + Del", tvMenu: "Actions"],
                         [tvItem: "Отправить Ctrl + Alt + Del", tvMenu: "Действия"], // l10n: data
                         [tvItem: "Надіслати Ctrl + Alt + Del", tvMenu: "Дії"]], program) // l10n: data
        }
    }

    private static let tvItem = "IDS_RC_TOOLBAR_ACTIONS_SEND_CTRL_ALT_DEL", tvMenu = "IDS_RC_TOOLBAR_ACTIONS"

    /// Только чтение файлов; программа не запускается.
    public static func load(appURL: URL, program: RemoteProgram) -> CtrlAltDelLabels {
        let path = program == .anyDesk ? "Contents/Resources" : "Contents/Frameworks/TVUISessionRemoteControl.framework/Resources"
        let resources = appURL.appendingPathComponent(path)
        let languages = ((try? FileManager.default.contentsOfDirectory(atPath: resources.path)) ?? []).filter { $0.hasSuffix(".lproj") }
        let tables = languages.compactMap {
            NSDictionary(contentsOf: resources.appendingPathComponent($0).appendingPathComponent("Localizable.strings")) as? [String: String]
        }
        let own = make(tables, program), known = builtIn(program)
        return CtrlAltDelLabels(items: own.items.union(known.items), menus: own.menus.union(known.menus), menuIdentifiers: known.menuIdentifiers)
    }

    private static func make(_ tables: [[String: String]], _ program: RemoteProgram) -> CtrlAltDelLabels {
        func values(_ key: String) -> Set<String> { Set(tables.compactMap { $0[key] }.map(Self.key).filter { !$0.isEmpty }) }
        switch program {
        case .anyDesk: return CtrlAltDelLabels(items: values("ad.menu.action.ctrlaltdel"), menus: [], menuIdentifiers: ["ad.toolbar.actions"])
        case .teamViewer: return CtrlAltDelLabels(items: values(tvItem), menus: values(tvMenu), menuIdentifiers: [])
        }
    }

    private static func key(_ text: String) -> String { ProviderTexts.key(text).filter { !$0.isWhitespace } }

    private static let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXMenuItem", "AXCheckBox"]

    /// Подпись может быть и у самой кнопки, и у надписи внутри неё.
    private static func names(_ node: AXNode) -> [String] {
        (AXTree.names(of: node) + node.children.filter { $0.role == "AXStaticText" }.flatMap(AXTree.names)).map(key)
    }

    func isItem(_ node: AXNode) -> Bool {
        Self.pressable.contains(node.role ?? "") && Self.names(node).contains(where: items.contains)
    }

    func isMenu(_ node: AXNode) -> Bool {
        guard Self.pressable.contains(node.role ?? ""), node.role != "AXMenuItem" else { return false }
        return node.identifier.map(menuIdentifiers.contains) == true || Self.names(node).contains(where: menus.contains)
    }
}

extension AdminPasswordTyper {
    /// Ctrl+Alt+Del на удалённый компьютер — действием самой программы (её меню «Действия») через «Универсальный доступ».
    /// Клавиши этого Mac не нажимаются. Окно и запись проверяются так же, как перед вводом пароля.
    public func sendCtrlAltDel(into session: Session, record: ConnectionRecord, among records: [ConnectionRecord],
                               labels: CtrlAltDelLabels, confirmed: Bool = false,
                               stillAsked: (() async -> Bool)? = nil) async -> AdminPasswordFailure? {
        let started = clock.milliseconds
        let failure = await send(session, record, records, labels, confirmed, stillAsked)
        logger?.log(.ctrlAltDel(result: failure?.code ?? "sent", milliseconds: clock.milliseconds - started))
        return failure
    }

    private func send(_ session: Session, _ record: ConnectionRecord, _ records: [ConnectionRecord], _ labels: CtrlAltDelLabels,
                      _ confirmed: Bool, _ stillAsked: (() async -> Bool)?) async -> AdminPasswordFailure? {
        guard ax.isTrusted else { return .noAccessibility }
        switch SessionTitle.permission(session.title, program: session.program, record: record, among: records) {
        case .granted: break
        case .askFirst: guard confirmed else { return .needsConfirmation }
        case .refused: return .otherSession
        }
        guard await wait(timing.activation, until: { self.isIntact(session) }) else { return .interrupted(partial: false) }
        if let stillAsked {
            guard await stillAsked() else { return .promptGone }
        }
        guard isGenuine(session.pid, session.program) else { return .untrustedProgram(session.program) }
        guard isIntact(session), let window = ax.focusedWindow(ofProcess: session.pid) else { return .interrupted(partial: false) }

        // Пункт бывает виден сразу: в строке меню программы или кнопкой на панели сеанса.
        let visible = [ax.menuBar(ofProcess: session.pid), window].compactMap { $0 }
        if let item = visible.lazy.compactMap({ AXTree.first(in: $0, where: labels.isItem) }).first, item.isEnabled {
            guard isIntact(session) else { return .interrupted(partial: false) }
            return item.press() ? nil : .noCtrlAltDel(session.program)
        }
        guard let menu = AXTree.first(in: window, where: labels.isMenu), menu.isEnabled else { return .noCtrlAltDel(session.program) }
        guard isIntact(session) else { return .interrupted(partial: false) }
        let before = ax.windows(ofProcess: session.pid)
        // Пока меню открыто, программа отвечает на само нажатие с задержкой или ошибкой: важно лишь, появился ли пункт.
        _ = menu.press()
        var found: AXNode?
        _ = await wait(timing.activation) {
            guard self.isSameSession(session, before) else { return true }
            found = self.opened(by: menu, session, before).lazy.compactMap { AXTree.first(in: $0, where: labels.isItem) }.first
            return found != nil
        }
        // Обход окон занимает время: прямо перед нажатием — ещё раз, тот ли это сеанс.
        let same = isSameSession(session, before)
        if same, let found, found.isEnabled, found.press() { return nil }
        // Открытое нами меню за собой закрываем.
        for node in opened(by: menu, session, before) { _ = AXTree.first(in: node) { $0.role == "AXMenu" }?.cancel() }
        return same ? .noCtrlAltDel(session.program) : .interrupted(partial: false)
    }

    /// Что открыла именно наша кнопка: меню внутри неё или всплывшее после нажатия окно. Окна других сеансов не смотрим.
    private func opened(by button: AXNode, _ session: Session, _ before: [AXNode]) -> [AXNode] {
        let windows = ax.windows(ofProcess: session.pid)
        let own = windows.first { $0.isSame(as: session.window) }.flatMap { AXTree.first(in: $0) { $0.isSame(as: button) } }
        return [own].compactMap { $0 } + windows.filter { isPopup($0, before) }
    }

    /// Нового сеанса, открывшегося в этот момент, здесь быть не должно: у него обычное окно.
    private func isPopup(_ window: AXNode, _ before: [AXNode]) -> Bool {
        window.subrole != "AXStandardWindow" && !before.contains { $0.isSame(as: window) }
    }

    /// Как `isIntact`, но при открытом меню: фокус может быть в нём, а окно сеанса и его заголовок — прежние.
    private func isSameSession(_ session: Session, _ before: [AXNode]) -> Bool {
        guard launcher.frontmostProcess == session.pid, launcher.bundleID(ofProcess: session.pid) == session.program.bundleID,
              let window = ax.windows(ofProcess: session.pid).first(where: { $0.isSame(as: session.window) }),
              (window.label ?? "") == session.title else { return false }
        guard let front = ax.focusedWindow(ofProcess: session.pid) else { return true }
        return front.isSame(as: session.window) || isPopup(front, before)
    }
}
