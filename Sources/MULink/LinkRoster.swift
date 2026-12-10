import Foundation

/// Список связанных ПК на этом Mac (этап ③ «несколько ПК»): у каждого своя пара и своя связь MU Link.
///
/// Первый ПК — `LinkRoster.mainID`, его пара — прежний `mu-link.json`: ПК, связанный до списка, сразу первый элемент,
/// без повторного сопряжения и без переноса файла (старая версия Mac Utils после отката видит его как раньше).
/// Остальные — `mu-link-<id>.json` рядом. Сам список — `mu-link-pcs.json`: только id и порядок, секретов нет.
package struct LinkRoster: Equatable, Sendable {
    /// id первого ПК — того, что был до списка.
    package static let mainID = "main"
    /// Больше ПК не держим: у каждого своя связь и своя строка в меню.
    package static let maxCount = 8

    package private(set) var ids: [String]

    package init(ids: [String] = [LinkRoster.mainID]) {
        var seen = Set<String>()
        // Первый — всегда main; повторы и мусорные id выбрасываем.
        let rest = ids.filter { $0 != Self.mainID && Self.isValidID($0) && seen.insert($0).inserted }
        self.ids = [Self.mainID] + rest.prefix(Self.maxCount - 1)
    }

    /// id для имени файла: латиница, цифры и дефис, до 40 символов.
    package static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 40 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    package var canAdd: Bool { ids.count < Self.maxCount }

    /// Новый ПК в конец списка; nil — список полон.
    package mutating func add(id: String = UUID().uuidString.lowercased()) -> String? {
        guard canAdd, Self.isValidID(id), !ids.contains(id) else { return nil }
        ids.append(id)
        return id
    }

    /// Убрать ПК из списка. Первый не убирается: его можно только отвязать.
    package mutating func remove(_ id: String) {
        guard id != Self.mainID else { return }
        ids.removeAll { $0 == id }
    }
}

/// Где лежат список и пары. Папка — `~/Library/Application Support/Mac Utils` (как у `FileLinkPairStorage.standard`).
package struct LinkRosterStore: Sendable {
    package let folder: URL

    package init(folder: URL) { self.folder = folder }

    package static var standard: LinkRosterStore {
        LinkRosterStore(folder: FileLinkPairStorage.standard.url.deletingLastPathComponent())
    }

    package var listURL: URL { folder.appendingPathComponent("mu-link-pcs.json") }

    /// Пара ПК: у первого — прежний `mu-link.json`.
    package func pairStorage(for id: String) -> FileLinkPairStorage {
        FileLinkPairStorage(url: folder.appendingPathComponent(id == LinkRoster.mainID ? "mu-link.json" : "mu-link-\(id).json"))
    }

    /// Нет файла списка (Mac Utils до этапа ③) или он битый — только первый ПК.
    package func load() -> LinkRoster {
        guard let data = try? Data(contentsOf: listURL),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return LinkRoster() }
        return LinkRoster(ids: file.pcs.map(\.id))
    }

    package func save(_ roster: LinkRoster) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(File(pcs: roster.ids.map { File.PC(id: $0) })).write(to: listURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: listURL.path)
    }

    /// ПК убран из списка: его пара тоже стирается (первый не убирается — см. `LinkRoster.remove`).
    package func removePair(of id: String) {
        guard id != LinkRoster.mainID else { return }
        try? pairStorage(for: id).clear()
    }

    private struct File: Codable {
        struct PC: Codable { var id: String }
        var pcs: [PC]
    }
}
