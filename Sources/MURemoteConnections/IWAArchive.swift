import Foundation

/// Объекты документа iWork: `Index/*.iwa` — куски Snappy, внутри сообщения Protobuf с номерами и типами.
/// В памяти держим только запрошенные типы.
struct IWAArchive {
    static let maxUnpacked = 128 << 20

    private var objects: [UInt64: (type: Int, message: ProtoMessage)] = [:]
    /// Номера объектов по порядку в файлах.
    private(set) var order: [UInt64] = []

    /// `types` — номер типа в файле → под каким номером его искать (у части типов номеров два).
    init(_ zip: ZipArchive, types: [Int: Int]) throws {
        let names = zip.entries.keys.filter { $0.hasSuffix(".iwa") }.sorted()
        // Общий размер — до распаковки: много записей могут ссылаться на одни и те же данные архива.
        guard names.reduce(0, { $0 + (zip.entries[$1]?.uncompressedSize ?? 0) }) <= Self.maxUnpacked else { throw ConnectionsError.tooLarge }
        var total = 0
        for name in names {
            // Журнал совместной работы (OperationStorage) сжат иначе и таблиц не содержит. Пропажу нужного объекта
            // заметит тот, кто на него ссылается.
            guard let packed = try zip.contents(of: name), packed.first == 0 else { continue }
            let bytes = try Self.unpack([UInt8](packed), limit: Self.maxUnpacked - total)
            total += bytes.count
            var at = 0
            while at < bytes.count {
                // Длина заголовка, заголовок (номер объекта, типы и длины сообщений), сами сообщения.
                let size = try ProtoMessage.varint(bytes, &at, end: bytes.count)
                let header = try ProtoMessage(bytes, at, size: size)
                at = header.range.upperBound
                let id = try header.int(1) ?? 0
                for (i, info) in try header.messages(2).enumerated() {
                    let message = try ProtoMessage(bytes, at, size: info.int(3) ?? 0)
                    at = message.range.upperBound
                    // Первое сообщение — сам объект, следующие — поправки для старых версий.
                    if i == 0, let type = try info.int(1).flatMap({ types[Int(truncatingIfNeeded: $0)] }) {
                        if objects.updateValue((type, message), forKey: id) == nil { order.append(id) }
                    }
                }
            }
        }
    }

    func type(of id: UInt64) -> Int? { objects[id]?.type }

    func object(_ id: UInt64?, _ type: Int) -> ProtoMessage? {
        guard let id, let o = objects[id], o.type == type else { return nil }
        return o.message
    }

    static var damaged: ConnectionsError { .corrupt(L("Повреждён документ Numbers")) }

    // MARK: Snappy

    /// Куски подряд: байт 0, длина (3 байта), сжатые данные.
    static func unpack(_ data: [UInt8], limit: Int = maxUnpacked) throws -> [UInt8] {
        var out: [UInt8] = []
        var at = 0
        while at < data.count {
            guard at + 4 <= data.count, data[at] == 0 else { throw damaged }
            let size = Int(data[at + 1]) | Int(data[at + 2]) << 8 | Int(data[at + 3]) << 16
            at += 4
            guard size <= data.count - at else { throw damaged }
            try unsnap(data, at..<(at + size), into: &out, limit: limit)
            at += size
        }
        return out
    }

    /// Один кусок Snappy: длина результата, затем литералы и копии из уже распакованного.
    private static func unsnap(_ data: [UInt8], _ range: Range<Int>, into out: inout [UInt8], limit: Int) throws {
        var at = range.lowerBound
        let end = range.upperBound
        let expected = try ProtoMessage.varint(data, &at, end: end)
        guard expected <= UInt64(max(0, limit - out.count)) else { throw ConnectionsError.tooLarge }
        let start = out.count
        let finish = start + Int(expected)

        func little(_ count: Int) throws -> Int {
            guard count <= end - at else { throw damaged }
            var v = 0
            for i in 0..<count { v |= Int(data[at + i]) << (8 * i) }
            at += count
            return v
        }
        while at < end {
            let tag = Int(data[at])
            at += 1
            if tag & 3 == 0 {
                var length = tag >> 2
                if length >= 60 { length = try little(length - 59) }
                length += 1
                guard length <= end - at, length <= finish - out.count else { throw damaged }
                out += data[at..<(at + length)]
                at += length
                continue
            }
            let length: Int, offset: Int
            switch tag & 3 {
            case 1:
                length = (tag >> 2 & 7) + 4
                offset = (tag >> 5) << 8 | (try little(1))
            case 2:
                length = (tag >> 2) + 1
                offset = try little(2)
            default:
                length = (tag >> 2) + 1
                offset = try little(4)
            }
            guard offset > 0, offset <= out.count - start, length <= finish - out.count else { throw damaged }
            // Копия может перекрываться с тем, что пишет сама: по одному байту.
            var from = out.count - offset
            for _ in 0..<length { out.append(out[from]); from += 1 }
        }
        guard out.count == finish else { throw damaged }
    }
}

/// Сообщение Protobuf без схемы: поля достаём по номеру.
struct ProtoMessage {
    private let bytes: [UInt8]
    let range: Range<Int>

    init(_ bytes: [UInt8], _ start: Int, size: UInt64) throws {
        guard size <= UInt64(bytes.count - start) else { throw IWAArchive.damaged }
        self.bytes = bytes
        range = start..<(start + Int(size))
    }

    private init(bytes: [UInt8], range: Range<Int>) {
        self.bytes = bytes
        self.range = range
    }

    static func varint(_ bytes: [UInt8], _ at: inout Int, end: Int) throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while at < end, shift < 64 {
            let b = bytes[at]
            at += 1
            value |= UInt64(b & 0x7F) << shift
            if b < 0x80 { return value }
            shift += 7
        }
        throw IWAArchive.damaged
    }

    private enum Value { case number(UInt64), data(Range<Int>), fixed }

    private func each(_ field: Int, _ body: (Value) -> Void) throws {
        var at = range.lowerBound
        let end = range.upperBound
        while at < end {
            let key = try Self.varint(bytes, &at, end: end)
            let value: Value
            switch key & 7 {
            case 0: value = .number(try Self.varint(bytes, &at, end: end))
            case 1, 5:
                let size = key & 7 == 1 ? 8 : 4
                guard size <= end - at else { throw IWAArchive.damaged }
                at += size
                value = .fixed
            case 2:
                let size = try Self.varint(bytes, &at, end: end)
                guard size <= UInt64(end - at) else { throw IWAArchive.damaged }
                value = .data(at..<(at + Int(size)))
                at += Int(size)
            default: throw IWAArchive.damaged
            }
            if key >> 3 == UInt64(field) { body(value) }
        }
    }

    func int(_ field: Int) throws -> UInt64? {
        var out: UInt64?
        try each(field) { if case .number(let v) = $0 { out = v } }
        return out
    }

    func messages(_ field: Int) throws -> [ProtoMessage] {
        var out: [ProtoMessage] = []
        try each(field) { if case .data(let r) = $0 { out.append(ProtoMessage(bytes: bytes, range: r)) } }
        return out
    }

    func message(_ field: Int) throws -> ProtoMessage? { try messages(field).last }

    func data(_ field: Int) throws -> ArraySlice<UInt8>? { try message(field).map { bytes[$0.range] } }

    func strings(_ field: Int) throws -> [String] {
        try messages(field).map { String(decoding: bytes[$0.range], as: UTF8.self) }
    }

    /// Ссылки на другие объекты (`TSP.Reference`: номер — поле 1).
    func references(_ field: Int) throws -> [UInt64] { try messages(field).compactMap { try $0.int(1) } }
    func reference(_ field: Int) throws -> UInt64? { try references(field).last }
}
