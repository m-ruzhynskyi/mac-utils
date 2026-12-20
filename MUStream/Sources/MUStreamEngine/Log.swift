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
    private var last = "", repeats = 0, written = 0
    /// Частину рядків спричиняє ПК, тож файл має межу.
    private let limit: Int

    init(limit: Int = 5 << 20) { self.limit = limit }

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
            (self.last, repeats, written) = ("", 0, 0)
        }
        mus_install_logger { StreamLog.shared.write("· " + String(cString: $0)) }
    }

    /// Не показувати ці рядки в журналі (адреса ПК).
    public func hide(_ texts: [String]) {
        queue.sync { hidden = Array(Set(hidden + texts.filter { !$0.isEmpty })).sorted { $0.count > $1.count } }
    }

    public func write(_ text: String) {
        let now = Date()
        queue.async { [self] in
            // Один запис — один рядок: текст від ПК не може підробити сусідні записи.
            let flat = String(String.UnicodeScalarView(text.unicodeScalars.prefix(2000).map { CharacterSet.controlCharacters.union(.newlines).contains($0) ? " " : $0 }))
            let line = hidden.reduce(flat, Self.mask)
            if line == last { repeats += 1; return }
            if repeats > 0 { append("(повторилося ще \(repeats))", now) }
            (last, repeats) = (line, 0)
            append(line, now)
        }
    }

    /// Коротку назву (`pc`) — лише окремим словом, інакше журнал став би нечитним.
    private static func mask(_ line: String, _ secret: String) -> String {
        guard secret.count < 3 else { return line.replacingOccurrences(of: secret, with: "<ПК>") }
        let word = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: secret) + "(?![\\p{L}\\p{N}])"
        return line.replacingOccurrences(of: word, with: "<ПК>", options: .regularExpression)
    }

    private func append(_ line: String, _ time: Date) {
        logger.info("\(line, privacy: .public)")
        guard let file, written < limit else { return }
        var data = Data((time.formatted(.iso8601.time(includingFractionalSeconds: true)) + " " + line + "\n").utf8)
        written += data.count
        if written >= limit { data += Data("журнал заповнено, далі не пишу\n".utf8) }
        try? file.write(contentsOf: data)
    }

    public func flush() { queue.sync {} }
}
