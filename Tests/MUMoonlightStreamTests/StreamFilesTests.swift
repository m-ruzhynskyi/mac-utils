import Foundation
import XCTest
@testable import MUMoonlightStream

/// Файлы в окно MU Stream (контракт pc-files §6): строки `files-*` и их путь через процесс. Вместо MU Stream — подделка
/// на /bin/sh, как в `StreamComponentTests`.
@MainActor
final class StreamFilesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "mu-stream-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Не настоящая позначка: у человека может идти сеанс MU Stream под Mac Utils.
        StreamComponent.defaultHeldKeysMarker = folder.appending(path: "held-keys-mac-utils.json")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testFilesCommandLines() {
        func line(_ c: StreamWire.Command) -> String { String(decoding: c.line, as: UTF8.self) }
        XCTAssertEqual(line(.filesTarget(session: 3, on: true, text: "Відпустіть: 2 файли в «Звіти» на «ПК»")),
                       #"{"cmd":"files-target","on":true,"session":3,"text":"Відпустіть: 2 файли в «Звіти» на «ПК»"}"#)
        XCTAssertEqual(line(.filesProgress(session: 3, text: "Фото.zip → «Звіти» · 2 з 3", fraction: 0.41234, cancel: true)),
                       #"{"cancel":true,"cmd":"files-progress","fraction":0.412,"session":3,"text":"Фото.zip → «Звіти» · 2 з 3"}"#)
        XCTAssertEqual(line(.filesProgress(session: 3, text: "Чекаю на ПК", fraction: nil, cancel: true)),
                       #"{"cancel":true,"cmd":"files-progress","fraction":null,"session":3,"text":"Чекаю на ПК"}"#)
        XCTAssertEqual(line(.filesProgress(session: 3, text: nil, fraction: nil, cancel: false)),
                       #"{"cmd":"files-progress","session":3,"text":null}"#, "спрятать строку")
    }

    func testFilesEvents() {
        func parse(_ text: String) -> (StreamWire.Event, Int?)? {
            StreamWire.Event.parse(Data(text.utf8)).map { ($0.event, $0.session) }
        }
        let drag = parse(#"{"event":"files-drag","session":5,"phase":"move","count":2,"point":{"x":1210,"y":388}}"#)
        XCTAssertEqual(drag?.0, .filesDrag(phase: .move, count: 2, point: StreamWire.Point(x: 1210, y: 388)))
        XCTAssertEqual(drag?.1, 5)
        XCTAssertEqual(parse(#"{"event":"files-drag","session":5,"phase":"exit","count":0,"point":null}"#)?.0,
                       .filesDrag(phase: .exit, count: 0, point: nil))
        XCTAssertEqual(parse(#"{"event":"files-dropped","session":5,"paths":["/Users/u/Desktop/Отчёт.xlsx"],"point":{"x":10,"y":20},"truncated":false}"#)?.0,
                       .filesDropped(paths: ["/Users/u/Desktop/Отчёт.xlsx"], point: StreamWire.Point(x: 10, y: 20), truncated: false))
        XCTAssertEqual(parse(#"{"event":"files-dropped","session":5,"paths":[],"point":null,"truncated":true}"#)?.0,
                       .filesDropped(paths: [], point: nil, truncated: true))
        XCTAssertEqual(parse(#"{"event":"files-cancel","session":5}"#)?.0, .filesCancel)
        for broken in [#"{"event":"files-drag","session":5,"phase":"future","count":1}"#, #"{"event":"files-drag","session":5}"#,
                       #"{"event":"files-dropped","session":5}"#] {
            XCTAssertNil(parse(broken), "битое — пропустить: \(broken)")
        }
    }

    /// Через процесс: события файлов — в `onFiles` с номером сеанса, не в `onEvent`; без номера и чужого сеанса — мимо;
    /// ответы `files-target`/`files-progress` уходят с номером текущего сеанса.
    func testFilesThroughTheProcess() async throws {
        let record = folder.appending(path: "commands.txt")
        let fake = try makeFake("""
        echo '{"event":"hello","version":1}'
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(record.path)'
          case "$line" in
            *'"cmd":"connect"'*)
              echo '{"event":"state","session":1,"state":"streaming"}'
              echo '{"event":"files-drag","phase":"enter","count":1,"point":{"x":5,"y":6}}'
              echo '{"event":"files-drag","session":9,"phase":"enter","count":1,"point":{"x":5,"y":6}}'
              echo '{"event":"files-drag","session":1,"phase":"enter","count":2,"point":{"x":5,"y":6}}' ;;
            *'"cmd":"files-target"'*)
              echo '{"event":"files-dropped","session":1,"paths":["/tmp/a b.txt","/tmp/Фото"],"point":{"x":5,"y":6},"truncated":false}'
              echo '{"event":"files-cancel","session":1}' ;;
            *'"cmd":"quit"'*) exit 0 ;;
          esac
        done
        """)
        let component = StreamComponent(executable: fake)
        var events: [StreamWire.Event] = []
        var files: [(StreamWire.Event, Int)] = []
        component.onEvent = { events.append($0) }
        component.onFiles = { files.append(($0, $1)) }
        XCTAssertFalse(component.sendFilesTarget(on: true, text: "—"), "без сеанса — некому")
        XCTAssertTrue(component.connect(host: "pc.local", settings: StreamWire.Settings(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)))
        try await wait { files.count == 1 }
        XCTAssertEqual(files[0].0, .filesDrag(phase: .enter, count: 2, point: StreamWire.Point(x: 5, y: 6)), "без номера и чужой сеанс — пропущены")
        XCTAssertEqual(files[0].1, 1)
        XCTAssertEqual(component.currentSession, 1)
        XCTAssertTrue(component.sendFilesTarget(on: true, text: "Відпустіть: 2 файли на «ПК»"))
        XCTAssertTrue(component.sendFilesProgress("a b.txt · 1 з 2", fraction: 0.5, cancel: true))
        try await wait { files.count == 3 }
        XCTAssertEqual(files[1].0, .filesDropped(paths: ["/tmp/a b.txt", "/tmp/Фото"], point: StreamWire.Point(x: 5, y: 6), truncated: false))
        XCTAssertEqual(files[2].0, .filesCancel)
        XCTAssertFalse(events.contains { if case .filesDrag = $0 { return true }; if case .filesDropped = $0 { return true }; return false },
                       "файлы — только в onFiles")
        component.quit()
        try await wait { !component.isRunning }
        XCTAssertFalse(component.sendFilesProgress(nil, fraction: nil, cancel: false), "процесс вышел — некому")
        let sent = ((try? String(contentsOf: record, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        XCTAssertTrue(sent.contains(#"{"cmd":"files-target","on":true,"session":1,"text":"Відпустіть: 2 файли на «ПК»"}"#), sent.joined(separator: "\n"))
        XCTAssertTrue(sent.contains(#"{"cancel":true,"cmd":"files-progress","fraction":0.5,"session":1,"text":"a b.txt · 1 з 2"}"#))
    }

    private func makeFake(_ body: String) throws -> URL {
        let url = folder.appending(path: "MUStream")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func wait(seconds: Double = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("не дождались") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
