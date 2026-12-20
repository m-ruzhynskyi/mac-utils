import XCTest
@testable import MUMoonlightStream

final class StreamDebugLaunchTests: XCTestCase {
    private let app = "--mu-stream-app=/tmp/MU Stream.app"

    func testNothingHappensWithoutTheFlag() {
        XCTAssertNil(StreamDebugLaunch.parse(["MacUtils", app, "--mu-stream-host=pc"]))
        XCTAssertNil(StreamDebugLaunch.run(arguments: ["MacUtils"], output: { _ in XCTFail() }, open: { _ in XCTFail(); return 0 }))
    }

    func testArguments() throws {
        let window = try XCTUnwrap(StreamDebugLaunch.parse(["MacUtils", "--mu-stream-debug", app])).get()
        XCTAssertEqual(window.openArguments, ["-n", "/tmp/MU Stream.app"])
        let direct = try XCTUnwrap(StreamDebugLaunch.parse(["MacUtils", "--mu-stream-debug", app, "--mu-stream-host=pc.local"])).get()
        XCTAssertEqual(direct.openArguments, ["-n", "/tmp/MU Stream.app", "--args", "--connect", "pc.local"])
        let home = try XCTUnwrap(StreamDebugLaunch.parse(["--mu-stream-debug", "--mu-stream-app=~/MU Stream.app"])).get()
        XCTAssertEqual(home.app, NSHomeDirectory() + "/MU Stream.app")
    }

    func testMissingAppIsReportedAndNothingIsOpened() {
        for arguments in [["--mu-stream-debug"], ["--mu-stream-debug", "--mu-stream-app="], ["--mu-stream-debug", "--mu-stream-app=/nonexistent/MU Stream.app"]] {
            var lines: [String] = []
            XCTAssertEqual(StreamDebugLaunch.run(arguments: arguments, output: { lines.append($0) }, open: { _ in XCTFail(); return 0 }), 1)
            XCTAssertEqual(lines.count, 1)
        }
    }

    func testOtherAppIsRefused() throws {
        let launch = try XCTUnwrap(StreamDebugLaunch.parse(["--mu-stream-debug", app])).get()
        XCTAssertNoThrow(try launch.check(bundleID: { _ in "com.mruzhynskyi.mustream" }))
        XCTAssertThrowsError(try launch.check(bundleID: { _ in "com.example.other" })) {
            XCTAssertEqual($0 as? StreamDebugLaunch.Failure, .notMUStream("/tmp/MU Stream.app"))
        }
    }
}
