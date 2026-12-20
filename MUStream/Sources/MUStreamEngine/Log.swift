import CStreamGlue
import Foundation
import os

/// Журнал: системний і файл останнього сеансу `~/Library/Logs/MU Stream/last.log` (попередній — `previous.log`).
/// Адреса ПК замінюється на `<ПК>`; ключі, коди зв’язування, натиснуті клавіші й адреси запитів сюди не потрапляють.
public final class StreamLog: @unchecked Sendable {
    public static let shared = StreamLog()
    private let logger = Logger(subsystem: "com.mruzhynskyi.mustream", category: "stream")
    private let queue = DispatchQueue(label: "mustream.log")
    private var file: FileHandle?
    private var hidden: [String] = []

    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/MU Stream")
    }

    /// Відкриває файл і під’єднує журнал moonlight-common-c. Без виклику (у тестах) файл не створюється.
    public func start(folder: URL = StreamLog.folder) {
        queue.sync {
            let fm = FileManager.default
            let last = folder.appending(path: "last.log"), previous = folder.appending(path: "previous.log")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: last, to: previous)
            fm.createFile(atPath: last.path, contents: nil, attributes: [.posixPermissions: 0o600])
            file = try? FileHandle(forWritingTo: last)
        }
        mus_install_logger { StreamLog.shared.write("· " + String(cString: $0)) }
    }

    /// Не показувати ці рядки в журналі (адреса ПК).
    public func hide(_ texts: [String]) {
        queue.sync { hidden = Array(Set(hidden + texts.filter { $0.count > 2 })).sorted { $0.count > $1.count } }
    }

    public func write(_ text: String) {
        let now = Date()
        queue.async { [self] in
            let line = hidden.reduce(text) { $0.replacingOccurrences(of: $1, with: "<ПК>") }
            logger.info("\(line, privacy: .public)")
            try? file?.write(contentsOf: Data((now.formatted(.iso8601.time(includingFractionalSeconds: true)) + " " + line + "\n").utf8))
        }
    }

    public func flush() { queue.sync {} }
}
