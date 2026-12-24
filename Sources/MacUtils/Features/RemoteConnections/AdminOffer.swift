import AppKit
import MUCore
import MUDesign
import MURemoteConnections
import MUWindowSnap

/// Окно сеанса как картинка. Кадры — только в памяти; в тестах — двойник.
@MainActor
protocol SessionCamera: AnyObject {
    /// true — сообщать о любом изменении, false — только о заметном.
    var closely: Bool { get set }
    func start(_ window: AXNode, onFrame: @escaping @MainActor (CGImage) -> Void) async -> Bool
    func stop()
    /// Свежий кадр прямо сейчас.
    func snapshot() async -> CGImage?
}

/// Что написано на подсказке.
struct AdminOfferContent: Equatable {
    var title: String
    var detail: String
    var hint: String?
    /// Надпись кнопки; nil — «Ввести пароль».
    var button: String?
    /// Есть кнопка.
    var canType = false
    var warning = false

    /// `prompt == nil` — экран не виден («Запись экрана» не разрешена), предложение сразу после подключения.
    static func offer(_ prompt: PasswordPrompt?, record: ConnectionRecord, window: String, exact: Bool) -> AdminOfferContent {
        if prompt?.kind == .secureAttention {
            let question = exact ? nil : L("В заголовке «%@» нет ID. Это тот компьютер?", window)
            return AdminOfferContent(title: L("Windows ждёт Ctrl+Alt+Del"), detail: question ?? "\(record.name) · \(record.displayID)",
                                     hint: L("Потом — пароль"), button: "Ctrl+Alt+Del", canType: true, warning: !exact)
        }
        if prompt?.user == .empty {
            return AdminOfferContent(title: L("Сначала введите имя"), detail: L("%@ · поле имени пустое", record.name), warning: true)
        }
        // Пустое поле имени распознавание тоже могло не прочитать: курсор тогда в нём, и пароль был бы виден.
        if prompt?.user == .unknown {
            return AdminOfferContent(title: L("Не видно имени пользователя"), detail: L("%@ · проверьте поле имени", record.name), warning: true)
        }
        var other: String?
        if let prompt, case .shown(let name) = prompt.user, prompt.match(account: record.account) == .different {
            other = L("На экране «%@», в подключении — «%@».", name, record.account)
        }
        if !exact {
            let question = L("В заголовке «%@» нет ID. Это тот компьютер?", window)
            return AdminOfferContent(title: L("Пароль от «%@»?", record.name), detail: [question, other].compactMap { $0 }.joined(separator: " "),
                                     hint: L("Да, это он"), canType: true, warning: true)
        }
        if let other {
            return AdminOfferContent(title: L("Другой пользователь"), detail: other, hint: L("Всё равно от «%@»", record.name),
                                     canType: true, warning: true)
        }
        let who = "\(record.name) · \(record.displayID)"
        switch prompt?.kind {
        case .signIn: return AdminOfferContent(title: L("Войти в Windows?"), detail: who, hint: L("Курсор — в поле «Пароль»"), canType: true)
        case .elevation: return AdminOfferContent(title: L("Нужен пароль админа"), detail: who, hint: L("Курсор — в поле «Пароль»"), canType: true)
        case .secureAttention, nil: return AdminOfferContent(title: L("Понадобится пароль админа?"), detail: who, hint: L("Когда появится запрос"), canType: true)
        }
    }
}

/// Сам предлагает ввести пароль администратора: на экране сеанса — вход в Windows, блокировка или запрос прав.
/// Только предлагает: вводит после щелчка человека `AdminPasswordTyper` со всеми его проверками.
/// Смотрит лишь на окно сеанса впереди и лишь тогда, когда у подключения есть пароль админа. Кадры и прочитанный текст
/// не сохраняются и в журнал не попадают.
@MainActor
final class AdminOffer {
    static let shared = AdminOffer(center: .shared)

    enum Phase: Equatable {
        case hidden
        case offer(AdminOfferContent)
        /// Свёрнутый ключик: запасной путь через 10 секунд.
        case pill
        case result(AdminOfferContent)
    }

    private struct Target {
        let session: AdminPasswordTyper.Session
        let record: ConnectionRecord
        /// Заголовок окна точно называет эту запись.
        let exact: Bool
    }

    /// Не чаще: распознавание занимает около 0,1 с ядра.
    static let pause: TimeInterval = 2
    static let foldAfter: TimeInterval = 10
    /// Экран так и ждёт Ctrl+Alt+Del — предложить снова.
    static let attentionPause: TimeInterval = 10

    private let center: RemoteConnectionsCenter
    var camera: SessionCamera = SessionStreamCamera()
    var recognize: @Sendable (CGImage) async -> [ScreenLine] = { image in
        await Task.detached(priority: .utility) { TextRecognizer.lines(image).map { ScreenLine($0.text, $0.box) } }.value
    }
    var logger: RemoteLogger = RemoteConnectionsLog()
    var canCapture: () -> Bool = { Permissions.screenRecording }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Рамка окна в координатах Accessibility (от верхнего левого угла).
    var frameOf: (AXNode) -> CGRect? = { ($0 as? SystemAXNode).flatMap { WindowTiler.frame(of: $0.element) } }
    var show: (Phase, CGRect?) -> Void = { AdminOfferPanel.shared.show($0, near: $1) }
    /// Номер окна; номера не повторяются, пока Mac включён.
    var numberOf: (AXNode) -> CGWindowID? = { ($0 as? SystemAXNode).flatMap { AXWindowID.of($0.element) } }
    /// Все окна программы, и с других рабочих столов тоже (Accessibility их не отдаёт). nil — узнать не удалось.
    var openWindows: (RemoteProgram) -> Set<CGWindowID>? = AdminOffer.windowNumbers
    /// Окно создаётся до первой подсказки, чтобы трансляция успела его исключить.
    var prepare: () -> Void = { AdminOfferPanel.shared.prepare() }

    private(set) var phase: Phase = .hidden {
        didSet { if phase != oldValue { render() } }
    }

    private var isOn = false
    private var activation: NSObjectProtocol?
    private var timer: Timer?
    private var target: Target?
    /// Окно, с которым делать нечего: полный обход его элементов — не каждую секунду.
    private var refused: (window: AXNode, title: String, until: TimeInterval)?
    /// Подключение Mac Utils: `before` — окна программы, открытые до него, в них чужие сеансы.
    private var connected: (record: ConnectionRecord, program: RemoteProgram, at: TimeInterval, before: Set<CGWindowID>,
                            window: AXNode?, title: String)?
    private var before: (program: RemoteProgram, windows: Set<CGWindowID>)?
    private var memories: [(window: AXNode, memory: PasswordOfferMemory)] = []
    private var fallbackWindows: [AXNode] = []
    private var isFallback = false
    private var prompt: PasswordPrompt?
    private var expires: TimeInterval?
    private var isTyping = false
    private var turn = 0
    /// ✕ на просьбе Ctrl+Alt+Del. Отдельно от `memories`: следующий за ней вход — уже другой запрос.
    private var isAttentionHidden = false
    /// Ctrl+Alt+Del только что отправлен в это окно: экран меняется не сразу, вторая подсказка не нужна.
    private var attentionSent: (window: AXNode, until: TimeInterval)?
    private var logged = ""
    private var latest: CGImage?
    private var isLooking = false
    private var lastLook: TimeInterval = -.infinity
    private var isWarm = false
    /// Работа, которую ждут тесты.
    private(set) var work: Task<Void, Never>?

    init(center: RemoteConnectionsCenter) { self.center = center }

    // MARK: Включение

    /// Вызывается на каждую смену настроек.
    func sync() {
        let wanted = center.offersAdminPassword && center.fileURL != nil
        guard wanted != isOn else { return }
        isOn = wanted
        if wanted {
            activation = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appChanged() }
            }
            appChanged()
        } else {
            if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
            activation = nil
            stopTimer()
            leave()
            connected = nil
            attentionSent = nil
            before = nil
            memories = []
            fallbackWindows = []
            refused = nil
        }
    }

    /// Секундный опрос идёт, только пока впереди AnyDesk или TeamViewer.
    private func appChanged() {
        guard center.adminTyper.frontWindow() != nil else {
            stopTimer()
            return leave()
        }
        if timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        warmUp()
        tick()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Самый первый вызов распознавания Mac готовит десятки секунд — заранее, а не когда запрос уже на экране.
    private func warmUp() {
        guard !isWarm, canCapture(), let image = Self.sample() else { return }
        isWarm = true
        let recognize = recognize
        Task { _ = await recognize(image) }
    }

    private static func sample() -> CGImage? {
        guard let c = CGContext(data: nil, width: 160, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        ("Windows" as NSString).draw(at: NSPoint(x: 10, y: 10), withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.white])
        return c.makeImage()
    }

    // MARK: Чьё окно впереди

    /// Перед открытием сеанса: запомнить уже открытые окна программы.
    func connecting(_ program: RemoteProgram) {
        connected = nil
        before = isOn ? openWindows(program).map { (program, $0) } : nil
    }

    private nonisolated static func windowNumbers(of program: RemoteProgram) -> Set<CGWindowID>? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: program.bundleID).map(\.processIdentifier))
        guard !pids.isEmpty else { return [] }
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return Set(list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid) else { return nil }
            return info[kCGWindowNumber as String] as? CGWindowID
        })
    }

    /// Mac Utils сам подключился к этой записи: следующее новое окно этой программы — её.
    func connected(_ record: ConnectionRecord, _ program: RemoteProgram) {
        guard isOn else { return }
        connected = before.flatMap { $0.program == program ? (record, program, now(), $0.windows, nil, "") : nil }
        before = nil
        refused = nil
        leave()
        appChanged()
    }

    func tick() {
        guard isOn, !isTyping else { return }
        guard let front = center.adminTyper.frontWindow() else { return leave() }
        if let target, front.window.isSame(as: target.session.window), front.title == target.session.title {
            expire()
            // Неподвижный экран новых кадров не даёт.
            if prompt?.kind == .secureAttention, phase == .hidden, !isAttentionHidden, attentionSent != nil, !wasAttentionSent(target) {
                attentionSent = nil
                apply(prompt, isRejected: false)
            }
            if phase != .hidden { show(phase, frameOf(front.window)) }
            return
        }
        if let refused, refused.window.isSame(as: front.window), refused.title == front.title, now() < refused.until { return }
        leave()
        guard case .success(let session) = center.adminTyper.frontSession(quietly: true), let (record, exact) = record(for: session),
              record.hasAccountPassword else {
            log("unbound")
            refused = (front.window, front.title, now() + 5)
            return
        }
        refused = nil
        target = Target(session: session, record: record, exact: exact)
        begin()
    }

    /// Запись точно названа заголовком — или к ней только что подключился сам Mac Utils, окно открылось после этого и заголовок
    /// этому не противоречит. Позже минуты сменился заголовок — в окне уже может быть другой сеанс.
    private func record(for session: AdminPasswordTyper.Session) -> (ConnectionRecord, Bool)? {
        center.start()
        let records = center.snapshot.records
        if case .one(let record) = SessionTitle.match(session.title, program: session.program, records: records) { return (record, true) }
        guard let link = connected, link.program == session.program, records.contains(link.record),
              let number = numberOf(session.window), !link.before.contains(number),
              link.window.map({ $0.isSame(as: session.window) }) ?? true,
              now() - link.at < 60 || (link.window != nil && link.title == session.title),
              SessionTitle.permission(session.title, program: session.program, record: link.record, among: records) == .askFirst
        else { return nil }
        connected?.window = session.window
        connected?.title = session.title
        return (link.record, false)
    }

    private func leave() {
        turn += 1
        target = nil
        prompt = nil
        isAttentionHidden = false
        latest = nil
        isFallback = false
        expires = nil
        camera.stop()
        phase = .hidden
    }

    private func begin() {
        prepare()
        guard canCapture(), let target else { return fallBack() }
        camera.closely = false
        let turn = turn
        work = Task { [weak self] in
            guard let self else { return }
            let started = await self.camera.start(target.session.window) { [weak self] image in
                guard let self, turn == self.turn else { return }
                self.look(image)
            }
            if !started, turn == self.turn { self.fallBack() }
        }
    }

    /// Б: экран не виден — предложить один раз на окно, потом ключик.
    private func fallBack() {
        guard let target else { return }
        log("fallback")
        isFallback = true
        if fallbackWindows.contains(where: { $0.isSame(as: target.session.window) }) { return phase = .pill }
        fallbackWindows = fallbackWindows.suffix(7) + [target.session.window]
        openFallback()
    }

    private func openFallback() {
        guard let target else { return }
        expires = now() + Self.foldAfter
        phase = .offer(.offer(nil, record: target.record, window: target.session.title, exact: target.exact))
    }

    private func expire() {
        guard let end = expires, now() >= end else { return }
        expires = nil
        phase = isFallback ? .pill : .hidden
    }

    // MARK: Что на экране

    private func look(_ image: CGImage) {
        latest = image
        guard !isLooking else { return }
        isLooking = true
        work = Task { [weak self] in
            while let self, self.latest != nil {
                let wait = self.lastLook + Self.pause - self.now()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard let image = self.latest else { break }
                self.latest = nil
                let turn = self.turn
                let seen = await self.read(image)
                self.lastLook = self.now()
                if turn == self.turn { self.apply(seen.prompt, isRejected: seen.isRejected) }
            }
            self?.isLooking = false
        }
    }

    /// Сначала — сам удалённый экран без полей вокруг. Границы могли определиться неверно (тёмные обои) — тогда всё окно.
    private func read(_ image: CGImage) async -> (prompt: PasswordPrompt?, isRejected: Bool) {
        let recognize = recognize, top = target.map(chrome) ?? 0
        var isRejected = false
        if let screen = RemotePicture.cut(image) {
            let lines = await recognize(screen)
            isRejected = PasswordPromptDetector.isRejection(lines)
            if let prompt = PasswordPromptDetector.find(in: lines) { return (prompt, isRejected) }
        }
        let lines = await recognize(image)
        return (PasswordPromptDetector.find(in: lines, top: top), isRejected || PasswordPromptDetector.isRejection(lines))
    }

    /// Только код и только когда сменился.
    private func log(_ state: String) {
        guard state != logged else { return }
        logged = state
        logger.log(.adminOffer(state: state))
    }

    private static func code(_ prompt: PasswordPrompt?) -> String {
        switch prompt?.kind {
        case nil: return "noprompt"
        case .signIn: return "signin"
        case .elevation: return "elevation"
        case .secureAttention: return "ctrlaltdel"
        }
    }

    private func apply(_ found: PasswordPrompt?, isRejected: Bool) {
        guard let target, !isTyping, !isFallback else { return }
        prompt = found
        camera.closely = found != nil
        var memory = memory(of: target.session.window)
        if isRejected { memory.rejected(at: now()) }
        var allowed = false
        if found?.kind == .secureAttention {
            memory.gone(at: now())
            allowed = !isAttentionHidden && !wasAttentionSent(target)
        } else {
            isAttentionHidden = false
            if found != nil { allowed = memory.seen(at: now()) } else { memory.gone(at: now()) }
        }
        log(Self.code(found) + (found != nil && !allowed ? "_quiet" : ""))
        remember(memory, target.session.window)
        if let found, allowed {
            expires = nil
            phase = .offer(.offer(found, record: target.record, window: target.session.title, exact: target.exact))
        } else if case .offer = phase {
            phase = .hidden
        }
    }

    /// Доля картинки, занятая заголовком и панелью программы. На весь экран их нет.
    private func chrome(_ target: Target) -> CGFloat {
        guard let frame = frameOf(target.session.window), frame.height > 0,
              !NSScreen.screens.contains(where: { $0.frame.size == frame.size }) else { return 0 }
        return min(0.2, 96 / frame.height)
    }

    private func memory(of window: AXNode) -> PasswordOfferMemory {
        memories.first { $0.window.isSame(as: window) }?.memory ?? PasswordOfferMemory()
    }

    private func remember(_ memory: PasswordOfferMemory, _ window: AXNode) {
        memories.removeAll { $0.window.isSame(as: window) }
        memories = memories.suffix(7) + [(window, memory)]
    }

    // MARK: Ответ человека

    /// ✕: для этого запроса больше не показывать; в запасном пути — свернуть.
    func dismiss() {
        expires = nil
        if isFallback { return phase = .pill }
        if prompt?.kind == .secureAttention {
            isAttentionHidden = true
        } else if let window = target?.session.window, case .offer = phase {
            var memory = memory(of: window)
            memory.dismissed()
            remember(memory, window)
        }
        phase = .hidden
    }

    /// Щелчок по ключику.
    func unfold() {
        guard phase == .pill else { return }
        openFallback()
    }

    /// Щелчок «Ввести пароль» — единственный путь к вводу отсюда.
    func accept() {
        guard case .offer(let content) = phase, content.canType, let target, !isTyping else { return }
        isTyping = true
        expires = nil
        let asked = prompt
        phase = .hidden
        if asked?.kind == .secureAttention { return sendCtrlAltDel(asked, target) }
        work = Task { [weak self] in
            guard let self else { return }
            // Подсказка с вопросом показала и запись, и заголовок окна — щелчок по ней и есть подтверждение.
            let failure = await self.center.typeOfferedPassword(into: target.session, record: target.record, confirmed: !target.exact,
                                                                stillAsked: { [weak self] in await self?.isStillThere(asked, target) ?? false })
            self.isTyping = false
            var typed = failure == nil
            if case .interrupted(partial: true)? = failure { typed = true }
            if typed {
                var memory = self.memory(of: target.session.window)
                memory.typed(at: self.now())
                self.remember(memory, target.session.window)
            }
            // Человек уже ушёл в другое окно — итог показываем всё равно: ввод мог прерваться на середине.
            self.expires = self.now() + (failure == nil ? 2.5 : 10)
            self.phase = .result(Self.result(failure, target.record))
            if self.timer == nil { self.hideResultLater(failure == nil ? 2.5 : 10) }
        }
    }

    private func wasAttentionSent(_ target: Target) -> Bool {
        attentionSent.map { $0.window.isSame(as: target.session.window) && now() < $0.until } ?? false
    }

    /// Экран «Нажмите Ctrl+Alt+Del»: после отправки Windows покажет вход, и подсказка предложит пароль.
    private func sendCtrlAltDel(_ asked: PasswordPrompt?, _ target: Target) {
        work = Task { [weak self] in
            guard let self else { return }
            let failure = await self.center.sendOfferedCtrlAltDel(into: target.session, record: target.record, confirmed: !target.exact,
                                                                  stillAsked: { [weak self] in await self?.isStillThere(asked, target) ?? false })
            self.isTyping = false
            guard let failure else { return self.attentionSent = (target.session.window, self.now() + Self.attentionPause) }
            let c = RemoteHUDContent.ctrlAltDel(failure, record: target.record)
            self.expires = self.now() + 10
            self.phase = .result(AdminOfferContent(title: c.title, detail: c.detail ?? "", warning: true))
            if self.timer == nil { self.hideResultLater(10) }
        }
    }

    /// Опрос уже остановлен (впереди другая программа) — погасить самим.
    private func hideResultLater(_ seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if case .result? = self?.phase { self?.phase = .hidden }
        }
    }

    /// Последний взгляд перед вводом: на экране всё тот же запрос. В запасном пути смотреть нечем.
    private func isStillThere(_ asked: PasswordPrompt?, _ target: Target) async -> Bool {
        guard let asked else { return isFallback }
        guard let image = await camera.snapshot() else { return false }
        return await read(image).prompt.map { $0.isSame(as: asked) } ?? false
    }

    private static func result(_ failure: AdminPasswordFailure?, _ record: ConnectionRecord) -> AdminOfferContent {
        let c = failure.map { RemoteHUDContent.adminPassword($0, record: record) } ?? .adminPasswordTyped(record)
        return AdminOfferContent(title: c.title, detail: c.detail ?? "", warning: failure != nil)
    }

    private func render() {
        show(phase, target.flatMap { frameOf($0.session.window) })
    }
}
