import Foundation
import Network

/// Порт Moonlight на ПК (HTTP Sunshine). Проверка — только TCP-подключение, без запросов к Sunshine.
package enum PCPorts {
    package static let moonlight: UInt16 = 47989
}

/// Проверка порта: удалось ли открыть TCP-подключение за `timeout`, и за сколько миллисекунд.
package protocol PCPortProbing: Sendable {
    func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int?
}

/// Настоящая проверка — Network.framework: подключились → сразу закрыли. Ничего не отправляется.
package struct TCPPortProbe: PCPortProbing {
    package init() {}

    package func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? {
        guard let nwPort = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "com.mruzhynskyi.macutils.pcstatus.probe")
        let started = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            let once = OnceBox(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(max(0, Int((Date().timeIntervalSince(started) * 1000).rounded())))
                    connection.cancel()
                case .failed, .waiting, .cancelled:
                    // `waiting` — нет маршрута или отказ: ждать смены сети не будем.
                    once.resume(nil)
                    connection.cancel()
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                once.resume(nil)
                connection.cancel()
            }
        }
    }
}

/// Продолжение, которое возобновляется ровно один раз.
private final class OnceBox: @unchecked Sendable {
    private var continuation: CheckedContinuation<Int?, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Int?, Never>) { continuation = c }
    func resume(_ value: Int?) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(returning: value)
    }
}

/// Tailscale только для чтения: `Tailscale status --json`, поле `Online` у пира с адресом ПК.
package enum TailscaleStatus {
    /// CLI внутри приложения Tailscale (так его и советует запускать сам Tailscale на macOS).
    package static let cliPath = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

    /// `Online` пира, у которого `TailscaleIPs` содержит адрес, или `DNSName`/`HostName` совпадает с именем.
    /// nil — JSON не разобран или такого пира нет. Себя (`Self`) не считаем: ПК — это пир.
    package static func peerOnline(json: Data, address: String) -> Bool? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let peers = root["Peer"] as? [String: Any] else { return nil }
        let wanted = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        for case let peer as [String: Any] in peers.values {
            let ips = (peer["TailscaleIPs"] as? [String] ?? []).map { $0.lowercased() }
            let dns = (peer["DNSName"] as? String ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let hostName = (peer["HostName"] as? String ?? "").lowercased()
            let matches = ips.contains(wanted) || (!dns.isEmpty && (dns == wanted || dns.hasPrefix(wanted + "."))) || hostName == wanted
            if matches { return peer["Online"] as? Bool }
        }
        return nil
    }

    /// Всё нужное из одного `status --json`: работает ли Tailscale на Mac, в сети ли сам Mac, в сети ли пир ПК.
    package struct Report: Equatable, Sendable {
        /// `BackendState == "Running"`. Иначе (`Stopped`, `NeedsLogin`, `Starting`…) — Tailscale на Mac выключен.
        package var running: Bool
        /// `Self.Online`: false — Mac не достучался до Tailscale (обычно нет интернета, хоть Wi-Fi и подключён).
        package var selfOnline: Bool?
        /// `Online` пира ПК; nil — пир не найден.
        package var peerOnline: Bool?

        package init(running: Bool, selfOnline: Bool?, peerOnline: Bool?) {
            self.running = running; self.selfOnline = selfOnline; self.peerOnline = peerOnline
        }
    }

    /// nil — не JSON или нет `BackendState`.
    package static func report(json: Data, address: String) -> Report? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let backend = root["BackendState"] as? String else { return nil }
        let me = root["Self"] as? [String: Any]
        return Report(running: backend == "Running", selfOnline: me?["Online"] as? Bool,
                      peerOnline: peerOnline(json: json, address: address))
    }

    /// Адрес домашней сети (не Tailscale): выключенный Tailscale на Mac его не касается.
    package static func isLocalAddress(_ host: String) -> Bool {
        let h = host.lowercased()
        if h.hasSuffix(".local") || h.hasPrefix("fe80:") || h.hasPrefix("fd") && !h.hasPrefix("fd7a:115c:a1e0:") { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254)
    }
}

/// Чтение состояния Tailscale: nil — нет CLI, ошибка или не уложились во время.
package protocol TailscaleReading: Sendable {
    func status(address: String) async -> TailscaleStatus.Report?
}

extension TailscaleReading {
    /// Только `Online` пира ПК.
    package func peerOnline(address: String) async -> Bool? { await status(address: address)?.peerOnline }
}

/// Запуск `Tailscale status --json` (только чтение, ничего не меняет), не дольше `timeout`.
package struct TailscaleCLI: TailscaleReading {
    private let path: String
    private let timeout: TimeInterval

    package init(path: String = TailscaleStatus.cliPath, timeout: TimeInterval = 4) {
        self.path = path
        self.timeout = timeout
    }

    package var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: path) }

    package func status(address: String) async -> TailscaleStatus.Report? {
        guard isInstalled else { return nil }
        let (path, timeout) = (path, timeout)
        let data: Data? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.run(path: path, timeout: timeout))
            }
        }
        return data.flatMap { TailscaleStatus.report(json: $0, address: address) }
    }

    private static func run(path: String, timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}

/// Есть ли у Mac сеть: путь `satisfied` и среди интерфейсов есть Wi-Fi, кабель или сотовая
/// (один туннель Tailscale без настоящей сети не считается).
package final class MacNetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var online = true
    package var onChange: (@Sendable (Bool) -> Void)?

    package init() {}

    package var isOnline: Bool { lock.withLock { online } }

    package func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = Self.hasRealNetwork(status: path.status, interfaces: path.availableInterfaces.map(\.type))
            let changed: Bool = self.lock.withLock { defer { self.online = now }; return self.online != now }
            if changed { self.onChange?(now) }
        }
        monitor.start(queue: DispatchQueue(label: "com.mruzhynskyi.macutils.pcstatus.path"))
    }

    package func stop() { monitor.cancel() }

    package static func hasRealNetwork(status: NWPath.Status, interfaces: [NWInterface.InterfaceType]) -> Bool {
        status == .satisfied && interfaces.contains { $0 == .wifi || $0 == .wiredEthernet || $0 == .cellular }
    }
}
