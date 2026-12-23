import MUDockWidgets
import MUPCStatus
import XCTest
@testable import MacUtils

@MainActor
final class DockWidgetsGlueTests: XCTestCase {
    private final class Probe: PCPortProbing, @unchecked Sendable {
        var hosts: [String] = []
        func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { hosts.append(host); return 12 }
    }

    func testCollectorCountsOnlyWhatIsShown() {
        let model = SystemMonitorModel()
        XCTAssertFalse(model.isSampling)
        model.watch("dock", [.cpu], period: 5)
        XCTAssertEqual(model.metrics, [.cpu])
        XCTAssertEqual(model.period, 5)
        XCTAssertNil(model.memory)
        XCTAssertFalse(model.isReady(.cpu))
        model.start()
        XCTAssertEqual(model.period, 1)
        XCTAssertNotNil(model.memory)
        model.stop()
        XCTAssertEqual(model.metrics, [.cpu])
        XCTAssertEqual(model.period, 5)
        model.watch("dock", [], period: 5)
        XCTAssertFalse(model.isSampling)
    }

    func testInternetIsPingedOnlyWhenChosen() async {
        let probe = Probe(), glue = DockWidgetsGlue(stats: SystemMonitorModel(), tasks: TaskManagerModel(), probe: probe)
        glue.watch([.uptime], period: 2) {}
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(probe.hosts.isEmpty)
        let done = expectation(description: "ping")
        glue.watch([.internetPing], period: 2) { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(probe.hosts, [DockWidgetsGlue.internetHost])
        XCTAssertNotNil(glue.value(.internetPing))
        glue.watch([], period: 2) {}
        XCTAssertNil(glue.value(.internetPing))
    }

    func testTopAppsSkipUnknownAndIdle() {
        func row(_ name: String, _ cpu: Double, known: Bool = true) -> ProcessRow { ProcessRow(pid: pid_t(cpu) + 1, name: name, isApp: true, user: "u", cpu: cpu, memory: 0, statsKnown: known) }
        XCTAssertEqual(DockWidgetsGlue.top([row("A", 5), row("B", 80), row("C", 0), row("D", 90, known: false), row("E", 10), row("F", 1)]).map(\.name), ["B", "E", "A"])
    }

    func testSensors() {
        XCTAssertTrue(ChipTemperature.isChip("PMU tdie1"))
        XCTAssertFalse(ChipTemperature.isChip("gas gauge battery"))
        XCTAssertEqual(ChipTemperature.average([0, 40, 60, 4000]), 50)
        XCTAssertNil(ChipTemperature.average([0]))
        XCTAssertEqual(SystemStats.gpuUsage(["Device Utilization %": 37]), 0.37)
        XCTAssertNil(SystemStats.gpuUsage([:]))
    }
}
