import Foundation
@testable import MUStreamCore
@testable import MUStreamEngine
import XCTest

/// Список ПК окремої MU Stream: перехід зі старого pairing.json, параметри для кожного ПК, видалення разом із ключем.
@MainActor
final class HostBookTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "mustream-book-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func settings(fps: Int, width: Int = 2560, height: Int = 1664) -> StreamSettings {
        var s = StreamSettings()
        (s.fps, s.width, s.height) = (fps, width, height)
        return s
    }

    /// Перший запуск нової версії: збережена адреса й уже зв’язані ПК стають списком; остання — вибрана, у всіх — збережені параметри.
    func testMigrationKeepsEverything() throws {
        let store = try HostStore(folder: folder)
        try store.remember(HostAddress("192.0.2.10")!, certificate: "A", name: "WORK-PC")
        try store.remember(HostAddress("gaming-pc.example.ts.net")!, certificate: "B", name: "GAMES")
        try store.remember(HostAddress("[2001:db8::7]:48010")!, certificate: "C", name: "LAPTOP")
        var written: Data?
        let old = settings(fps: 120)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let book = HostBook(store: store, saved: nil, lastHost: "Gaming-PC.example.ts.net", lastSettings: old, now: now) { written = $0 }

        XCTAssertEqual(book.list.hosts.map(\.address), ["Gaming-PC.example.ts.net", "192.0.2.10", "[2001:db8::7]:48010"],
                       "остання адреса — перша й вибрана; та сама адреса в іншому регістрі не дублюється; порт лишається")
        XCTAssertEqual(book.list.last?.lastUsed, now)
        XCTAssertTrue(book.list.hosts.allSatisfy { $0.settings == old }, "параметри — ті самі, що були")
        XCTAssertTrue(book.list.hosts.allSatisfy { book.pairing($0.address) != nil }, "позначка «зв’язано» — з файлу ключів")
        XCTAssertEqual(book.pairing("192.0.2.10")?.name, "WORK-PC")
        XCTAssertEqual(try store.host(HostAddress("192.0.2.10")!)?.certificate, "A", "ключі не чіпаємо")

        // Наступний запуск читає список, а не переходить знову.
        let again = HostBook(store: try HostStore(folder: folder), saved: written, lastHost: "", lastSettings: StreamSettings()) { _ in }
        XCTAssertEqual(again.list, book.list)
    }

    func testMigrationWithoutPairedHosts() throws {
        let store = try HostStore(folder: folder)
        XCTAssertEqual(HostBook(store: store, saved: nil, lastHost: "", lastSettings: StreamSettings()) { _ in }.list.hosts, [], "перший запуск — порожньо")
        let book = HostBook(store: store, saved: nil, lastHost: "198.51.100.7", lastSettings: settings(fps: 30)) { _ in }
        XCTAssertEqual(book.list.hosts.map(\.address), ["198.51.100.7"])
        XCTAssertNil(book.pairing("198.51.100.7"), "ще не зв’язано — першого разу попросить PIN")
    }

    /// Свої параметри для кожного ПК; новий бере параметри останнього.
    func testSettingsPerHost() throws {
        let book = HostBook(store: try HostStore(folder: folder), saved: nil, lastHost: "", lastSettings: StreamSettings()) { _ in }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        book.add("192.0.2.10", name: "Робочий ПК", fallback: settings(fps: 60))
        book.used("192.0.2.10", settings: settings(fps: 60), at: t0)
        let games = book.add("gaming-pc.example.ts.net", name: "", fallback: StreamSettings())
        XCTAssertEqual(games.settings.fps, 60, "новий ПК — з параметрами останнього")
        book.used("gaming-pc.example.ts.net", settings: settings(fps: 120, width: 1920, height: 1080), at: t0 + 60)
        XCTAssertEqual(book.list.host("192.0.2.10")?.settings.fps, 60, "у робочого — 60")
        XCTAssertEqual(book.list.host("gaming-pc.example.ts.net")?.settings.fps, 120, "у ігрового — 120")
        XCTAssertEqual(book.list.last?.address, "gaming-pc.example.ts.net", "вибраний — останній, до якого підключалися")
        XCTAssertEqual(book.add("203.0.113.25", name: "", fallback: StreamSettings()).settings.fps, 120)
        XCTAssertEqual(book.list.hosts.map(\.address), ["gaming-pc.example.ts.net", "192.0.2.10", "203.0.113.25"], "порядок — за останнім підключенням")

        book.add("192.0.2.10", name: "", fallback: StreamSettings())
        XCTAssertEqual(book.list.hosts.count, 3, "той самий ПК вдруге не додається")
        book.rename("192.0.2.10", to: "  Офіс  ")
        XCTAssertEqual(book.list.host("192.0.2.10")?.name, "Офіс")
        XCTAssertEqual(book.list.host("192.0.2.10")?.settings.fps, 60, "перейменування параметрів не чіпає")
    }

    /// «Видалити» — зі списку разом із ключем; інші ПК і їхні ключі лишаються.
    func testDeleteForgetsTheKey() throws {
        let store = try HostStore(folder: folder)
        try store.remember(HostAddress("192.0.2.10")!, certificate: "A", name: "WORK")
        try store.remember(HostAddress("198.51.100.7")!, certificate: "B", name: "LAPTOP")
        var written: Data?
        let book = HostBook(store: store, saved: nil, lastHost: "192.0.2.10", lastSettings: StreamSettings()) { written = $0 }
        try book.remove("198.51.100.7")
        XCTAssertEqual(book.list.hosts.map(\.address), ["192.0.2.10"])
        XCTAssertNil(try HostStore(folder: folder).host(HostAddress("198.51.100.7")!), "ключ видалено з файлу")
        XCTAssertNotNil(try HostStore(folder: folder).host(HostAddress("192.0.2.10")!))
        // Видалений не повертається з файлу ключів при наступному відкритті.
        let again = HostBook(store: try HostStore(folder: folder), saved: written, lastHost: "", lastSettings: StreamSettings()) { _ in }
        XCTAssertEqual(again.list.hosts.map(\.address), ["192.0.2.10"])
    }

    /// Дві копії (окрема й під Mac Utils) пишуть один pairing.json: кожна зміна — від свіжого файла, нічого не губиться.
    func testTwoStoresMergeChanges() throws {
        let standalone = try HostStore(folder: folder), embedded = try HostStore(folder: folder)
        let a = HostAddress("192.0.2.10")!, b = HostAddress("203.0.113.25")!
        try standalone.remember(a, certificate: "A", name: "A")
        try embedded.remember(b, certificate: "B", name: "B")  // знімок embedded — без A
        XCTAssertNotNil(standalone.host(b), "окрема бачить зв’язаний через Mac Utils без перезапуску")
        XCTAssertEqual(Set(standalone.paired().map(\.address)), ["192.0.2.10", "203.0.113.25"])
        try standalone.setLaunched(a, LaunchedMode(appID: 881448767, settings: StreamSettings()))  // знімок окремої — без B
        let fresh = try HostStore(folder: folder)
        XCTAssertEqual(fresh.host(b)?.certificate, "B", "ключ B не стерто записом іншої копії")
        XCTAssertNotNil(fresh.host(a)?.launched)
        try embedded.forget(a)
        XCTAssertNil(try HostStore(folder: folder).host(a))
        XCTAssertNotNil(try HostStore(folder: folder).host(b))
        XCTAssertEqual(try standalone.identity(), try embedded.identity(), "ключ клієнта один")
    }

    /// Адреси, що різняться лише регістром, і не адреси (`--connect "Work PC"`) не ламають список.
    func testCaseOnlyAndInvalidAddresses() throws {
        var list = SavedHosts()
        list.used("Work PC", settings: StreamSettings(), at: Date())
        list.used("work pc", settings: StreamSettings(), at: Date())
        XCTAssertEqual(list.hosts, [], "не адреса — у список не потрапляє")
        list.used("PC.example.ts.net", settings: StreamSettings(), at: Date())
        list.used("pc.example.ts.net", settings: StreamSettings(), at: Date())
        XCTAssertEqual(list.hosts.count, 1)
        // Збережене старою збіркою з повторами: декодування й сортування не падають.
        let saved = SavedHosts(hosts: [SavedHost(address: "a.example", settings: StreamSettings()), SavedHost(address: "A.example", settings: StreamSettings())])
        var copy = try JSONDecoder().decode(SavedHosts.self, from: JSONEncoder().encode(saved))
        copy.add("b.example")
        XCTAssertEqual(copy.hosts.map { $0.address.lowercased() }, ["a.example", "b.example"])
        let raw = #"{"hosts":[{"name":"","address":"x.example","settings":{}},{"name":"","address":"X.example","settings":{}}]}"#
        var dup = try JSONDecoder().decode(SavedHosts.self, from: Data(raw.utf8))
        dup.add("y.example")
        XCTAssertEqual(dup.hosts.count, 3, "повтор зі старого файла лишився, але нічого не впало")
    }

    /// Зв’язаний пізніше через Mac Utils (ключ один на обидва режими) з’являється в списку окремої MU Stream.
    func testPairedLaterAppears() throws {
        let store = try HostStore(folder: folder)
        let book = HostBook(store: store, saved: nil, lastHost: "192.0.2.10", lastSettings: settings(fps: 60)) { _ in }
        try store.remember(HostAddress("203.0.113.25")!, certificate: "C", name: "NEW")
        book.refresh(settings: StreamSettings())
        XCTAssertEqual(book.list.hosts.map(\.address), ["192.0.2.10", "203.0.113.25"])
        XCTAssertEqual(book.list.host("203.0.113.25")?.settings.fps, 60)
    }
}
