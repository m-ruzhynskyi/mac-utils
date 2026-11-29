import XCTest
@testable import MUPCLinks

/// Ссылки Mac → ПК (MOON-5): что считается ссылкой и что на ПК не уходит; очередь «Открыть, когда вернётся»; сервис.
final class PCLinksTests: XCTestCase {
    private func ok(_ s: String) -> String? { if case .success(let u) = PCLinkRules.parse(s) { return u }; return nil }
    private func problem(_ s: String) -> PCLinkRules.Problem? { if case .failure(let p) = PCLinkRules.parse(s) { return p }; return nil }

    func testAllowedLinks() {
        XCTAssertEqual(ok("https://github.com/m-ruzhynskyi/mac-utils/pull/224"), "https://github.com/m-ruzhynskyi/mac-utils/pull/224")
        XCTAssertEqual(ok("  HTTP://Example.com/a?b=1#c \n"), "HTTP://Example.com/a?b=1#c")
        XCTAssertEqual(ok("github.com/x/y"), "https://github.com/x/y", "голый домен — https")
        XCTAssertEqual(ok("www.example.org"), "https://www.example.org")
        XCTAssertEqual(ok("example.com:8080/x"), "https://example.com:8080/x", "хост с портом — не схема")
        XCTAssertEqual(ok("<https://example.com/a>"), "https://example.com/a")
        XCTAssertEqual(ok("«https://example.com/a»"), "https://example.com/a")
        XCTAssertEqual(ok("http://192.168.1.10:8080/"), "http://192.168.1.10:8080/")
        XCTAssertNotNil(ok("https://пример.рф/путь"), "кириллический домен")
    }

    func testRefusedLinks() {
        XCTAssertEqual(problem("file:///C:/Windows/System32/cmd.exe"), .scheme("file"))
        XCTAssertEqual(problem("javascript:alert(1)"), .scheme("javascript"))
        XCTAssertEqual(problem("data:text/html,<b>x</b>"), .scheme("data"))
        XCTAssertEqual(problem("ms-settings:privacy"), .scheme("ms-settings"))
        XCTAssertEqual(problem("mailto:a@b.c"), .scheme("mailto"))
        XCTAssertEqual(problem("ftp://example.com/a"), .scheme("ftp"))
        XCTAssertEqual(problem("vscode://file/x"), .scheme("vscode"))
        XCTAssertEqual(problem("https://user:pass@example.com/"), .credentials)
        XCTAssertEqual(problem("https://example.com/a b"), .notALink, "пробел внутри")
        XCTAssertEqual(problem("просто текст"), .notALink)
        XCTAssertEqual(problem("localhost:3000"), .scheme("localhost"), "без точки — не домен; схема localhost: не http")
        XCTAssertEqual(problem("192.168.1.1"), .notALink, "IP без схемы — не угадываем")
        XCTAssertEqual(problem("https://"), .notALink, "без хоста")
        XCTAssertEqual(problem("   "), .empty)
        XCTAssertEqual(problem("https://e.com/" + String(repeating: "a", count: 8200)), .tooLong)
        XCTAssertEqual(PCLinkRules.Problem.scheme("file").text, "На ПК открываются только ссылки http и https, а не file:")
    }

    func testQueueKeepsTenFreshUnique() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var q = PCLinkQueue()
        for i in 0..<12 { q.add("https://e.com/\(i)", at: t0) }
        q.add("https://e.com/5", at: t0)
        XCTAssertEqual(q.count, 10)
        XCTAssertEqual(q.drain(now: t0.addingTimeInterval(60)).last, "https://e.com/5", "повтор — в конец, без дубля")
        XCTAssertEqual(q.count, 0)
        q.add("https://old.com", at: t0)
        q.add("https://new.com", at: t0.addingTimeInterval(11 * 3600))
        XCTAssertEqual(q.drain(now: t0.addingTimeInterval(13 * 3600)), ["https://new.com"], "старше 12 ч — не открываем")
    }

    @MainActor
    func testServiceFlow() async {
        let suite = "pc-links-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = PCLinkService(defaults: defaults)
        var sent: [String] = []
        var toasts: [(String, Bool, Bool)] = []
        var lastAction: (@MainActor () -> Void)?
        var answer = PCLinkSendResult.done
        s.send = { url in sent.append(url); return answer }
        s.toast = { text, ok, action in toasts.append((text, ok, action != nil)); lastAction = action?.handler }

        let none = await s.open("https://e.com")
        XCTAssertNil(none, "без связанного ПК — выключено")
        XCTAssertEqual(sent, [])
        XCTAssertEqual(toasts.last?.0, "Сначала свяжите ПК — «Windows-ПК» в настройках")

        s.update(linked: true, online: true)
        let bad = await s.open("javascript:alert(1)")
        XCTAssertNil(bad)
        XCTAssertEqual(sent, [], "не http — не уходит")
        let done = await s.open("github.com/x")
        XCTAssertEqual(done, .done)
        XCTAssertEqual(sent, ["https://github.com/x"])
        XCTAssertEqual(toasts.last?.0, "Открыто на ПК — github.com")

        answer = .notConnected
        s.update(linked: true, online: false)
        _ = await s.open("https://e.com/later")
        XCTAssertEqual(toasts.last?.0, "ПК не на связи")
        XCTAssertEqual(toasts.last?.2, true, "кнопка «Открыть, когда вернётся»")
        lastAction?()
        XCTAssertEqual(s.waiting, 1)
        answer = .done
        sent = []
        s.update(linked: true, online: true)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(sent, ["https://e.com/later"], "ПК вернулся — ждущая ссылка ушла")
        XCTAssertEqual(s.waiting, 0)

        defaults.set(false, forKey: "pcLinks")
        XCTAssertFalse(s.available, "выключено в настройках")
    }

    func testHostOnlyForLog() {
        XCTAssertEqual(PCLinkService.hostOf("https://github.com/a/b?token=secret"), "github.com")
    }
}
