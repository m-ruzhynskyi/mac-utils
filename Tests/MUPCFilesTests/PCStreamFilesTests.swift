import XCTest
import MUCore
@testable import MUPCFiles

/// Склейка окна MU Stream и файлов (pc-files §6, plan.md §7): files-drag → files-target и пробы, files-dropped → отправка
/// с тем же `drag`, чужой сеанс мимо, поздние ответы мимо, пробы ≤ 4/с и раз в секунду без движения, строка ≤ 2/с.
@MainActor
final class PCStreamFilesTests: XCTestCase {
    private final class Rig {
        var now: TimeInterval = 0
        var session = 7
        var blocker: PCStreamDrop.Blocker?
        var canProbe = true
        var targets: [(on: Bool, text: String)] = []
        var probes: [String] = []
        var answers: [@MainActor (PCDropPlace?) -> Void] = []
        var started: [(urls: [URL], drag: String?)] = []
        var progress: [String?] = []
        var refused: [String] = []
        var cancels = 0
        var timers: [(at: TimeInterval, work: @MainActor () -> Void)] = []
        var drags = 0

        /// Время вперёд: сработать всё, что подошло (и то, что они сами поставили).
        @MainActor func advance(_ dt: TimeInterval) {
            let end = now + dt
            while let i = timers.indices.filter({ timers[$0].at <= end }).min(by: { timers[$0].at < timers[$1].at }) {
                let t = timers.remove(at: i)
                now = max(now, t.at)
                t.work()
            }
            now = end
        }
    }

    private func make(_ rig: Rig) -> PCStreamFiles {
        PCStreamFiles(hooks: .init(
            session: { rig.session }, blocker: { rig.blocker }, canProbe: { rig.canProbe }, pcName: { "Рабочий ПК" },
            probe: { drag, done in rig.probes.append(drag); rig.answers.append(done) },
            target: { rig.targets.append(($0, $1)) },
            progress: { text, _, _ in rig.progress.append(text) },
            start: { rig.started.append(($0, $1)) },
            cancel: { rig.cancels += 1 },
            refuse: { rig.refused.append($0) },
            after: { d, w in rig.timers.append((rig.now + d, w)) },
            now: { rig.now },
            newDrag: { rig.drags += 1; return "drag-\(rig.drags)" }))
    }

    func testDragProbeDropChain() {
        let rig = Rig(), files = make(rig)
        files.dragged(session: 7, phase: .enter, count: 3, inside: true)
        XCTAssertEqual(rig.targets.last?.on, true)
        XCTAssertEqual(rig.targets.last?.text, "Отпустите: 3 файла на «Рабочий ПК»")
        XCTAssertEqual(rig.probes, ["drag-1"])
        rig.answers[0](.folder("Отчёты"))
        XCTAssertEqual(rig.targets.last?.text, "Отпустите: 3 файла в «Отчёты» на «Рабочий ПК»")

        files.dropped(session: 7, paths: ["/Users/u/Desktop/Отчёт.xlsx", "relative"], inside: true, truncated: false)
        XCTAssertTrue(rig.started.isEmpty, "сначала курсор ПК доходит до точки броска")
        rig.advance(PCStreamDrop.settle)
        XCTAssertEqual(rig.started.count, 1)
        XCTAssertEqual(rig.started[0].urls.map(\.path), ["/Users/u/Desktop/Отчёт.xlsx"])
        XCTAssertEqual(rig.started[0].drag, "drag-1", "тот же drag, что у пробы")
        XCTAssertNil(files.currentDrag)

        // Чёрная полоса: подсказка «в «С Mac»», без пробы, отправка без drag.
        files.dragged(session: 7, phase: .enter, count: 1, inside: false)
        XCTAssertEqual(rig.targets.last?.text, "Отпустите: 1 файл в «С Mac» на «Рабочий ПК»")
        XCTAssertEqual(rig.probes.count, 1)
        files.dropped(session: 7, paths: ["/tmp/a.txt"], inside: false, truncated: false)
        rig.advance(1)
        XCTAssertEqual(rig.started.last?.drag, .some(nil))
    }

    func testForeignSessionLateAnswersAndOwnOn() {
        let rig = Rig(), files = make(rig)
        // Чужой сеанс — молча мимо: ни подсказки, ни броска, ни отмены.
        files.dragged(session: 6, phase: .enter, count: 1, inside: true)
        files.dropped(session: 6, paths: ["/tmp/a"], inside: true, truncated: false)
        files.cancelRequested(session: 6)
        rig.advance(1)
        XCTAssertTrue(rig.targets.isEmpty && rig.probes.isEmpty && rig.started.isEmpty)
        XCTAssertEqual(rig.cancels, 0)
        files.cancelRequested(session: 7)
        XCTAssertEqual(rig.cancels, 1)

        // Ответ пробы после exit и в следующем перетаскивании — мимо.
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        let stale = rig.answers[0]
        files.dragged(session: 7, phase: .exit, count: 1, inside: false)
        stale(.folder("Старое"))
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        let shown = rig.targets.count
        stale(.folder("Старое"))
        XCTAssertEqual(rig.targets.count, shown)
        XCTAssertFalse(rig.targets.contains { $0.text.contains("Старое") })

        // Нельзя (выключено) — on:false; бросок без своего on:true — не наш.
        files.dragged(session: 7, phase: .exit, count: 1, inside: false)
        rig.blocker = .off
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        XCTAssertEqual(rig.targets.last?.on, false)
        files.dropped(session: 7, paths: ["/tmp/a"], inside: true, truncated: false)
        rig.advance(1)
        XCTAssertTrue(rig.started.isEmpty)
        XCTAssertTrue(rig.refused.isEmpty)

        // on:true был, а к броску стало занято — сказать, не слать.
        rig.blocker = nil
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        rig.blocker = .busy
        files.dropped(session: 7, paths: ["/tmp/a"], inside: true, truncated: false)
        XCTAssertEqual(rig.refused, [PCFileTransfer.busyText])
        // Слишком много путей — тоже словами.
        rig.blocker = nil
        files.dragged(session: 7, phase: .enter, count: 900, inside: true)
        files.dropped(session: 7, paths: ["/tmp/a"], inside: true, truncated: true)
        XCTAssertEqual(rig.refused.last, "Слишком много файлов за раз — перетащите их папкой")
    }

    func testProbeRateAndKeepAlive() {
        let rig = Rig(), files = make(rig)
        files.dragged(session: 7, phase: .enter, count: 2, inside: true)
        // 20 движений за секунду — не больше 4 проб в секунду.
        for _ in 0..<20 {
            rig.advance(0.05)
            files.dragged(session: 7, phase: .move, count: 2, inside: true)
        }
        XCTAssertEqual(rig.probes.count, 4, "с запасом: пятая за секунду получила бы от ПК «С Mac»")
        // Мышь туда-сюда через край окна — новые перетаскивания, а предел ПК — на весь сеанс.
        var times: [TimeInterval] = []
        for _ in 0..<40 {
            let was = rig.probes.count
            files.dragged(session: 7, phase: .exit, count: 2, inside: false)
            files.dragged(session: 7, phase: .enter, count: 2, inside: true)
            rig.advance(0.05)
            if rig.probes.count > was { times.append(rig.now) }
        }
        XCTAssertGreaterThanOrEqual(times.count, 5)
        for t in times { XCTAssertLessThanOrEqual(times.filter { $0 >= t && $0 < t + 1.02 }.count, 4, "не больше 4 за секунду") }
        rig.advance(PCStreamFiles.probeGap)
        let last = files.currentDrag
        // Курсор стоит (MU Stream не шлёт move без сдвига) — проба всё равно раз в секунду: на ПК она живёт 5 с.
        let before = rig.probes.count
        rig.advance(6)
        XCTAssertGreaterThanOrEqual(rig.probes.count - before, 5)
        XCTAssertLessThanOrEqual(rig.probes.count - before, 7)
        XCTAssertEqual(Set(rig.probes.suffix(5)), [last], "пробы — только текущего перетаскивания")
        // Кончилось — проб нет.
        files.dragged(session: 7, phase: .exit, count: 2, inside: false)
        let after = rig.probes.count
        rig.advance(5)
        XCTAssertEqual(rig.probes.count, after)
        // ПК без files-drop — не пробуем, подсказка общая.
        rig.canProbe = false
        files.dragged(session: 7, phase: .enter, count: 2, inside: true)
        rig.advance(3)
        XCTAssertEqual(rig.probes.count, after)
        XCTAssertEqual(rig.targets.last?.on, true)
    }

    /// Бросили раньше, чем первая проба дождалась очереди: проба уходит до отправки, иначе ПК положит в «С Mac».
    func testDropBeforeFirstProbeStillProbes() {
        let rig = Rig(), files = make(rig)
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        files.dragged(session: 7, phase: .exit, count: 1, inside: false)
        rig.advance(0.05)
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        XCTAssertEqual(rig.probes, ["drag-1"], "вторая ждёт предела")
        files.dropped(session: 7, paths: ["/tmp/a"], inside: true, truncated: false)
        XCTAssertTrue(rig.started.isEmpty)
        rig.advance(PCStreamFiles.probeGap + PCStreamDrop.settle)
        XCTAssertEqual(rig.probes, ["drag-1", "drag-2"])
        XCTAssertEqual(rig.started.map(\.drag), ["drag-2"])
    }

    /// Передача закончилась посреди перетаскивания — «нельзя» сменяется на «отпустите», хотя мышь стоит; и обратно.
    func testBlockerChangeDuringDragRefreshesHint() {
        let rig = Rig(), files = make(rig)
        rig.blocker = .busy
        files.dragged(session: 7, phase: .enter, count: 1, inside: true)
        XCTAssertEqual(rig.targets.map(\.on), [false])
        rig.advance(3)
        XCTAssertEqual(rig.targets.count, 1, "ничего не сменилось — не повторять")
        rig.blocker = nil
        rig.advance(PCStreamFiles.keepAlive)
        XCTAssertEqual(rig.targets.map(\.on), [false, true])
        XCTAssertEqual(rig.probes, ["drag-1"], "и папка под курсором спрошена")
        rig.blocker = .noLink
        files.dragged(session: 7, phase: .move, count: 1, inside: true)
        XCTAssertEqual(rig.targets.map(\.on), [false, true, false])
    }

    func testProgressThrottle() {
        let rig = Rig(), files = make(rig)
        func line(_ t: String, _ f: Double?, _ c: Bool = true) -> PCFileStreamLine { .init(text: t, fraction: f, cancellable: c) }
        files.line(line("1", 0.1))
        files.line(line("2", 0.2))
        files.line(line("3", 0.3))
        XCTAssertEqual(rig.progress, ["1"])
        rig.advance(PCStreamFiles.progressGap)
        XCTAssertEqual(rig.progress, ["1", "3"], "последняя — после паузы")
        files.line(line("Готово", 1, false))
        XCTAssertEqual(rig.progress.last, "Готово", "конец — сразу")
        files.line(nil)
        XCTAssertEqual(rig.progress.last, .some(nil), "спрятать — сразу")
        rig.advance(2)
        XCTAssertEqual(rig.progress.count, 4)
    }

    /// В окне — другой ПК, чем тот, куда уходят файлы: подсказка «нельзя» с именем того ПК, брошенное не уходит.
    func testOtherPCBlocksDrop() {
        let hint = PCStreamDrop.hint(count: 1, pcName: "B", place: nil, blocker: .otherPC("A"))
        XCTAssertFalse(hint.on)
        XCTAssertEqual(hint.text, PCStreamDrop.text(.otherPC("A")))
        let decision = PCStreamDrop.decide(session: 1, current: 1, paths: ["/tmp/a.txt"], pointInside: true, truncated: false,
                                           drag: "d", blocker: .otherPC("A"))
        guard case .refuse(let text) = decision else { return XCTFail("\(decision)") }
        XCTAssertEqual(text, PCStreamDrop.text(.otherPC("A")))
    }
}
