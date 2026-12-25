import AppKit
import XCTest
@testable import MacUtils
@testable import MUAnnotate
@testable import MUCore
@testable import MUScreenShare

/// Плашка транслирующего: скрытие, возврат, первая подсказка; фигуры зрителя; запрет рисования.
@MainActor
final class ShareBarTests: XCTestCase {
    private var explained: Any?

    override func setUp() async throws {
        explained = UserDefaults.standard.object(forKey: Pref.shareBarHideExplained)
        UserDefaults.standard.removeObject(forKey: Pref.shareBarHideExplained)
        ShareBar.shared.end()
    }

    override func tearDown() async throws {
        ShareBar.shared.end()
        UserDefaults.standard.set(explained, forKey: Pref.shareBarHideExplained)
    }

    /// Первый раз — подсказка, как вернуть; дальше — сразу.
    func testFirstHideExplainsHowToReturn() {
        let bar = ShareBar.shared
        bar.hide()
        XCTAssertFalse(bar.hidden)
        XCTAssertEqual(bar.section, .hideHint)
        bar.confirmHide()
        XCTAssertTrue(bar.hidden)
        XCTAssertNil(bar.section)
        bar.show()
        XCTAssertFalse(bar.hidden)
        bar.hide()
        XCTAssertTrue(bar.hidden, "второй раз — без вопроса")
    }

    /// Выбор — до конца трансляции: следующая начинается с плашкой.
    func testHiddenOnlyUntilBroadcastEnds() {
        UserDefaults.standard.set(true, forKey: Pref.shareBarHideExplained)
        ShareBar.shared.hide()
        ShareBar.shared.end()
        XCTAssertFalse(ShareBar.shared.hidden)
    }

    func testLostConnectionIsShownEvenWhenHidden() {
        XCTAssertTrue(ShareBar.isShown(hidden: false, reconnecting: false))
        XCTAssertFalse(ShareBar.isShown(hidden: true, reconnecting: false))
        XCTAssertTrue(ShareBar.isShown(hidden: true, reconnecting: true))
    }

    /// Меню значка «Эфир»: вернуть плашку и завершить можно и без неё.
    func testStatusMenuBringsBarBackAndStops() {
        UserDefaults.standard.set(true, forKey: Pref.shareBarHideExplained)
        XCTAssertTrue(ShareBar.shared.menu().items[0].title.hasPrefix("Скрыть плашку"))
        ShareBar.shared.hide()
        let items = ShareBar.shared.menu().items
        XCTAssertTrue(items[0].title.hasPrefix("Показать плашку"))
        XCTAssertEqual(items.last?.title, "Завершить трансляцию")
        XCTAssertTrue(items.filter { !$0.isSeparatorItem }.allSatisfy { $0.isEnabled && $0.target != nil })
    }

    func testDrawingForShareEndsWithBroadcast() {
        let annotator = ScreenAnnotator.shared
        defer { annotator.stop() }
        annotator.clickThrough = true
        annotator.startForShare(on: nil)
        guard annotator.isActive else { return } // нет экрана (CI без монитора)
        XCTAssertTrue(annotator.forShare)
        XCTAssertFalse(annotator.clickThrough, "сразу можно рисовать")
        XCTAssertNotNil(annotator.toolbarWindowNumber)
        annotator.stopForShare()
        XCTAssertFalse(annotator.isActive)
        annotator.start()
        annotator.stopForShare()
        XCTAssertTrue(annotator.isActive, "своё рисование конец трансляции не трогает")
    }

    /// Рисовали сами (⌃⌥A), потом нажали «Рисовать» на плашке: рисунок остаётся, панель — для зрителей.
    func testDrawingForShareKeepsOwnDrawing() {
        let annotator = ScreenAnnotator.shared
        defer { annotator.stop() }
        annotator.start()
        guard annotator.isActive, let old = annotator.toolbarWindowNumber else { return } // нет экрана (CI без монитора)
        annotator.commit(AnnotationStroke(display: 1, tool: .pen, color: .systemRed, points: [.zero, CGPoint(x: 5, y: 5)]))
        annotator.startForShare(on: nil)
        XCTAssertTrue(annotator.forShare)
        XCTAssertFalse(annotator.store.isEmpty)
        XCTAssertNotEqual(annotator.toolbarWindowNumber, old)
    }

    /// Окна плашки ждут фильтра, но без трансляции ждать нечего: сообщение приходит всегда и по порядку.
    func testHideFromViewersAlwaysReports() async {
        var order: [Int] = []
        await withCheckedContinuation { done in
            ScreenShare.shared.hideFromViewers { order.append($0 ? 1 : -1) }
            ScreenShare.shared.hideFromViewers { order.append($0 ? 2 : -2); done.resume() }
        }
        XCTAssertEqual(order, [1, 2])
    }

    /// Система зависла — плашка всё равно появится, очередь идёт дальше.
    func testFilterUpdateHasTimeLimit() async {
        let late = await ScreenShare.finishes(within: 0.05) { try? await Task.sleep(for: .seconds(1)); return true }
        XCTAssertFalse(late)
        let quick = await ScreenShare.finishes(within: 5) { true }
        XCTAssertTrue(quick)
        let failed = await ScreenShare.finishes(within: 5) { false }
        XCTAssertFalse(failed, "ошибка системы — не «убрано»")
    }

    /// Подсказка `.help` — отдельное окно, которого нет в списке скрытых от зрителей.
    func testNoTooltipsOnBarSeenByViewers() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bar = try String(contentsOf: root.appendingPathComponent("Sources/MUScreenShare/ShareBar.swift"), encoding: .utf8)
        XCTAssertFalse(bar.contains(".help("))
        let annotator = try String(contentsOf: root.appendingPathComponent("Sources/MUAnnotate/ScreenAnnotator.swift"), encoding: .utf8)
        let toolbar = try XCTUnwrap(annotator.components(separatedBy: "package struct ShareDrawingToolbar").last)
        XCTAssertFalse(toolbar.contains(".help("))
        let notice = try String(contentsOf: root.appendingPathComponent("Sources/MUScreenShare/ShareStartNotice.swift"), encoding: .utf8)
        XCTAssertFalse(notice.contains(".help("))
    }

    // MARK: Фигуры зрителя — те же числа, что в relay/tests/page-shapes.test.cjs

    private func round(_ points: [CGPoint]) -> [[Double]] { points.map { [($0.x * 1e4).rounded() / 1e4, ($0.y * 1e4).rounded() / 1e4] } }

    func testShapesMatchPage() {
        let size = CGSize(width: 1600, height: 900)
        XCTAssertEqual(round(ShareShape.rectangle(from: CGPoint(x: 0.1, y: 0.2), to: CGPoint(x: 0.5, y: 0.6))),
                       [[0.1, 0.2], [0.5, 0.2], [0.5, 0.6], [0.1, 0.6], [0.1, 0.2]])
        XCTAssertEqual(round(ShareShape.arrow(from: CGPoint(x: 0.2, y: 0.5), to: CGPoint(x: 0.6, y: 0.5), size: size)),
                       [[0.2, 0.5], [0.6, 0.5], [0.5781, 0.4787], [0.6, 0.5], [0.5781, 0.5213]])
        XCTAssertTrue(ShareShape.arrow(from: .zero, to: .zero, size: size).isEmpty)
        XCTAssertTrue(ShareShape.arrow(from: CGPoint(x: 0.5, y: 0.02), to: .zero, size: size).allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
        XCTAssertNotNil(ShareMark.parse(ShareMark.message(stroke: ShareShape.rectangle(from: .zero, to: CGPoint(x: 1, y: 1)), color: "red")))
    }

    // MARK: Ведущий запретил рисовать

    func testForbiddenMarksField() {
        let off = ShareDisplays.message(rev: 1, list: [], current: nil, allowed: false, marksAllowed: false)
        XCTAssertTrue(off.contains(#""marks":"off""#))
        XCTAssertFalse(ShareDisplays.message(rev: 1, list: [], current: nil, allowed: false).contains("marks"), "разрешено — поля нет, как раньше")
        XCTAssertTrue(ShareVideoMode.marksForbidden(from: ["marks": "off"]))
        XCTAssertFalse(ShareVideoMode.marksForbidden(from: ["marks": "video"]))
        XCTAssertFalse(ShareVideoMode.marksForbidden(from: [:]))
    }
}
