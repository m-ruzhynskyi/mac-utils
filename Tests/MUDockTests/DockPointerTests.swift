import AppKit
import SwiftUI
import XCTest
@testable import MUDock
import MUCore

@MainActor
final class DockPointerTests: XCTestCase {
    // MARK: Кого показываем

    func testEligible() {
        XCTAssertTrue(DockEligible.isCandidate(.regular, isOwn: false, hasWindow: false))
        XCTAssertTrue(DockEligible.isCandidate(.accessory, isOwn: false, hasWindow: true), "без значка, но с окном")
        XCTAssertFalse(DockEligible.isCandidate(.accessory, isOwn: false, hasWindow: false))
        XCTAssertFalse(DockEligible.isCandidate(.prohibited, isOwn: false, hasWindow: true))
        XCTAssertTrue(DockEligible.isCandidate(.accessory, isOwn: true, hasWindow: true), "просмотр трансляции")
        XCTAssertFalse(DockEligible.isCandidate(.regular, isOwn: true, hasWindow: false))
    }

    private func entry(_ id: UInt32, _ pid: Int32) throws -> CGWindowEntry {
        try XCTUnwrap(CGWindowEntry(info: [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: id,
                                           kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 400, height: 300).dictionaryRepresentation]))
    }

    /// Свои оверлеи нулевого слоя отсеиваются, обычное окно остаётся; чужих это не касается.
    func testOwnServiceWindowsAreDropped() throws {
        let viewer = DockOwnWindow(id: 1, title: "Трансляция · ПК", frame: .zero, isMinimized: false)
        let all = [try entry(1, 7), try entry(2, 7), try entry(3, 8)]
        XCTAssertEqual(DockEligible.entries(all, own: 7, windows: [viewer]).map(\.id), [1, 3])
        XCTAssertEqual(DockEligible.entries(all, own: 7, windows: []).map(\.id), [3])
    }

    /// Программе без значка верим только после ответа Accessibility.
    func testBackgroundWindowNeedsConfirmation() {
        var memory = DockAppMemory()
        XCTAssertFalse(memory.isKnownOrdinary(1))
        memory.update([DockWindowFact(id: 1, title: "", frame: .zero, isMinimized: false, isOrdinary: true),
                       DockWindowFact(id: 2, title: "", frame: .zero, isMinimized: false, isOrdinary: false)], visible: [1, 2], now: 1)
        XCTAssertTrue(memory.isKnownOrdinary(1))
        XCTAssertFalse(memory.isKnownOrdinary(2), "плавающая панель")
        XCTAssertFalse(memory.isKnownOrdinary(3))
    }

    // MARK: Что под курсором

    func testSlots() {
        let items = (1...3).map { DockItem(pid: $0, name: "", windows: [], isActive: false) }
        for placement in [DockPlacement.bottom, .left, .right] {
            let vertical = placement.isVertical
            let full = DockPanelState(displayID: 1, items: items, isCovered: false, placement: placement, trash: .empty)
            for shown in [3, 2] {
                // Настоящий размер панели: место «+N» и корзины берём с неё.
                let size = NSHostingView(rootView: DockPanelView(state: full, fit: (44, shown), actions: DockPanelActions(icon: { _ in NSImage() }))).fittingSize
                let panel = CGRect(origin: CGPoint(x: 100, y: 200), size: size)
                func inside(_ slot: DockSlot) -> CGPoint {
                    let edge = DockMetrics.center(slot, iconSize: 44, state: full, panel: panel)
                    return vertical ? CGPoint(x: panel.midX, y: edge.y) : CGPoint(x: edge.x, y: panel.midY)
                }
                var slots = (0..<shown).map(DockSlot.item) + [.trash]
                if shown < 3 { slots.append(.rest(shown)) }
                for slot in slots {
                    XCTAssertEqual(DockMetrics.slot(at: inside(slot), fit: (44, shown), state: full, panel: panel), slot, "\(placement) \(shown)")
                }
            }
        }
        let bottom = DockPanelState(displayID: 1, items: items, isCovered: false)
        XCTAssertNil(DockMetrics.slot(at: .zero, fit: (44, 3), state: bottom, panel: CGRect(x: 100, y: 200, width: 300, height: 70)))
    }

    // MARK: Подпись

    /// Во время трансляции подпись прозрачна, пока её не уберут из картинки; окно одно, поэтому просим один раз.
    func testLabelIsVeiledWhileLive() {
        let label = DockLabel()
        var done: (@MainActor () -> Void)?, asked = 0
        label.veil = DockVeil(isLive: { true }, hideFromViewers: { done = $0; asked += 1 })
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 700)
        label.show("Safari", anchor: CGPoint(x: 500, y: 70), placement: .bottom, visible: visible)
        XCTAssertEqual(label.alpha, 0)
        done?()
        XCTAssertEqual(label.alpha, 1)
        label.show("Finder", anchor: CGPoint(x: 560, y: 70), placement: .bottom, visible: visible)
        XCTAssertEqual(label.text, "Finder")
        XCTAssertEqual(label.alpha, 1)
        label.hide()
        XCTAssertNil(label.text)
        XCTAssertEqual(asked, 1)
    }
}
