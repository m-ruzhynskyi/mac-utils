import Foundation
import MUCore

/// Файлы в окне MU Stream (контракт pc-files §6, `.audit/pc-files-1221/plan.md`): события окна → подсказка, проба папки
/// под курсором ПК, бросок, отмена и строка передачи на панели сеанса. Чистая логика: окно, MU Link и время — снаружи.
@MainActor
package final class PCStreamFiles {
    /// Фаза перетаскивания над окном (§6.1).
    package enum Phase: Sendable { case enter, move, exit }

    package struct Hooks {
        /// Номер текущего сеанса MU Stream: события другого — мимо.
        package var session: @MainActor () -> Int
        /// Почему файлы сейчас не уйдут; nil — можно.
        package var blocker: @MainActor () -> PCStreamDrop.Blocker?
        /// ПК умеет папку под курсором (`files-drop`).
        package var canProbe: @MainActor () -> Bool
        package var pcName: @MainActor () -> String
        /// Проба папки под курсором ПК (§7.2, `file-target` без `batch`); ответ — куда ляжет, nil — нет ответа.
        package var probe: @MainActor (_ drag: String, _ done: @escaping @MainActor (PCDropPlace?) -> Void) -> Void
        /// `files-target` текущему сеансу.
        package var target: @MainActor (_ on: Bool, _ text: String) -> Void
        /// `files-progress` текущему сеансу; `text` nil — спрятать.
        package var progress: @MainActor (_ text: String?, _ fraction: Double?, _ cancel: Bool) -> Void
        /// Отправить брошенное: `drag` — в папку под курсором, nil — в «С Mac».
        package var start: @MainActor (_ urls: [URL], _ drag: String?) -> Void
        /// «Отменить» на панели сеанса.
        package var cancel: @MainActor () -> Void
        /// Сказать человеку, почему брошенное не ушло.
        package var refuse: @MainActor (String) -> Void
        package var after: @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void
        package var now: @MainActor () -> TimeInterval
        package var newDrag: @MainActor () -> String

        package init(session: @escaping @MainActor () -> Int, blocker: @escaping @MainActor () -> PCStreamDrop.Blocker?, canProbe: @escaping @MainActor () -> Bool,
                     pcName: @escaping @MainActor () -> String,
                     probe: @escaping @MainActor (String, @escaping @MainActor (PCDropPlace?) -> Void) -> Void,
                     target: @escaping @MainActor (Bool, String) -> Void, progress: @escaping @MainActor (String?, Double?, Bool) -> Void,
                     start: @escaping @MainActor ([URL], String?) -> Void, cancel: @escaping @MainActor () -> Void, refuse: @escaping @MainActor (String) -> Void,
                     after: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { d, w in
                         DispatchQueue.main.asyncAfter(deadline: .now() + d) { MainActor.assumeIsolated { w() } }
                     },
                     now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                     newDrag: @escaping @MainActor () -> String = { UUID().uuidString.lowercased() }) {
            self.session = session; self.blocker = blocker; self.canProbe = canProbe; self.pcName = pcName; self.probe = probe
            self.target = target; self.progress = progress; self.start = start; self.cancel = cancel; self.refuse = refuse
            self.after = after; self.now = now; self.newDrag = newDrag
        }
    }

    /// Пробы — не чаще 4 раз в секунду (§7.2). С запасом: ровно 0,25 с при дрожании сети — это пять проб в секунду на ПК,
    /// лишняя получает «С Mac», и подсказка мигает.
    package static let probeGap: TimeInterval = 0.3
    /// Пока тянут над картинкой, проба повторяется и без движения: курсор стоит, а проба на ПК живёт 5 с (§7.2).
    package static let keepAlive: TimeInterval = 1
    /// Строка на панели — не чаще 2 раз в секунду (§6.4).
    package static let progressGap: TimeInterval = 0.5

    private struct Drag {
        var id: String
        var session: Int
        var count: Int
        var inside: Bool
        /// Этому перетаскиванию уже ответили `on: true` (без него MU Stream бросок не примет — §6.2).
        var on = false
        var place: PCDropPlace?
        /// Проба этого перетаскивания уже ушла: без неё ПК папку под курсором не даст (§7.2).
        var probed = false
        /// Что ответили последним: сменилось посреди перетаскивания (передача закончилась, связь пропала) — ответить заново.
        var blocker: PCStreamDrop.Blocker?
    }

    private let hooks: Hooks
    private var drag: Drag?
    private var lastProbe = -TimeInterval.infinity
    private var probeQueued = false
    /// Последняя строка, ушедшая на панель, и когда.
    private var shown: PCFileStreamLine?
    private var shownAt = -TimeInterval.infinity
    private var progressQueued = false
    private var latest: PCFileStreamLine?

    package init(hooks: Hooks) { self.hooks = hooks }

    /// Номер текущего перетаскивания (тесты).
    package var currentDrag: String? { drag?.id }

    // MARK: - События окна

    /// `files-drag` (§6.1): `inside` — точка на картинке (false — чёрная полоса).
    package func dragged(session: Int, phase: Phase, count: Int, inside: Bool) {
        guard session == hooks.session() else { return }
        switch phase {
        case .enter:
            drag = Drag(id: hooks.newDrag(), session: session, count: count, inside: inside)
            // `lastProbe` не сбрасываем: предел ПК — на сеанс, а не на перетаскивание (мышь туда-сюда через край окна).
            reply()
            probeIfNeeded()
            tick(id: drag?.id)
        case .move:
            guard drag?.session == session else {
                // `enter` пропустили (Mac Utils перезапустили посреди перетаскивания) — начать здесь.
                return dragged(session: session, phase: .enter, count: count, inside: inside)
            }
            let wasInside = drag?.inside
            drag?.count = count
            drag?.inside = inside
            if wasInside != inside { drag?.place = nil; reply() } else { refreshBlocker() }
            probeIfNeeded()
        case .exit:
            drag = nil
        }
    }

    /// `files-dropped` (§6.3).
    package func dropped(session: Int, paths: [String], inside: Bool, truncated: Bool) {
        guard session == hooks.session(), let current = drag, current.session == session else { return }
        drag = nil
        // Свой `on: true` в этом перетаскивании — иначе бросок не наш (MU Stream без него не принимает).
        guard current.on else { return }
        switch PCStreamDrop.decide(session: session, current: hooks.session(), paths: paths, pointInside: inside,
                                   truncated: truncated, drag: current.id, blocker: hooks.blocker()) {
        case .ignore: break
        case .refuse(let text): hooks.refuse(text)
        case let .send(urls, drag):
            // Курсор ПК доходит до точки броска — потом привязка пакета к папке под ним.
            let start: @MainActor () -> Void = { [hooks] in hooks.after(PCStreamDrop.settle) { hooks.start(urls, drag) } }
            guard let drag, !current.probed, hooks.canProbe() else { return start() }
            // Бросили раньше первой пробы (она ждала своей очереди) — проба сейчас, иначе ПК положит в «С Mac».
            let probe: @MainActor () -> Void = { [weak self, hooks] in
                self?.lastProbe = hooks.now()
                hooks.probe(drag) { _ in }
                start()
            }
            let wait = lastProbe + Self.probeGap - hooks.now()
            if wait > 0 { hooks.after(wait, probe) } else { probe() }
        }
    }

    /// `files-cancel` (§6.4): только текущего сеанса.
    package func cancelRequested(session: Int) {
        guard session == hooks.session() else { return }
        hooks.cancel()
    }

    /// Сеанс закончился или сменился.
    package func reset() {
        drag = nil
        shown = nil
        latest = nil
    }

    // MARK: - Подсказка и проба

    private func reply() {
        guard let d = drag else { return }
        let place: PCDropPlace? = d.inside ? d.place : .standard
        let blocker = hooks.blocker()
        drag?.blocker = blocker
        let hint = PCStreamDrop.hint(count: d.count, pcName: hooks.pcName(), place: place, blocker: blocker)
        if hint.on { drag?.on = true }
        hooks.target(hint.on, hint.text)
    }

    private func refreshBlocker() {
        guard let d = drag, hooks.blocker() != d.blocker else { return }
        reply()
    }

    /// Пока тянут — раз в секунду и без движения: ответ ещё верный, проба на ПК свежая.
    private func tick(id: String?) {
        hooks.after(Self.keepAlive) { [weak self] in
            guard let self, let id, self.drag?.id == id else { return }
            self.refreshBlocker()
            if self.hooks.now() - self.lastProbe >= Self.keepAlive - 0.01 { self.probeIfNeeded() }
            self.tick(id: id)
        }
    }

    private func probeIfNeeded() {
        guard let d = drag, d.inside, hooks.blocker() == nil, hooks.canProbe() else { return }
        let wait = lastProbe + Self.probeGap - hooks.now()
        if wait > 0 {
            guard !probeQueued else { return }
            probeQueued = true
            hooks.after(wait) { [weak self] in self?.probeQueued = false; self?.probeIfNeeded() }
            return
        }
        lastProbe = hooks.now()
        drag?.probed = true
        let id = d.id
        hooks.probe(id) { [weak self] place in
            // Поздний ответ: перетаскивание кончилось или началось новое — мимо.
            guard let self, self.drag?.id == id, self.drag?.inside == true, let place else { return }
            if self.drag?.place != place { self.drag?.place = place; self.reply() }
        }
    }

    // MARK: - Строка передачи

    /// Строка передачи (отправка или приём) → панель сеанса, не чаще 2 раз в секунду; конец и «спрятать» — сразу.
    package func line(_ line: PCFileStreamLine?) {
        latest = line
        guard line != shown else { return }
        let urgent = line == nil || line?.fraction == 1 || line?.cancellable != shown?.cancellable
        let wait = shownAt + Self.progressGap - hooks.now()
        if urgent || wait <= 0 { return show(line) }
        guard !progressQueued else { return }
        progressQueued = true
        hooks.after(wait) { [weak self] in
            guard let self else { return }
            self.progressQueued = false
            if self.latest != self.shown { self.show(self.latest) }
        }
    }

    private func show(_ line: PCFileStreamLine?) {
        shown = line
        shownAt = hooks.now()
        hooks.progress(line?.text, line?.fraction, line?.cancellable ?? false)
    }
}
