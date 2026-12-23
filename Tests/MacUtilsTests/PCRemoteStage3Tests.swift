import AppKit
import SwiftUI
import XCTest
@testable import MUDesign
import MULink
import MUPCRemote
@testable import MUL10n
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

    @MainActor
    func testWakeStateFromSavedAddressAndNetwork() throws {
        let suiteName = "mac-utils.stage4-wake-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let (savedDefaults, savedInterfaces) = (PCRemoteCenter.wakeDefaults, PCRemoteCenter.macInterfaces)
        defer {
            PCRemoteCenter.wakeDefaults = savedDefaults; PCRemoteCenter.macInterfaces = savedInterfaces
            suite.removePersistentDomain(forName: suiteName)
        }
        PCRemoteCenter.wakeDefaults = suite
        let pair = LinkPair(host: "100.64.0.9", pcKey: "k", pcName: "ПК", pairedAt: Self.t0)
        let client = LinkClient(signer: FakeSigner(), storage: MemoryLinkPairStorage(pair), appVersion: "1.0.0", macName: "Mac")
        XCTAssertEqual(PCRemoteCenter.wakeState(id: "pc-9", client: client), .noAddress, "ПК не прислал wol")
        let wol = LinkWol(mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24)
        suite.set(try JSONEncoder().encode(wol), forKey: "pcRemote.wol.pc-9")
        XCTAssertEqual(PCRemoteCenter.savedWol("pc-9"), wol)
        PCRemoteCenter.macInterfaces = { [.init(address: "192.168.1.31", prefix: 24)] }
        XCTAssertEqual(PCRemoteCenter.wakeState(id: "pc-9", client: client), .ready)
        PCRemoteCenter.macInterfaces = { [.init(address: "10.0.0.4", prefix: 24)] }
        XCTAssertEqual(PCRemoteCenter.wakeState(id: "pc-9", client: client), .otherNetwork)
        let unpaired = LinkClient(signer: FakeSigner(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Mac")
        XCTAssertNil(PCRemoteCenter.wakeState(id: "pc-9", client: unpaired), "без связи MU Link — нечего будить")
    }

    @MainActor
    func testUpdateNoticedAcrossLaunches() throws {
        let suiteName = "mac-utils.stage4-events-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let savedDefaults = PCRemoteCenter.wakeDefaults
        defer { PCRemoteCenter.wakeDefaults = savedDefaults; suite.removePersistentDomain(forName: suiteName) }
        PCRemoteCenter.wakeDefaults = suite
        suite.set("1.4.98", forKey: "pcRemote.version.pc-8")
        PCRemoteCenter.note(LinkStatus(name: "ПК", os: "Windows", uptime: 1, app: "MU Station", version: "1.5.0"), of: "pc-8", at: Self.t0)
        XCTAssertEqual(suite.string(forKey: "pcRemote.version.pc-8"), "1.5.0")
        let client = LinkClient(signer: FakeSigner(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Mac")
        let events = PCRemoteCenter.info(id: "pc-8", client: client).events
        XCTAssertEqual(events.first?.kind, .updated(app: "MU Station", version: "1.5.0"))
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
        func sign(linkV2 message: Data) -> Data? { nil }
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

    /// Этап ④: события ПК в строке и «Разбудить» — можно, другая сеть, ждём ПК.
    private static func demoC() -> [PCRemoteInfo] {
        var mini = PCRemoteInfo(id: "main", name: "Мини-ПК", host: "mini-pc", appName: "MU Station", link: .online, rdpPort: true,
                                session: .init(kind: .rdp, state: .active, fromThisMac: true), cpu: 4, mem: 38, uptime: 12 * 86_400)
        mini.events = [.init(.updated(app: "MU Station", version: "1.5.0"), at: t0.addingTimeInterval(-6 * 3600)),
                       .init(.rdpDisconnected, at: t0.addingTimeInterval(-30 * 3600))]
        var work = PCRemoteInfo(id: "pc-2", name: "Рабочий ПК", host: "100.64.0.9", appName: "MU Station",
                                link: .offline(since: t0.addingTimeInterval(-3 * 3600)), rdpPort: false, power: .battery(percent: 64),
                                statusAt: t0.addingTimeInterval(-3 * 3600), wake: .ready)
        work.events = [.init(.onBattery(percent: 64), at: t0.addingTimeInterval(-3 * 3600 - 300))]
        let away = PCRemoteInfo(id: "pc-3", name: "Старый ПК", host: "100.64.0.12", appName: "Mac Utils Share",
                                link: .offline(since: nil), rdpPort: false, wake: .otherNetwork)
        let waking = PCRemoteInfo(id: "pc-4", name: "Офисный ПК", host: "100.64.0.15", appName: "MU Station",
                                  link: .connecting, rdpPort: false, wake: .waking(since: t0.addingTimeInterval(-20)))
        return [mini, work, away, waking]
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
        let savedLanguage = MUL10n.language
        defer { MUL10n.language = savedLanguage }
        if let code = ProcessInfo.processInfo.environment["MU_SNAPSHOT_LANG"], let language = AppLanguage(rawValue: code) { MUL10n.language = language }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suiteName = "mac-utils.stage3-snapshots"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        for (name, pcs) in [("pc-menu-a", Self.demoA()), ("pc-menu-b", Self.demoB()), ("pc-menu-c", Self.demoC())] {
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

    /// Снимки этапа ④ (.audit/rdp-server-1210/stage4-impl-png): «Разбудить ПК» и события в меню ПК, тосты, переключатель
    /// «Клавиатура Mac в Windows App». Офскрин; MU_SNAPSHOT_LANG=uk|en — на другом языке.
    func testStage4ImplSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["MU_STAGE4_SNAPSHOTS"] else {
            throw XCTSkip("снимки — с MU_STAGE4_SNAPSHOTS=<папка>")
        }
        let savedLanguage = MUL10n.language
        defer { MUL10n.language = savedLanguage }
        if let code = ProcessInfo.processInfo.environment["MU_SNAPSHOT_LANG"], let language = AppLanguage(rawValue: code) { MUL10n.language = language }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suiteName = "mac-utils.stage4-snapshots"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        let m = model(Self.demoC(), suite: suite)
        let toasts = VStack(alignment: .leading, spacing: DS.Space.m) {
            ToastCard(text: PCRemoteText.updatedToast("Мини-ПК", app: "MU Station", version: "1.5.0"),
                      symbol: "arrow.triangle.2.circlepath", tint: .green)
            ToastCard(text: PCRemoteText.wakeSent("Рабочий ПК"), symbol: "power", tint: .blue)
            ToastCard(text: PCRemoteText.wokeUp("Рабочий ПК"), symbol: "power", tint: .green)
            ToastCard(text: PCRemoteText.wakeNotSent, symbol: "exclamationmark.triangle.fill", tint: .orange, detail: PCRemoteText.wakeNotSentWhere)
            ToastCard(text: PCRemoteText.didNotWake("Рабочий ПК"), symbol: "exclamationmark.triangle.fill", tint: .orange)
        }
        .padding(DS.Space.l)
        .frame(width: 420, alignment: .leading)
        .background(Color.dsBg)
        let keys = VStack(alignment: .leading, spacing: DS.Space.m) {
            WindowsAppKeysRow()
            ListCard {
                ToggleRow(MacUtils.L("Клавиатура Mac в Windows App"), subtitle: WindowsAppKeysRow.subtitle(enabled: true, running: true),
                          systemImage: "keyboard", isOn: .constant(true))
            }
            ListCard {
                ToggleRow(MacUtils.L("Клавиатура Mac в Windows App"), subtitle: WindowsAppKeysRow.subtitle(enabled: true, running: false),
                          systemImage: "keyboard", isOn: .constant(true))
            }
        }
        .padding(DS.Space.l)
        .frame(width: 680, alignment: .leading)
        .background(Color.dsBg)
        for dark in [false, true] {
            let tail = dark ? "dark" : "light"
            try render(menu(m), dark: dark, suite: suite, width: 400, to: folder.appendingPathComponent("pc-menu-wake-events-\(tail).png"))
            try render(toasts, dark: dark, suite: suite, width: 420, to: folder.appendingPathComponent("toasts-\(tail).png"))
            try render(keys, dark: dark, suite: suite, width: 680, to: folder.appendingPathComponent("winapp-keys-\(tail).png"))
        }
    }

    /// Раздел ПК в меню значка ПК — как в `PCPanelView`: поля и ширина поповера.
    private func menu(_ model: PCRemoteModel) -> some View {
        PCRemoteMenuSection(model: model, now: { Self.t0 }, showsWake: true)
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
