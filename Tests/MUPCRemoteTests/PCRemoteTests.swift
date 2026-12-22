import XCTest
import MUL10n
@testable import MUPCRemote

/// Этап ③: файл .rdp и пресеты, «Подключиться» без запуска Windows App, строки состояния ПК.
final class PCRemoteTests: XCTestCase {
    // MARK: - .rdp

    func testPresetsWriteExpectedSettings() throws {
        let full = try XCTUnwrap(RDPFile.text(host: "mini-pc", preset: .fullRetina))
        XCTAssertTrue(full.hasPrefix("full address:s:mini-pc\r\n"))
        XCTAssertTrue(full.contains("screen mode id:i:2"), "весь экран")
        XCTAssertTrue(full.contains("desktopscalefactor:i:200"), "Retina")
        XCTAssertTrue(full.contains("redirectclipboard:i:1"), "буфер через RDP")

        let window = try XCTUnwrap(RDPFile.text(host: "100.64.0.7", preset: .window1600))
        XCTAssertTrue(window.contains("screen mode id:i:1"))
        XCTAssertTrue(window.contains("desktopwidth:i:1600") && window.contains("desktopheight:i:1000"))

        let eco = try XCTUnwrap(RDPFile.text(host: "[fd7a:115c::1]:3389", preset: .economy))
        XCTAssertTrue(eco.contains("audiomode:i:2"), "без звука")
        XCTAssertTrue(eco.contains("connection type:i:2"), "медленная связь — меньше кадров")
        XCTAssertFalse(eco.contains("rdp://"))
        XCTAssertTrue(eco.hasSuffix("\r\n"))
    }

    func testHostCannotInjectSettings() {
        XCTAssertNil(RDPFile.text(host: "pc\r\nalternate shell:s:cmd", preset: .fullRetina))
        XCTAssertNil(RDPFile.text(host: "pc name", preset: .fullRetina))
        XCTAssertNil(RDPFile.text(host: "", preset: .fullRetina))
        XCTAssertNil(RDPFile.text(host: "пк", preset: .fullRetina))
        XCTAssertTrue(RDPFile.isValidHost("mini-pc.tail1234.ts.net"))
    }

    func testFileNameIsSafe() {
        XCTAssertEqual(RDPFile.fileName(for: "Мини-ПК"), "Мини-ПК.rdp")
        XCTAssertEqual(RDPFile.fileName(for: "../../etc/x"), "PC.rdp", "без «/», и не скрытый файл")
        XCTAssertEqual(RDPFile.fileName(for: "  "), "PC.rdp")
        XCTAssertFalse(RDPFile.fileName(for: "a/b:c").contains("/"))
        XCTAssertEqual(RDPFile.fileName(for: "Мини-ПК", suffix: "pc-2"), "Мини-ПК (pc-2).rdp", "одинаковые имена — разные файлы")
        XCTAssertEqual(RDPFile.fileName(for: "Мини-ПК", suffix: "../x"), "Мини-ПК (..x).rdp")
    }

    // MARK: - Подключиться

    private final class FakeOpener: RDPOpening, @unchecked Sendable {
        var installed = true
        var opened: [URL] = []
        var isInstalled: Bool { installed }
        @MainActor func open(_ file: URL) -> Bool { opened.append(file); return true }
    }

    @MainActor
    func testConnectWritesFileAndOpensOnlyThroughOpener() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mu-rdp-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let opener = FakeOpener()
        let launcher = RDPLauncher(folder: folder, opener: opener)

        let outcome = launcher.connect(name: "Мини-ПК", host: " mini-pc ", preset: .economy)
        let url = folder.appendingPathComponent("Мини-ПК.rdp")
        XCTAssertEqual(outcome, .opened(url))
        XCTAssertEqual(opener.opened, [url])
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("full address:s:mini-pc\r\n"))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertNil(outcome.problem)

        XCTAssertEqual(launcher.connect(name: "x", host: nil, preset: .economy), .noAddress)
        XCTAssertEqual(launcher.connect(name: "x", host: "a b", preset: .economy), .badAddress)
        opener.installed = false
        XCTAssertEqual(launcher.connect(name: "x", host: "pc", preset: .economy), .noWindowsApp)
        XCTAssertEqual(opener.opened.count, 1, "без Windows App ничего не открываем")
        XCTAssertNotNil(RDPLauncher.Outcome.noWindowsApp.problem)
    }

    // MARK: - Строки состояния

    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testOnlineRDPFromThisMac() {
        let pc = PCRemoteInfo(id: "main", name: "Мини-ПК", host: "mini-pc", link: .online, rdpPort: true,
                              session: .init(kind: .rdp, state: .active, fromThisMac: true, clipboardViaRDP: true),
                              cpu: 4, mem: 38, updatePending: "1.5.0", uptime: 12 * 86_400 + 300)
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "в сети · RDP с этого Mac · работает 12 дн")
        XCTAssertEqual(PCRemoteText.detail(pc, now: now), "Процессор 4 % · память 38 % · ждёт обновления")
        XCTAssertTrue(pc.clipboardViaRDP)
        XCTAssertTrue(pc.rdpFromThisMac)
    }

    func testOfflineShowsLastPowerAndClosedRDP() {
        let pc = PCRemoteInfo(id: "pc2", name: "Рабочий ПК", host: "100.64.0.9", link: .offline(since: now.addingTimeInterval(-3 * 3600)),
                              rdpPort: false, session: .init(kind: .rdp, state: .active, fromThisMac: true, clipboardViaRDP: true),
                              cpu: 50, power: .ac, statusAt: now.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "не в сети 3 ч")
        XCTAssertEqual(PCRemoteText.detail(pc, now: now), "ДБЖ:\u{00A0}от сети (последнее, 3 ч назад) · RDP недоступен")
        XCTAssertFalse(pc.clipboardViaRDP, "без связи устаревший сеанс не ставит буфер на паузу")
        XCTAssertFalse(pc.isReachable)
    }

    func testPortOpenButAppSilentMeansNobodySignedIn() {
        let pc = PCRemoteInfo(id: "main", name: "ПК", host: "pc", link: .offline(since: nil), rdpPort: true)
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "в сети · приложение ПК не отвечает")
        XCTAssertTrue(pc.isReachable)
    }

    func testOldPCWithoutServerFieldsHasShortLines() {
        let pc = PCRemoteInfo(id: "main", name: "ПК", host: "pc", appName: "Mac Utils Share", link: .online, uptime: 5 * 3600)
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "в сети · работает 5 ч")
        XCTAssertEqual(PCRemoteText.detail(pc, now: now), "")
    }

    func testSessionTexts() {
        XCTAssertEqual(PCRemoteText.sessionText(.init(kind: .rdp, state: .disconnected)), "сеанс отключён")
        XCTAssertEqual(PCRemoteText.sessionText(.init(kind: .console, state: .locked)), "заблокирован")
        XCTAssertEqual(PCRemoteText.sessionText(.init(kind: .rdp, state: .active, client: "OFFICE-LAPTOP")), "RDP с OFFICE-LAPTOP")
        XCTAssertEqual(PCRemoteText.sessionText(.init(kind: .console, state: .active)), "вход за самим ПК")
        XCTAssertNil(PCRemoteText.sessionText(.init(kind: .unknown, state: .active)))
        XCTAssertEqual(PCRemoteText.duration(30), "1 мин")
        XCTAssertEqual(PCRemoteText.duration(47 * 3600), "47 ч")
        XCTAssertEqual(PCRemoteText.duration(49 * 3600), "2 дн")
    }

    func testTextsInOtherLanguages() {
        let pc = PCRemoteInfo(id: "main", name: "ПК", host: "pc", link: .online,
                              session: .init(kind: .rdp, state: .active, fromThisMac: true), cpu: 4, mem: 38, uptime: 3 * 86_400)
        let before = MUL10n.language
        defer { MUL10n.language = before }
        MUL10n.language = .en
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "online · RDP from this Mac · up 3 d")
        XCTAssertEqual(PCRemoteText.detail(pc, now: now), "CPU 4% · memory 38%")
        MUL10n.language = .uk
        XCTAssertEqual(PCRemoteText.headline(pc, now: now), "у мережі · RDP з цього Mac · працює 3 дн")
    }

    // MARK: - Модель

    @MainActor
    func testPresetPerPCIsRemembered() throws {
        let suite = "mu-pcremote-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = PCRemoteModel(defaults: defaults)
        XCTAssertEqual(model.preset(for: "main"), .fullRetina, "по умолчанию — весь экран")
        model.setPreset(.economy, for: "pc2")
        XCTAssertEqual(PCRemoteModel(defaults: defaults).preset(for: "pc2"), .economy)
        model.forgetPreset(of: "pc2")
        XCTAssertEqual(PCRemoteModel(defaults: defaults).preset(for: "pc2"), .fullRetina)

        model.pcs = [PCRemoteInfo(id: "main", name: "Первый"), PCRemoteInfo(id: "pc2", name: "Второй", host: "pc2")]
        XCTAssertEqual(model.primary?.id, "pc2", "⌃⌥⌘R — первый ПК с адресом")
        XCTAssertEqual(model.selected?.id, "main")
    }
}

// MARK: - «Рабочий стол» главной, когда RDP недоступен (pc-row-desk-1221)

extension PCRemoteTests {
    func testDesktopLeadsOnlyWhenRDPClosed() {
        let closed = PCRemoteInfo(id: "main", name: "PC", host: "100.64.0.9", link: .online, rdpPort: false)
        let open = PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.64.0.7", link: .online, rdpPort: true)
        let unknown = PCRemoteInfo(id: "pc-3", name: "Новый", host: "100.64.0.8", link: .online)
        XCTAssertTrue(PCRemoteMenuSection.desktopLeads(closed, hasDesktop: true), "RDP недоступен — главная «Рабочий стол»")
        XCTAssertFalse(PCRemoteMenuSection.desktopLeads(closed, hasDesktop: false), "кнопки рабочего стола нет — RDP как был")
        XCTAssertFalse(PCRemoteMenuSection.desktopLeads(open, hasDesktop: true), "RDP есть — как сейчас")
        XCTAssertFalse(PCRemoteMenuSection.desktopLeads(unknown, hasDesktop: true), "ещё не проверяли — как сейчас")
    }
}
