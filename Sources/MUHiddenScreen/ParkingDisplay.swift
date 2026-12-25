import AppKit
import MUCore

/// Запасное место для окон, которые за угол экрана не ставятся: виртуальный дисплей тем же способом, что у «Скрытого экрана».
/// Экран при его создании мигает, поэтому без нужды не создаём, а снимаем не сразу. Держит его процесс-помощник: Mac Utils упала —
/// дисплей пропадает, и macOS сама возвращает окна на экран.
@MainActor
final class ParkingDisplay {
    /// Дисплей пропал не по нашей воле.
    var onLost: () -> Void = {}
    private(set) var frame = CGRect.null
    private let system: ParkingSystem
    private var host: DisplayHosting?
    private var id = kCGNullDirectDisplay
    private var opening: [CheckedContinuation<Bool, Never>] = []
    private var monitors: [Any] = []
    private var idleSince: TimeInterval?
    /// Окна, которые сдвинуть не вышло: каждую секунду не пробуем.
    private var stuck: Set<CGWindowID> = []
    /// Тайные программы, чьи окна здесь стоят: дисплея не станет — прячем их раньше, чем они покажутся.
    private var secret: Set<pid_t> = []

    init(system: ParkingSystem) { self.system = system }

    var isOpen: Bool { id != kCGNullDirectDisplay }

    func open(for window: CGRect) async -> Bool {
        if isOpen { return true }
        return await withCheckedContinuation { waiting in
            opening.append(waiting)
            guard opening.count == 1 else { return }
            let host = system.host()
            self.host = host
            host.open(size: ParkingRules.displaySize(for: window, physical: system.physical()), apps: [], onReady: { [weak self, weak host] result in
                guard let self, let host, self.host === host else { return }
                switch result {
                case .success(let id): opened(id)
                case .failure(let error):
                    Log.hiddenScreen.error("запасное место для убранных окон не создано: \(String(describing: error), privacy: .public)")
                    close("не создано")  // l10n: data — причина для журнала
                }
            }, onLost: { [weak self, weak host] in
                guard let self, let host, self.host === host else { return }
                close("дисплей пропал")  // l10n: data — причина для журнала
                onLost()
            })
        }
    }

    private func opened(_ id: CGDirectDisplayID) {
        self.id = id
        frame = system.settle(id)
        Log.hiddenScreen.info("запасное место для убранных окон создано")
        if system.usesTimer {
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in MainActor.assumeIsolated { self?.guardPointer() } }) { monitors.append(monitor) }
            if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in MainActor.assumeIsolated { self?.guardPointer() }; return event }) { monitors.append(monitor) }
        }
        finishOpening(true)
    }

    private func finishOpening(_ isOpen: Bool) {
        let waiting = opening
        opening = []
        waiting.forEach { $0.resume(returning: isOpen) }
    }

    /// Окна, которые нужно вернуть, к этому времени уже возвращены.
    func close(_ reason: String) {
        guard host != nil else { return }
        if isOpen {
            for pid in secret.union(all(system.windows()).filter { system.isSecret($0.bundleID) }.map(\.pid)) { system.hide(pid) }
        }
        monitors.forEach(NSEvent.removeMonitor)
        (monitors, id, frame, idleSince, stuck, secret) = ([], kCGNullDirectDisplay, .null, nil, [], [])
        host?.close(hiding: false)
        host = nil
        finishOpening(false)
        Log.hiddenScreen.info("запасное место для убранных окон снято: \(reason, privacy: .public)")
    }

    /// Курсор на невидимый дисплей не пускаем.
    func guardPointer() {
        guard isOpen, let now = system.pointer(), frame.contains(now),
              let back = HiddenScreenGeometry.pullBack(now, hidden: frame, physical: system.physical()) else { return }
        system.warp(back)
    }

    private func all(_ windows: [HiddenWindowInfo]) -> [HiddenWindowInfo] { WarmDisplayRules.strayWindows(windows, on: frame, selfPID: getpid()) }

    /// Раз в секунду. `mine` — убранные сюда окна, они нужны здесь; остальные (программа открыла новое рядом с убранным) — на экран:
    /// тут их не увидеть и не закрыть. true — дисплей снят: давно не нужен.
    func check(_ windows: [HiddenWindowInfo], mine: Set<CGWindowID>, needed: Bool) -> Bool {
        guard isOpen else { return false }
        // Другой виртуальный дисплей («Скрытый экран») мог сдвинуть наш.
        let bounds = system.bounds(id)
        if !bounds.isEmpty { frame = bounds }
        guardPointer()
        let here = all(windows), physical = system.physical()
        secret = Set(here.filter { system.isSecret($0.bundleID) }.map(\.pid))
        for stray in here where stray.layer >= 0 && !mine.contains(stray.id) && !stuck.contains(stray.id) && !system.isSecret(stray.bundleID) {
            guard let main = physical.first, !system.move(stray, CGPoint(x: main.minX + 40, y: main.minY + 60), stray.frame.size) else { continue }
            stuck.insert(stray.id)
        }
        guard !needed, secret.isEmpty else { idleSince = nil; return false }
        let since = idleSince ?? system.now()
        idleSince = since
        guard system.now() - since >= WarmDisplayRules.idleLimit else { return false }
        close("давно не нужно")  // l10n: data — причина для журнала
        return true
    }
}
