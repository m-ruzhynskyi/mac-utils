import Foundation

/// Скрытый отладочный запуск MU Stream — отдельной программы под GPL-3.0 (папка `MUStream/`), прототип встроенного стрима:
///
///   "/Applications/Mac Utils.app/Contents/MacOS/MacUtils" --mu-stream-debug --mu-stream-app="<путь>/MU Stream.app" [--mu-stream-host=<ПК>]
///
/// Без ключа ничего не меняется: рабочий стол ПК открывает Moonlight. Код MU Stream сюда не линкуется, программа
/// запускается через `open` — своим процессом со своими разрешениями macOS, а не с разрешениями Mac Utils.
package struct StreamDebugLaunch: Equatable, Sendable {
    package static let flag = "--mu-stream-debug"
    package static let bundleID = "com.mruzhynskyi.mustream"
    static let appKey = "--mu-stream-app="
    static let hostKey = "--mu-stream-host="

    package enum Failure: Error, Equatable {
        case noApp
        /// По этому пути нет MU Stream (другая программа или пусто).
        case notMUStream(String)
        case openFailed(Int32)
    }

    package let app: String
    package let host: String?

    /// nil — ключа нет, обычный запуск Mac Utils.
    package static func parse(_ arguments: [String]) -> Result<StreamDebugLaunch, Failure>? {
        guard arguments.contains(flag) else { return nil }
        func value(_ key: String) -> String? {
            arguments.last { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let app = value(appKey) else { return .failure(.noApp) }
        return .success(StreamDebugLaunch(app: (app as NSString).expandingTildeInPath, host: value(hostKey)))
    }

    /// Аргументы `/usr/bin/open`. С адресом — сразу подключиться с последними параметрами, без него — окно подключения.
    package var openArguments: [String] {
        ["-n", app] + (host.map { ["--args", "--connect", $0] } ?? [])
    }

    package func check(bundleID: (String) -> String? = { Bundle(path: $0)?.bundleIdentifier }) throws(Failure) {
        guard bundleID(app) == Self.bundleID else { throw .notMUStream(app) }
    }

    /// Выполнить и вернуть код выхода; nil — ключа нет.
    package static func run(arguments: [String], output: (String) -> Void,
                            open: ([String]) -> Int32 = StreamDebugLaunch.open) -> Int32? {
        guard let parsed = parse(arguments) else { return nil }
        do {
            let launch = try parsed.get()
            try launch.check()
            let status = open(launch.openArguments)
            guard status == 0 else { throw Failure.openFailed(status) }
            output("MU Stream: started")
            return 0
        } catch {
            switch error as? Failure {
            case .noApp?: output("MU Stream: add \(appKey)<path to MU Stream.app>")
            case let .notMUStream(path)?: output("MU Stream: not found at \(path)")
            case let .openFailed(status)?: output("MU Stream: open exited with \(status)")
            case nil: output("MU Stream: \(error)")
            }
            return 1
        }
    }

    private static func open(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
