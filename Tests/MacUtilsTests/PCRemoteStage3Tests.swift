import AppKit
import SwiftUI
import XCTest
import MUDesign
import MULink
import MUPCRemote
@testable import MacUtils

/// Этап ③ в приложении: сеанс от ПК → строка меню, совпадение имени Mac, и офскрин-снимки меню ПК и страницы «Windows-ПК».
/// Снимки — только с `MU_STAGE3_SNAPSHOTS=<папка>`; данные выдуманные, Windows App не запускается.
@MainActor
final class PCRemoteStage3Tests: XCTestCase {
    func testSameComputerByRDPClientName() {
        XCTAssertTrue(PCRemoteCenter.sameComputer("MACBOOKAIR", "MacBook Air"))
        XCTAssertTrue(PCRemoteCenter.sameComputer("MACBOOK-PRO-STU", "MacBook Pro Studio M4"), "Windows App передаёт до 15 символов")
        XCTAssertFalse(PCRemoteCenter.sameComputer("OFFICE-LAPTOP", "MacBook Air"))
        XCTAssertFalse(PCRemoteCenter.sameComputer("", "MacBook Air"))
        XCTAssertFalse(PCRemoteCenter.sameComputer("MAC", "MacBook Air"), "префикс — только от 6 символов")
        // Имя с апострофом: клиент от LocalHostName, обрезанного до 15, — как решает ПК (префикс ≥ 6).
        XCTAssertTrue(PCRemoteCenter.sameComputer("OWNERS-MACBOOK-", "Owner’s MacBook Air"))
        XCTAssertTrue(PCRemoteCenter.sameComputer("OWNERS-MACBOOK-", "Owners-MacBook-Air"))
        XCTAssertTrue(PCRemoteCenter.sameComputer("OWNERSMACBOOKAI", "Owner’s MacBook Air"))
        XCTAssertFalse(PCRemoteCenter.sameComputer("OWNERS-IMAC", "Owner’s MacBook Air"))
    }

    func testSessionFromThisMac() {
        let viaRDP = LinkSession(kind: .rdp, state: .active, client: "OTHER", fromLinkedMac: true, clipboardViaRdp: true)
        XCTAssertFalse(PCRemoteCenter.session(viaRDP, macNames: ["MacBook Air"]).fromThisMac,
                       "clipboardViaRdp у ПК один на всех Mac — RDP мог открыть другой связанный Mac")
        XCTAssertTrue(PCRemoteCenter.session(viaRDP, macNames: ["MacBook Air"]).clipboardViaRDP, "но буфер ПК всё равно через RDP")
        let byName = LinkSession(kind: .rdp, state: .active, client: "MACBOOKAIR", fromLinkedMac: true)
        XCTAssertTrue(PCRemoteCenter.session(byName, macNames: ["MacBook Air"]).fromThisMac)
        let otherMac = LinkSession(kind: .rdp, state: .active, client: "STUDIO", fromLinkedMac: true)
        XCTAssertFalse(PCRemoteCenter.session(otherMac, macNames: ["MacBook Air"]).fromThisMac, "другой связанный Mac")
        let stranger = LinkSession(kind: .rdp, state: .active, client: "MACBOOKAIR", fromLinkedMac: false)
        XCTAssertFalse(PCRemoteCenter.session(stranger, macNames: ["MacBook Air"]).fromThisMac)
        XCTAssertEqual(PCRemoteCenter.session(LinkSession(kind: .unknown, state: .disconnected), macNames: ["Mac"]).state, .disconnected)
    }

    func testInfoFromClientWithoutPairOrStatus() {
        let client = LinkClient(signer: FakeSigner(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Mac")
        let info = PCRemoteCenter.info(id: "pc-2", client: client)
        XCTAssertEqual(info.link, .notPaired)
        XCTAssertNil(info.host)
        XCTAssertEqual(info.name, PCRemoteText.newPCName)
        XCTAssertNil(info.session, "старый ПК или без связи — без строки сеанса")
    }

    // MARK: - Снимки для .audit/rdp-server-1210/stage3-png

    private struct FakeSigner: LinkSigner {
        var publicKey: String { "demo" }
        func sign(link message: String) -> String { "" }
    }

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Два ПК в разных состояниях: «Мини-ПК» — RDP с этого Mac, буфер через RDP; «Рабочий ПК» — 3 ч без связи.
    private static func demoA() -> [PCRemoteInfo] {
        [PCRemoteInfo(id: "main", name: "Мини-ПК", host: "mini-pc", appName: "MU Station", link: .online, rdpPort: true,
                      session: .init(kind: .rdp, state: .active, fromThisMac: true, clipboardViaRDP: true),
                      cpu: 4, mem: 38, updatePending: "1.5.0", uptime: 12 * 86_400, power: .ac, statusAt: t0),
         PCRemoteInfo(id: "pc-2", name: "Рабочий ПК", host: "100.64.0.9", appName: "Mac Utils Share",
                      link: .offline(since: t0.addingTimeInterval(-3 * 3600)), rdpPort: false,
                      power: .ac, statusAt: t0.addingTimeInterval(-3 * 3600))]
    }

    /// Другие состояния: сеанс RDP отключён; ПК в сети, но никто не вошёл (приложение не запущено).
    private static func demoB() -> [PCRemoteInfo] {
        [PCRemoteInfo(id: "main", name: "Мини-ПК", host: "mini-pc", appName: "MU Station", link: .online, rdpPort: true,
                      session: .init(kind: .rdp, state: .disconnected, fromThisMac: true), cpu: 1, mem: 31, uptime: 3 * 86_400),
         PCRemoteInfo(id: "pc-2", name: "Рабочий ПК", host: "100.64.0.9", appName: "Mac Utils Share",
                      link: .offline(since: nil), rdpPort: true, power: .battery(percent: 64), statusAt: t0.addingTimeInterval(-600))]
    }

    private func model(_ pcs: [PCRemoteInfo], suite: UserDefaults) -> PCRemoteModel {
        let model = PCRemoteModel(defaults: suite)
        model.pcs = pcs
        model.selectedID = "main"
        model.hotKeyKeys = { ["⌃", "⌥", "⌘", "R"] }
        model.setPreset(.economy, for: "pc-2")
        return model
    }

    func testSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_STAGE3_SNAPSHOTS"] else {
            throw XCTSkip("снимки — с MU_STAGE3_SNAPSHOTS=<папка>")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suiteName = "mac-utils.stage3-snapshots"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        for (name, pcs) in [("pc-menu-a", Self.demoA()), ("pc-menu-b", Self.demoB())] {
            let m = model(pcs, suite: suite)
            for dark in [false, true] {
                try render(menu(m), dark: dark, suite: suite, width: 400, to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }

        let m = model(Self.demoA(), suite: suite)
        let pair = LinkPair(host: "mini-pc", pcKey: "demo", pcName: "Мини-ПК", pairedAt: Self.t0)
        let client = LinkClient(signer: FakeSigner(), storage: MemoryLinkPairStorage(pair), appVersion: "1.0.0", macName: "Mac")
        let page = SettingsPage(.pc, subtitle: SettingsSection.pc.subtitle) {
            PCRemoteSettingsView(model: m, fallbackID: LinkRoster.mainID) { _ in LinkSettingsView(client: client, defaultHost: nil) }
        }
        for dark in [false, true] {
            try render(page.frame(width: 760, height: 700), dark: dark, suite: suite, width: 760,
                       to: folder.appendingPathComponent("settings-pc-list-\(dark ? "dark" : "light").png"))
        }
    }

    /// Раздел ПК в меню значка ПК — как в `PCPanelView`: поля и ширина поповера.
    private func menu(_ model: PCRemoteModel) -> some View {
        PCRemoteMenuSection(model: model, now: { Self.t0 })
            .padding(DS.Space.l)
            .frame(width: PCPanelController.width, alignment: .leading)
            .background(Color.dsBg)
    }

    private func render<V: View>(_ view: V, dark: Bool, suite: UserDefaults, width: CGFloat, to url: URL) throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.defaultAppStorage(suite).environment(\.controlActiveState, .key))
        host.appearance = appearance
        let fitting = host.fittingSize
        let size = NSSize(width: max(width, fitting.width), height: max(40, fitting.height))
        host.frame = NSRect(origin: .zero, size: size)
        // Окно за пределами экрана: пользователь его не видит.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = appearance
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2000, url.lastPathComponent)
        try png.write(to: url)
    }
}
