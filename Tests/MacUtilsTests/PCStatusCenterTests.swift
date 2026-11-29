import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUDesign
@testable import MULink
@testable import MUPCStatus

/// MOON-3 в приложении: что идёт из MU Link в статус ПК и вкладка «ПК» в поповере. Ничего не запускается.
@MainActor
final class PCStatusCenterTests: XCTestCase {
    func testLinkSnapshotNameOnlyWhenKnownAndDetailsOnlyOnline() {
        let pair = LinkPair(host: "100.101.102.103", pcKey: "k", pcName: "DESKTOP-1", customName: " Офис ")
        let online = PCStatusCenter.snapshot(state: .online(pingMs: 14),
                                             status: LinkStatus(name: "DESKTOP-1", os: "Windows 10.0", uptime: 600, app: "Mac Utils Share",
                                                                version: "1.3.0", power: LinkPower(source: .ac)),
                                             pair: pair)
        XCTAssertEqual(online, PCLinkSnapshot(online: true, pingMs: 14, uptime: 600, power: "от сети", host: "100.101.102.103", name: "Офис"))
        // Не на связи: адрес и имя есть, пинга, аптайма и ДБЖ нет.
        let offline = PCStatusCenter.snapshot(state: .connecting(attempt: 2), status: nil,
                                              pair: LinkPair(host: "100.101.102.103", pcKey: "k", pcName: ""))
        XCTAssertEqual(offline, PCLinkSnapshot(online: false, host: "100.101.102.103", name: nil), "«ПК» по умолчанию — не имя")
        XCTAssertEqual(PCStatusCenter.snapshot(state: .notPaired, status: nil, pair: nil), PCLinkSnapshot())
        XCTAssertEqual(PCStatusCenter.powerText(LinkPower(source: .battery, percent: 80)), "от батареи 80 %")
        XCTAssertNil(PCStatusCenter.powerText(LinkPower(source: .unknown)))
    }

    func testPCTabAddedOnceFirst() throws {
        let name = "pc-status-center-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        d.set("music,textEditor,uninstaller", forKey: Pref.toolsPanelTabs)
        PCStatusCenter.addPanelTabOnce(defaults: d)
        XCTAssertEqual(d.string(forKey: Pref.toolsPanelTabs), "pc,music,textEditor,uninstaller")
        // Пользователь убрал вкладку — второй раз не возвращаем.
        d.set("music,textEditor", forKey: Pref.toolsPanelTabs)
        PCStatusCenter.addPanelTabOnce(defaults: d)
        XCTAssertEqual(d.string(forKey: Pref.toolsPanelTabs), "music,textEditor")
        XCTAssertTrue(PanelSectionView.quickPanels.contains(.pc), "вкладка «ПК» — быстрая панель, не страница настроек")
    }

    func testUnderTestsMoonlightPrefsAreNotRead() {
        XCTAssertNil(PCStatusCenter.monitor.target, "в тестах и снимках — без адреса ПК этого Mac")
    }
}
