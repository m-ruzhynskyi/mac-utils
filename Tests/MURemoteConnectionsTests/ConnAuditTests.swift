import XCTest
@testable import MURemoteConnections

/// Находки проверки модуля «Подключения»: каждая — со своим тестом. Данные выдуманные.
@MainActor
final class ConnAuditTests: XCTestCase {
    private let pid: Int32 = 4242
    private let record = ConnectionRecord(sourceRow: 2, name: "Лаборатория Север", id: "234567890", hasPassword: true)

    // MARK: Окно того самого подключения

    private func names(_ title: String, _ record: ConnectionRecord? = nil) -> Bool {
        RemoteConnector.title(of: FakeNode("AXWindow", label: title), matches: record ?? self.record)
    }

    /// 9 цифр внутри чужого 10-значного ID — другое подключение, а не это.
    func testWindowTitleWithLongerIDIsAnotherConnection() {
        XCTAssertTrue(names("234567890"))
        XCTAssertTrue(names("234 567 890 – AnyDesk"))
        XCTAssertTrue(names("Сеанс 234\u{00A0}567\u{00A0}890"))
        XCTAssertTrue(names("234-567-890"))
        XCTAssertFalse(names("1 234 567 890 – AnyDesk"))
        XCTAssertFalse(names("1234567890"))
        XCTAssertFalse(names("2345678901"))
        XCTAssertFalse(names("AnyDesk"))
        let alias = ConnectionRecord(sourceRow: 3, name: "Склад", id: "sklad@ad")
        XCTAssertTrue(names("sklad@ad – AnyDesk", alias))
        XCTAssertFalse(names("novyi-sklad@ad – AnyDesk", alias))
        XCTAssertFalse(names("sklad@ad2 – AnyDesk", alias))
    }

    // MARK: Окно, оставшееся от прошлой попытки

    /// «Пароль отклонён» от прошлого раза ещё открыто — новое подключение с верным паролем не должно стать ошибкой.
    func testRejectionLeftFromPreviousAttemptIsIgnored() async {
        let texts = ProviderTexts(passwordWindowTitles: ["Авторизация"], rejectionTexts: ["Пароль отклонён"],
                                  closedTexts: ["Сеанс закрыт"])
        for old in ["Пароль отклонён", "Сеанс закрыт"] {
            let ax = FakeAX(), launcher = FakeLauncher(), clock = FakeClock()
            launcher.launch(.anyDesk, pid: pid)
            ax.show(FakeNode("AXWindow", subrole: "AXDialog", label: old), pid: pid)
            let w = FakePasswordWindow()
            launcher.onOpen = { [pid] _ in clock.at(clock.milliseconds + 1000) { ax.show(w.window, pid: pid) } }
            w.ok.onPress = { [pid] in ax.close(w.window, pid: pid) }
            let connector = RemoteConnector(ax: ax, launcher: launcher, keyboard: FakeKeyboard(ax: ax), clock: clock)
            let outcome = await connector.connect(ConnectRequest(record: record, program: .anyDesk),
                                                  provider: AnyDeskAutomator(texts: texts),
                                                  password: { .found(SecretBuffer("Pw-1".utf8)) }, progress: { _ in })
            XCTAssertEqual(outcome, .connected, old)
        }
    }

    /// Старое окно закрыли, а новый отказ пришёл — это уже отказ.
    func testNewRejectionAfterOldOneIsStillReported() async {
        let texts = ProviderTexts(passwordWindowTitles: ["Авторизация"], rejectionTexts: ["Пароль отклонён"])
        let ax = FakeAX(), launcher = FakeLauncher(), clock = FakeClock()
        launcher.launch(.anyDesk, pid: pid)
        let old = FakeNode("AXWindow", subrole: "AXDialog", label: "Пароль отклонён")
        ax.show(old, pid: pid)
        let w = FakePasswordWindow()
        launcher.onOpen = { [pid] _ in clock.at(clock.milliseconds + 1000) { ax.show(w.window, pid: pid) } }
        w.ok.onPress = { [pid] in
            ax.sessionAfterPassword = false
            ax.close(w.window, pid: pid)
            ax.show(FakeNode("AXWindow", subrole: "AXDialog", label: "Пароль отклонён"), pid: pid)
        }
        let connector = RemoteConnector(ax: ax, launcher: launcher, keyboard: FakeKeyboard(ax: ax), clock: clock)
        let outcome = await connector.connect(ConnectRequest(record: record, program: .anyDesk),
                                              provider: AnyDeskAutomator(texts: texts),
                                              password: { .found(SecretBuffer("Pw-1".utf8)) }, progress: { _ in })
        XCTAssertEqual(outcome, .failed(.wrongPassword))
    }

    /// Старый отказ висит в том же окне, где был и новый диалог пароля: понять, старый он или новый, нельзя —
    /// тогда честное «не подтверждён», но никогда не «подключено».
    func testOldRejectionInSameWindowIsNeverSuccess() async {
        let texts = ProviderTexts(passwordWindowTitles: ["Авторизация"], rejectionTexts: ["Пароль отклонён"])
        let ax = FakeAX(), launcher = FakeLauncher(), clock = FakeClock()
        launcher.launch(.anyDesk, pid: pid)
        let main = FakeNode("AXWindow", subrole: "AXStandardWindow", label: "AnyDesk",
                            children: [FakeNode("AXStaticText", label: "Пароль отклонён")])
        ax.show(main, pid: pid)
        let field = FakeNode("AXTextField", subrole: "AXSecureTextField", pid: pid)
        let ok = FakeNode("AXButton", label: "OK", pid: pid)
        field.ax = ax
        let dialog = FakeNode("AXGroup", pid: pid, children: [field, ok])
        launcher.onOpen = { _ in clock.at(clock.milliseconds + 1000) { main.kids.append(dialog) } }
        ok.onPress = { main.kids.removeAll { $0 === dialog } }
        let connector = RemoteConnector(ax: ax, launcher: launcher, keyboard: FakeKeyboard(ax: ax), clock: clock)
        let outcome = await connector.connect(ConnectRequest(record: record, program: .anyDesk),
                                              provider: AnyDeskAutomator(texts: texts),
                                              password: { .found(SecretBuffer("Pw-1".utf8)) }, progress: { _ in })
        XCTAssertEqual(outcome, .submitted)
    }

    // MARK: Правка .xml

    private let xml = Data("""
        <connections>
          <connection><name>Терминал</name><id>10.0.0.5</id><app>RDP</app></connection>
          <connection><name>Только VPN</name><app>VPN</app></connection>
        </connections>

        """.utf8)

    /// Запись RDP/VPN правится, даже если окно правки передало ещё и программу: она к таким записям не относится.
    func testEditingRDPAndVPNRecordsWorks() throws {
        for record in try XMLSource().load(xml).records {
            var draft = ConnectionDraft(record)
            draft.program = .anyDesk
            draft.note = "второй этаж"
            let out = try XMLConnectionsEditor.update(record, with: draft, in: xml)
            let saved = try XMLSource().load(out).records.first { $0.name == record.name }
            XCTAssertEqual(saved?.note, "второй этаж", record.name)
            XCTAssertEqual(saved?.method, record.method, record.name)
        }
    }

    // MARK: Повреждённая таблица

    /// Чепуха в номере ячейки или строки — не падение приложения.
    func testHugeCellReferenceDoesNotCrash() throws {
        XCTAssertGreaterThanOrEqual(SheetReference.column("ZZZZZZZZZZZZZZZZZZZZZZZZ1"), XLSXSource.maxColumns)
        XCTAssertEqual(SheetReference.column("A1"), 0)
        XCTAssertEqual(SheetReference.column("AB12"), 27)
        XCTAssertEqual(SheetReference.row("9223372036854775807", after: 4), 5)
        XCTAssertEqual(SheetReference.row("12", after: 4), 12)
        XCTAssertEqual(SheetReference.row(nil, after: 4), 5)
    }

    // MARK: Избранное после правки ID

    func testFavoriteAndRecentFollowEditedID() {
        let store = InMemoryRemotePreferences(favoriteIDs: ["1", "234567890", "3"], recentIDs: ["234567890"])
        ConnectionLists.rename("234567890", to: "334567890", in: store)
        XCTAssertEqual(store.favoriteIDs, ["1", "334567890", "3"], "место в списке — прежнее")
        XCTAssertEqual(store.recentIDs, ["334567890"])
        ConnectionLists.rename("3", to: "1", in: store)
        XCTAssertEqual(store.favoriteIDs, ["1", "334567890"], "без повторов")
    }
}
