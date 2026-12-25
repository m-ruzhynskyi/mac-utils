import Foundation

/// Температура процессора с датчиков Apple Silicon. Функции закрытые, только чтение; нет их или датчиков — показания нет (M5).
enum ChipTemperature {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias Match = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias Services = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias Property = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias Event = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias Float = @convention(c) (CFTypeRef, Int32) -> Double

    private struct Sensors: @unchecked Sendable {
        /// Без клиента датчики перестают отвечать.
        let client: CFTypeRef
        let services: [CFTypeRef]
        let event: Event
        let float: Float
    }

    private static let kind: Int64 = 15  // kIOHIDEventTypeTemperature

    private static let sensors: Sensors? = {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func function<T>(_ name: String, _: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: T.self) } }
        guard let create = function("IOHIDEventSystemClientCreate", Create.self), let match = function("IOHIDEventSystemClientSetMatching", Match.self),
              let list = function("IOHIDEventSystemClientCopyServices", Services.self), let property = function("IOHIDServiceClientCopyProperty", Property.self),
              let event = function("IOHIDServiceClientCopyEvent", Event.self), let float = function("IOHIDEventGetFloatValue", Float.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (list(client)?.takeRetainedValue() as? [CFTypeRef] ?? []).filter {
            isChip(property($0, "Product" as CFString)?.takeRetainedValue() as? String ?? "")
        }
        return services.isEmpty ? nil : Sensors(client: client, services: services, event: event, float: float)
    }()

    static let isAvailable = read() != nil

    /// Датчики кристалла и ядер; у батареи и диска — свои имена.
    static func isChip(_ name: String) -> Bool { name.contains("tdie") || name.contains("ACC MTR Temp") }

    static func read() -> Double? {
        guard let sensors else { return nil }
        return average(sensors.services.compactMap { service in
            sensors.event(service, kind, 0, 0).map { sensors.float($0.takeRetainedValue(), Int32(kind << 16)) }
        })
    }

    /// Молчащий датчик отдаёт ноль или чушь.
    static func average(_ values: [Double]) -> Double? {
        let good = values.filter { $0 > 5 && $0 < 130 }
        return good.isEmpty ? nil : good.reduce(0, +) / Double(good.count)
    }
}
