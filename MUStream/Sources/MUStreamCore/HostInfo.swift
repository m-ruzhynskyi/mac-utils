import Foundation

/// Відповідь Sunshine: XML з `<root status_code="200">` і плоскими полями.
public struct HostReply: Equatable, Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let code: Int
        public let message: String
        public init(code: Int, message: String) { self.code = code; self.message = message }
    }

    public private(set) var fields: [String: String] = [:]
    public private(set) var apps: [HostApp] = []

    /// Розбирає відповідь; статус не 200 або зіпсований XML — помилка.
    public init(_ data: Data) throws {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let status = reader.status else { throw Failure(code: -1, message: "незрозуміла відповідь ПК") }
        guard status == 200 else { throw Failure(code: status, message: HostText.clean(reader.message, max: 200)) }
        fields = reader.fields
        apps = reader.apps
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var status: Int?, message = "", fields: [String: String] = [:], apps: [HostApp] = []
        private var text = "", depth = 0, app: [String: String]?

        func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if depth == 0, name == "root" {
                status = attributes["status_code"].flatMap { Int($0) } ?? -1
                message = attributes["status_message"] ?? ""
            }
            if name == "App" { app = [:] }
            depth += 1
            text = ""
        }

        func parser(_: XMLParser, foundCharacters string: String) { text += string }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            if name == "App" {
                // Номер іде назад у запит `/launch`; у Sunshine це додатний Int32.
                if let id = app?["ID"].flatMap({ Int32($0) }), id > 0 { apps.append(HostApp(id: Int(id), title: HostText.clean(app?["AppTitle"] ?? "", max: 200))) }
                app = nil
            } else if app != nil {
                app?[name] = value
            } else if depth == 1, fields[name] == nil {
                fields[name] = value
            }
        }
    }
}

public struct HostApp: Equatable, Sendable {
    public let id: Int
    public let title: String
    public init(id: Int, title: String) { self.id = id; self.title = title }

    /// Робочий стіл, а не гра.
    public static func isDesktop(_ name: String) -> Bool { name.isEmpty || name.caseInsensitiveCompare("Desktop") == .orderedSame }

    /// За назвою без урахування регістру; порожня назва — «Desktop» або перша програма.
    public static func find(_ name: String, in apps: [HostApp]) -> HostApp? {
        if name.isEmpty { return find("Desktop", in: apps) ?? apps.first }
        return apps.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// `/serverinfo`.
public struct ServerInfo: Equatable, Sendable {
    public var name: String
    public var appVersion: String
    public var gfeVersion: String
    public var httpsPort: UInt16
    public var codecModes: Int32
    public var paired: Bool
    /// Програма, яка зараз транслюється; 0 — нічого.
    public var currentGame: Int

    public init(_ reply: HostReply) throws {
        let f = reply.fields
        guard let version = f["appversion"], !version.isEmpty else { throw HostReply.Failure(code: -1, message: "ПК не назвав версію") }
        guard HostText.isVersion(version) else { throw HostReply.Failure(code: -1, message: "ПК назвав незрозумілу версію") }
        appVersion = version
        name = HostText.clean(f["hostname"] ?? "", max: 100)
        gfeVersion = f["GfeVersion"].flatMap { HostText.isVersion($0) ? $0 : nil } ?? ""
        httpsPort = f["HttpsPort"].flatMap { UInt16($0) }.flatMap { $0 == 0 ? nil : $0 } ?? 47984
        codecModes = Int32(truncatingIfNeeded: f["ServerCodecModeSupport"].flatMap { Int64($0) } ?? 0)
        paired = f["PairStatus"] == "1"
        // Як у Moonlight: currentgame має сенс, лише коли ПК справді зайнятий.
        currentGame = (f["state"] ?? "").hasSuffix("_SERVER_BUSY") ? (f["currentgame"].flatMap { Int($0) } ?? 0) : 0
    }

    /// Адреса RTSP із відповіді на `/launch`. nil — ПК її не назвав; незрозуміла — помилка, а не тихий перехід на незашифрований RTSP.
    public static func sessionURL(_ reply: HostReply) throws -> String? {
        guard let url = reply.fields["sessionUrl0"], !url.isEmpty else { return nil }
        guard HostText.isSessionURL(url) else { throw HostReply.Failure(code: -1, message: "ПК назвав незрозумілу адресу сеансу") }
        return url
    }
}
