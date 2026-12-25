import AppKit
import SwiftUI
import XCTest
@testable import MUDock

/// Корзина на панели. Настоящую корзину не читаем и не трогаем: только временные папки и подмена.
@MainActor
final class DockTrashTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dock-trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func add(_ name: String) throws { try Data().write(to: folder.appendingPathComponent(name)) }

    func testFullnessWithoutReadingContents() throws {
        XCTAssertEqual(DockTrash.state(of: folder), .empty)
        try add(".DS_Store")
        XCTAssertEqual(DockTrash.state(of: folder), .empty, "служебный файл Finder — не содержимое")
        try add("a.txt")
        XCTAssertEqual(DockTrash.state(of: folder), .full)
        XCTAssertEqual(DockTrash.state(of: folder.appendingPathComponent("нет")), .empty, "не узнали — без признака «полная»")
    }

    func testOnlyFilesOutsideTrashAreMoved() throws {
        try add("a.txt")
        let trash = folder.appendingPathComponent("trash", isDirectory: true)
        let file = folder.appendingPathComponent("a.txt"), twin = folder.appendingPathComponent("trash2/b.txt")
        let urls = [file, twin, trash, trash.appendingPathComponent("old.txt"), URL(fileURLWithPath: "/"), URL(string: "https://example.com/a")!]
        XCTAssertEqual(DockTrash.movable(urls, trash: trash), [file, twin])
    }

    /// Под тестами настоящая реализация ничего не перемещает.
    func testSystemTrashIsInertUnderTests() throws {
        try add("a.txt")
        let file = folder.appendingPathComponent("a.txt")
        DockTrash.system.recycle([file])
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(DockTrash.system.state(), .empty)
    }

    func testTrashTakesRoomOnThePanel() {
        func state(_ count: Int, _ trash: DockTrashState?) -> DockPanelState {
            DockPanelState(displayID: 1, items: (0..<count).map { DockItem(pid: pid_t($0 + 1), name: "", windows: [], isActive: false) },
                           isCovered: false, trash: trash)
        }
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(DockMetrics.fit(state(60, .full), visible: screen).shown, DockMetrics.fit(state(60, nil), visible: screen).shown - 1)
        for count in 1...60 {
            for trash in [nil, .empty] as [DockTrashState?] {
                let current = state(count, trash), fit = DockMetrics.fit(current, visible: screen)
                let view = FirstMouse.size(current, fit)
                XCTAssertLessThanOrEqual(view.width, screen.width - 2 * DockMetrics.gap + 1, "\(count) программ")
            }
        }
    }

    func testTrashFollowsSettings() {
        let display = DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        XCTAssertEqual(DockComposer.panels(windows: [], apps: [], displays: [display], trash: .full)[0].trash, .full)
        XCTAssertNil(DockComposer.panels(windows: [], apps: [], displays: [display])[0].trash)
        XCTAssertTrue(DockSettings().showsTrash)
    }

    /// Снимок панели для проверки глазами: только с `MU_SNAPSHOTS=<папка>`, значки — системные заглушки.
    func testPanelSnapshot() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_SNAPSHOTS"], !path.isEmpty else { throw XCTSkip("нужна MU_SNAPSHOTS") }
        let icon = NSWorkspace.shared.icon(for: .application)
        func save(_ view: NSView, _ name: String, dark: Bool) throws {
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = CGRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
        for dark in [false, true] {
            let pointed = DockPointed()
            pointed.set(.item(2))
            let items = (1...4).map { DockItem(pid: pid_t($0), name: "App \($0)", windows: [CGWindowID($0)], isActive: $0 == 1) }
            try save(NSHostingView(rootView: DockPanelView(state: DockPanelState(displayID: 1, items: items, isCovered: false, trash: .empty), fit: (44, 4),
                                                           actions: DockPanelActions(icon: { _ in icon }), pointed: pointed)), "dock-pointed", dark: dark)
            try save(NSHostingView(rootView: DockLabelView(text: "Mac Utils")), "dock-label", dark: dark)
            try save(NSHostingView(rootView: DockPanelView(state: DockPanelState(displayID: 1, items: items, isCovered: false, placement: .left, trash: .full),
                                                           fit: (44, 3), actions: DockPanelActions(icon: { _ in icon }), pointed: pointed)), "dock-side", dark: dark)
            let drag = DockDragModel()
            drag.set("pid-1", .pin(2))
            try save(NSHostingView(rootView: DockPanelView(state: DockPanelState(displayID: 1, items: items, isCovered: false, trash: .empty), fit: (44, 4),
                                                           actions: DockPanelActions(icon: { _ in icon }), drag: drag)), "dock-drag", dark: dark)
        }
        for trash in [DockTrashState.empty, .full] {
            for dark in [false, true] {
                let items = (1...4).map { DockItem(pid: pid_t($0), name: "App \($0)", windows: Array(0..<CGWindowID($0)), isActive: $0 == 2) }
                let view = NSHostingView(rootView: DockPanelView(state: DockPanelState(displayID: 1, items: items, isCovered: false, trash: trash),
                                                                 fit: (44, 4), actions: DockPanelActions(icon: { _ in icon })))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = CGRect(origin: .zero, size: view.fittingSize)
                view.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                let name = "dock-panel-\(trash)-\(dark ? "dark" : "light").png"
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
            }
        }
    }

    func testControllerIsOffUntilAsked() throws {
        let suite = "dock-tests-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }))
        XCTAssertFalse(controller.isRunning)
        XCTAssertTrue(controller.windowNumbers.isEmpty)
        controller.sync(isOn: false)
        XCTAssertFalse(controller.isRunning)
        controller.sync(isOn: true)
        XCTAssertTrue(controller.isRunning)
        controller.sync(isOn: false)
        XCTAssertFalse(controller.isRunning)
        XCTAssertTrue(controller.windowNumbers.isEmpty, "после выключения окон нет")
    }
}

@MainActor
private enum FirstMouse {
    static func size(_ state: DockPanelState, _ fit: (iconSize: CGFloat, shown: Int)) -> CGSize {
        NSHostingView(rootView: DockPanelView(state: state, fit: fit, actions: DockPanelActions(icon: { _ in NSImage() }))).fittingSize
    }
}
