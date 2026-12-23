import Foundation

/// Клавиша английской раскладки: на ту сторону уходит и код клавиши, и сам символ — у программ разные режимы клавиатуры.
public struct SessionKey: Equatable, Sendable {
    public let code: UInt16
    public let shift: Bool
    public let character: UInt16

    private static let plain: [(UInt8, UInt16)] = Array(zip(
        "abcdefghijklmnopqrstuvwxyz1234567890-=[]\\;',./` ".utf8,
        [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
         18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 33, 30, 42, 41, 39, 43, 47, 44, 50, 49]))
    private static let shifted: [(UInt8, UInt8)] = Array(zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()_+{}|:\"<>?~".utf8,
                                                            "abcdefghijklmnopqrstuvwxyz1234567890-=[]\\;',./`".utf8))

    /// nil — такого символа на английской раскладке нет.
    public init?(_ byte: UInt8) {
        let pair = Self.shifted.first { $0.0 == byte }
        guard let key = Self.plain.first(where: { $0.0 == pair?.1 ?? byte }) else { return nil }
        code = key.1
        shift = pair != nil
        character = UInt16(byte)
    }
}

/// Нажатия в окно сеанса — только в процесс `pid`.
public protocol SessionKeyboard: AnyObject {
    /// Человек ещё держит ⌘ ⌥ ⌃ ⇧: на той стороне они превратили бы пароль в сочетания клавиш.
    var modifiersHeld: Bool { get }
    var capsLockOn: Bool { get }
    func press(_ key: SessionKey, to pid: Int32)
    func pressReturn(to pid: Int32)
}

public enum AdminPasswordFailure: Equatable, Sendable {
    case noAccessibility
    /// Впереди не AnyDesk и не TeamViewer, или у программы нет окна.
    case noSession
    /// Впереди диалог программы или курсор в её собственном поле (адрес, чат), а не на удалённом экране.
    case notRemoteScreen(RemoteProgram)
    case untrustedProgram(RemoteProgram)
    case notInFile
    /// Окно называет другое подключение, не то, что выбрали.
    case otherSession
    case noPassword
    case entryGone
    case fileUnavailable(ConnectionsError.Code)
    case unsupportedCharacters
    case capsLock
    case modifiersHeld
    /// Окно, вкладка или фокус сменились. `partial` — часть пароля уже набрана; Enter не нажат.
    case interrupted(partial: Bool)

    public var code: String {
        switch self {
        case .noAccessibility: return "accessibility"
        case .noSession: return "nosession"
        case .notRemoteScreen: return "notremote"
        case .untrustedProgram: return "untrusted"
        case .notInFile: return "notinfile"
        case .otherSession: return "othersession"
        case .noPassword: return "nopassword"
        case .entryGone: return "entrygone"
        case .fileUnavailable(let c): return "file_\(c.rawValue)"
        case .unsupportedCharacters: return "characters"
        case .capsLock: return "capslock"
        case .modifiersHeld: return "modifiers"
        case .interrupted(let partial): return partial ? "interrupted_partial" : "interrupted"
        }
    }
}

/// «Ввести пароль админа»: по нажатию человека набирает пароль учётки Windows в открытый сеанс AnyDesk/TeamViewer и
/// жмёт Enter. Что на удалённом экране, модуль не видит — курсор в поле пароля ставит человек.
/// Перед каждым символом проверяется: впереди тот же процесс, то же окно с тем же заголовком и тот же фокус.
@MainActor
public final class AdminPasswordTyper {
    public struct Timing: Sendable {
        /// Сколько ждать, пока окно сеанса вернётся вперёд (после палитры или панели).
        public var activation = 1500
        /// Сколько ждать, пока человек отпустит сочетание.
        public var release = 3000
        public var poll = 50
        public var betweenKeys = 15

        public init() {}
    }

    /// Окно, в которое будем вводить.
    public struct Session {
        public let program: RemoteProgram
        public let title: String
        let pid: Int32
        let window: AXNode
        let focus: AXNode?
    }

    private let ax: AXAccess
    private let launcher: AppLauncher
    private let keyboard: SessionKeyboard
    private let clock: RemoteClock
    private let logger: RemoteLogger?
    public var timing = Timing()

    public init(ax: AXAccess, launcher: AppLauncher, keyboard: SessionKeyboard, clock: RemoteClock = SystemClock(),
                logger: RemoteLogger? = nil) {
        self.ax = ax
        self.launcher = launcher
        self.keyboard = keyboard
        self.clock = clock
        self.logger = logger
    }

    // MARK: - Окно

    /// Сеанс, который сейчас впереди.
    public func frontSession() -> Result<Session, AdminPasswordError> {
        guard ax.isTrusted else { return fail(.noAccessibility) }
        guard let pid = launcher.frontmostProcess, let bundle = launcher.bundleID(ofProcess: pid),
              let program = RemoteProgram.allCases.first(where: { $0.bundleID == bundle }) else { return fail(.noSession) }
        return session(program, pid)
    }

    /// Сеанс программы записи: из панели Mac Utils окно сначала выводится вперёд.
    public func session(of program: RemoteProgram) async -> Result<Session, AdminPasswordError> {
        guard ax.isTrusted else { return fail(.noAccessibility) }
        guard let pid = launcher.runningProcesses(bundleID: program.bundleID)
            .first(where: { !ax.windows(ofProcess: $0).isEmpty }) else { return fail(.noSession) }
        guard isGenuine(pid, program) else { return fail(.untrustedProgram(program)) }
        launcher.activate(process: pid)
        guard await wait(timing.activation, until: { self.launcher.frontmostProcess == pid && self.ax.focusedWindow(ofProcess: pid) != nil })
        else { return fail(.noSession) }
        return session(program, pid)
    }

    private func session(_ program: RemoteProgram, _ pid: Int32) -> Result<Session, AdminPasswordError> {
        guard isGenuine(pid, program) else { return fail(.untrustedProgram(program)) }
        guard let window = ax.focusedWindow(ofProcess: pid), window.processID == pid else { return fail(.noSession) }
        let focus = ax.focusedElement(ofProcess: pid)
        guard !Self.isDialog(window), focus.map(Self.takesText) != true,
              AXTree.first(in: window, where: AXTree.isSecureField) == nil else { return fail(.notRemoteScreen(program)) }
        return .success(Session(program: program, title: window.label ?? "", pid: pid, window: window, focus: focus))
    }

    private static func isDialog(_ window: AXNode) -> Bool {
        ["AXDialog", "AXSystemDialog"].contains(window.subrole ?? "") || window.children.contains { $0.role == "AXSheet" }
    }

    /// Поле самой программы на этом Mac: чат отправил бы пароль собеседнику.
    private static func takesText(_ node: AXNode) -> Bool {
        AXTree.isSecureField(node) || AXTree.isTextInput(node) || node.role == "AXTextArea"
    }

    // MARK: - Ввод

    /// `password` вызывается один раз, после всех проверок. nil — пароль набран и Enter нажат.
    public func type(into session: Session, record: ConnectionRecord,
                     password: () async throws -> PasswordLookup) async -> AdminPasswordFailure? {
        let started = clock.milliseconds
        let failure = await run(session, record, password)
        logger?.log(.adminPassword(result: failure?.code ?? "typed", milliseconds: clock.milliseconds - started))
        return failure
    }

    private func run(_ session: Session, _ record: ConnectionRecord,
                     _ password: () async throws -> PasswordLookup) async -> AdminPasswordFailure? {
        guard ax.isTrusted else { return .noAccessibility }
        guard SessionTitle.fits(record, session.program),
              SessionTitle.relation(of: session.title, to: record) != .other else { return .otherSession }
        // Палитра выбора закрывается — клавиатура возвращается окну сеанса.
        guard await wait(timing.activation, until: { self.isIntact(session) }) else { return .interrupted(partial: false) }
        guard isGenuine(session.pid, session.program) else { return .untrustedProgram(session.program) }
        guard await wait(timing.release, until: { !self.keyboard.modifiersHeld }) else { return .modifiersHeld }
        guard !keyboard.capsLockOn else { return .capsLock }

        let secret: SecretBuffer
        do {
            switch try await password() {
            case .found(let s): secret = s
            case .noPassword: return .noPassword
            case .entryGone: return .entryGone
            }
        } catch let error as ConnectionsError {
            return .fileUnavailable(error.code)
        } catch {
            return .fileUnavailable(.unavailable)
        }
        defer { secret.wipe() }
        guard !secret.isEmpty else { return .noPassword }
        // Весь пароль проверяется до первого нажатия: половина пароля на экране входа — лишняя неудачная попытка.
        guard secret.withBytes({ $0.allSatisfy { SessionKey($0) != nil } }) else { return .unsupportedCharacters }
        guard isGenuine(session.pid, session.program) else { return .untrustedProgram(session.program) }

        for index in 0..<secret.count {
            guard !Task.isCancelled, canType(session), let key = secret.withBytes({ SessionKey($0[index]) })
            else { return .interrupted(partial: index > 0) }
            keyboard.press(key, to: session.pid)
            do { try await clock.sleep(milliseconds: timing.betweenKeys) } catch { return .interrupted(partial: true) }
        }
        guard !Task.isCancelled, canType(session) else { return .interrupted(partial: true) }
        keyboard.pressReturn(to: session.pid)
        return nil
    }

    private func canType(_ session: Session) -> Bool { isIntact(session) && !keyboard.modifiersHeld }

    /// Впереди тот же процесс, у него то же окно с тем же заголовком (вкладку не сменили) и тот же фокус.
    private func isIntact(_ session: Session) -> Bool {
        guard launcher.frontmostProcess == session.pid,
              launcher.bundleID(ofProcess: session.pid) == session.program.bundleID,
              let window = ax.focusedWindow(ofProcess: session.pid), window.isSame(as: session.window),
              (window.label ?? "") == session.title else { return false }
        switch (session.focus, ax.focusedElement(ofProcess: session.pid)) {
        case (nil, nil): return true
        case let (old?, new?): return new.isSame(as: old)
        default: return false
        }
    }

    private func isGenuine(_ pid: Int32, _ program: RemoteProgram) -> Bool {
        launcher.bundleID(ofProcess: pid) == program.bundleID && launcher.teamID(ofProcess: pid) == program.teamID
    }

    private func wait(_ limit: Int, until ready: () -> Bool) async -> Bool {
        let start = clock.milliseconds
        while !ready() {
            guard clock.milliseconds - start < limit else { return false }
            do { try await clock.sleep(milliseconds: timing.poll) } catch { return false }
        }
        return true
    }

    private func fail(_ failure: AdminPasswordFailure) -> Result<Session, AdminPasswordError> {
        logger?.log(.adminPassword(result: failure.code, milliseconds: 0))
        return .failure(AdminPasswordError(failure: failure))
    }
}

public struct AdminPasswordError: Error, Equatable {
    public let failure: AdminPasswordFailure
}
