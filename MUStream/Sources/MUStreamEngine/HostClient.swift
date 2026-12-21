import CMoonlight
import CStreamGlue
import Foundation
import MUStreamCore

/// Сертифікат цього Mac для Sunshine (свій, окремий від Moonlight).
public struct ClientIdentity: Codable, Equatable, Sendable {
    public let certificate: String
    public let key: String

    /// RSA-2048 — те саме, що генерує Moonlight.
    public static func generate() -> ClientIdentity? {
        "RSA".withCString { algorithm in
            "2048".withCString { bits in
                var config = CLIENT_KEYPAIR_CONFIG()
                config.algorithm = algorithm
                config.parameter = bits
                guard let pair = LiGenerateClientKeyPair(&config) else { return nil }
                defer { LiFreeClientKeyPair(pair) }
                return ClientIdentity(certificate: String(cString: pair.pointee.clientCertPem), key: String(cString: pair.pointee.clientKeyPem))
            }
        }
    }
}

/// Запити до Sunshine. Кожен — окреме з’єднання у фоновому потоці; скасування Task обриває його.
public struct HostClient: Sendable {
    public let address: HostAddress
    public let identity: ClientIdentity
    /// Програма не показує себе ПК за унікальним номером: Moonlight теж усюди шле цей.
    static let uniqueID = "0123456789ABCDEF"
    private static let queue = DispatchQueue(label: "mustream.http", qos: .userInitiated, attributes: .concurrent)

    public init(address: HostAddress, identity: ClientIdentity) {
        self.address = address
        self.identity = identity
    }

    private final class Cancel: @unchecked Sendable {
        let token = mus_cancel_create()!
        deinit { mus_cancel_free(token) }
    }

    /// `pinned` — HTTPS із цим сертифікатом ПК; nil — HTTP.
    func raw(_ path: String, query: String, port: UInt16, pinned: String?, timeoutMs: UInt32, body: (type: String, data: Data)? = nil) async throws -> Data {
        let cancel = Cancel(), target = query.isEmpty ? path : path + "?" + query
        let host = address.host, identity = identity
        let (status, data): (Int32, Data) = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                Self.queue.async {
                    done.resume(returning: Self.send(host: host, port: port, target: target, pinned: pinned, identity: identity,
                                                     timeoutMs: timeoutMs, body: body, cancel: cancel.token))
                }
            }
        } onCancel: { mus_cancel_fire(cancel.token) }
        switch Int(status) {
        case MUS_HTTP_OK:
            let reply: HTTPReply
            do { reply = try HTTPReply(raw: data) } catch { throw StreamFailure.unreachable("незрозуміла відповідь") }
            // Sunshine передає помилки в XML; без нього — код HTTP.
            if reply.status != 200, reply.body.isEmpty { throw StreamFailure.hostError(reply.status, "") }
            return reply.body
        case MUS_HTTP_CANCELLED: throw CancellationError()
        case MUS_HTTP_RESOLVE: throw StreamFailure.unreachable("адресу не знайдено")
        case MUS_HTTP_CONNECT: throw StreamFailure.unreachable("порт \(port) закритий або Sunshine не запущено")
        case MUS_HTTP_TIMEOUT: throw StreamFailure.unreachable("час вичерпано")
        case MUS_HTTP_WRONG_CERT: throw StreamFailure.certificateChanged
        case MUS_HTTP_TLS: throw StreamFailure.unreachable("захищене з’єднання не встановлено")
        case MUS_HTTP_TOO_LARGE: throw StreamFailure.unreachable("завелика відповідь")
        default: throw StreamFailure.unreachable("обрив під час запиту")
        }
    }

    private static func send(host: String, port: UInt16, target: String, pinned: String?, identity: ClientIdentity, timeoutMs: UInt32,
                             body: (type: String, data: Data)?, cancel: OpaquePointer) -> (Int32, Data) {
        func optional<R>(_ text: String?, _ use: (UnsafePointer<CChar>?) -> R) -> R { text.map { $0.withCString(use) } ?? use(nil) }
        return host.withCString { host in
            target.withCString { target in
                optional(pinned) { pinned in
                    optional(pinned == nil ? nil : identity.certificate) { cert in
                        optional(pinned == nil ? nil : identity.key) { key in
                            optional(body?.type) { type in
                                (body?.data ?? Data()).withUnsafeBytes { bytes in
                                    let payload = body == nil ? nil : bytes.bindMemory(to: UInt8.self).baseAddress
                                    var request = mus_http_request(
                                        host: host, port: port, target: target, pinned_cert_pem: pinned, client_cert_pem: cert,
                                        client_key_pem: key, content_type: type, body: payload, body_length: bytes.count, timeout_ms: timeoutMs)
                                    var out: UnsafeMutablePointer<UInt8>?, length = 0
                                    let status = mus_http_send(&request, cancel, &out, &length)
                                    defer { mus_free(out) }
                                    return (status, out.map { Data(bytes: $0, count: length) } ?? Data())
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func call(_ path: String, _ extra: String = "", port: UInt16, pinned: String?, timeoutMs: UInt32 = 7000) async throws -> HostReply {
        let query = "uniqueid=\(Self.uniqueID)&uuid=\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
            + (extra.isEmpty ? "" : "&" + extra)
        let data = try await raw(path, query: query, port: port, pinned: pinned, timeoutMs: timeoutMs)
        do { return try HostReply(data) } catch let e as HostReply.Failure { throw StreamFailure.hostError(e.code, e.message) }
    }

    // MARK: Запити

    /// Стан ПК. Із закріпленим сертифікатом — через HTTPS: лише там ПК чесно каже, чи зв’язаний із нами.
    public func serverInfo(pinned: String?) async throws -> ServerInfo {
        var info = try parse(await call("/serverinfo", port: address.port, pinned: nil))
        info.paired = false
        guard let pinned else { return info }
        do {
            return try parse(await call("/serverinfo", port: info.httpsPort, pinned: pinned))
        } catch let StreamFailure.hostError(code, _) where code == 401 {
            return info  // ПК нас забув
        }
    }

    private func parse(_ reply: HostReply) throws -> ServerInfo {
        do { return try ServerInfo(reply) } catch let e as HostReply.Failure { throw StreamFailure.hostError(e.code, e.message) }
    }

    public func apps(_ info: ServerInfo, pinned: String) async throws -> [HostApp] {
        try await call("/applist", port: info.httpsPort, pinned: pinned).apps
    }

    /// Запускає програму або під’єднується до вже запущеної; повертає адресу RTSP (якщо ПК її назвав).
    /// `resume` — nil: під’єднатися, якщо програма вже запущена.
    public func launch(_ app: HostApp, info: ServerInfo, settings: StreamSettings, key: Data, iv: Data, pinned: String, resume: Bool? = nil) async throws -> String? {
        let query = LaunchRequest.query(appID: app.id, settings: settings, surroundInfo: StreamConnection.surroundInfo, key: key, iv: iv,
                                        extra: String(cString: LiGetLaunchUrlQueryParameters()))
        let reply = try await call(resume ?? (info.currentGame == app.id) ? "/resume" : "/launch", query, port: info.httpsPort, pinned: pinned, timeoutMs: 120_000)
        do { return try ServerInfo.sessionURL(reply) } catch let e as HostReply.Failure { throw StreamFailure.hostError(e.code, e.message) }
    }

    /// Закрити програму на ПК (як «Завершити» в Moonlight). Sunshine повертає дисплей ПК у звичайний режим.
    /// false — ПК відповів, що не закрив (`<cancel>0</cancel>`).
    public func cancel(_ info: ServerInfo, pinned: String) async throws -> Bool {
        try await call("/cancel", port: info.httpsPort, pinned: pinned, timeoutMs: 20_000).fields["cancel"] != "0"
    }

    // MARK: Зв’язування

    public static func makePIN() -> String {
        guard let pin = LiGeneratePairingPin() else { return String(format: "%04d", Int.random(in: 0...9999)) }
        defer { LiFreePairingPin(pin) }
        return String(cString: pin)
    }

    /// Проходить зв’язування; повертає сертифікат ПК, якому відтепер довіряємо. Перший запит чекає, доки людина введе код.
    public func pair(pin: String, deviceName: String, httpsPort: UInt16) async throws -> String {
        let context: OpaquePointer? = pin.withCString { pin in
            identity.certificate.withCString { cert in
                identity.key.withCString { key in
                    Self.uniqueID.withCString { id in
                        deviceName.withCString { name in
                            var config = PAIRING_CONFIG(pin: pin, clientCertPem: cert, clientKeyPem: key, uniqueId: id, clientDeviceName: name, appVersion: nil)
                            return LiAllocatePairingContext(&config)
                        }
                    }
                }
            }
        }
        guard let context else { throw StreamFailure.pairingRejected("не вдалося підготувати ключі") }
        defer { LiFreePairingContext(context) }

        var body: Data?, candidate: String?, transport: (any Error)?
        while true {
            var next: UnsafeMutablePointer<HTTP_REQUEST_DATA>?
            let status = (body ?? Data()).withUnsafeBytes {
                LiNextPairingStep(context, &next, body == nil ? nil : $0.bindMemory(to: UInt8.self).baseAddress, body == nil ? 0 : $0.count)
            }
            guard status == LI_PS_SEND_REQ, let next else {
                if let next { LiFreeHttpRequestData(next) }
                if status == LI_PS_OK, let candidate { return candidate }
                if let transport { throw transport }
                throw Self.pairingFailure(status)
            }
            let request = next.pointee
            let path = String(cString: request.path), query = request.query.map { String(cString: $0) } ?? ""
            let pinned = request.unverifiedCertPem.map { String(cString: $0) }, https = request.useHttps, timeout = request.timeoutMs
            let post: (String, Data)? = request.postBody.map {
                (request.contentType.map { String(cString: $0) } ?? "application/octet-stream", Data(bytes: $0, count: request.postBodyLength))
            }
            LiFreeHttpRequestData(next)
            if let pinned { candidate = pinned }
            do {
                guard !https || pinned != nil else { throw StreamFailure.pairingRejected("ПК не надіслав сертифікат") }
                let work = { try await raw(path, query: query, port: https ? httpsPort : address.port, pinned: https ? pinned : nil, timeoutMs: timeout, body: post) }
                // Після обриву чи скасування бібліотека просить прибрати за собою (`/unpair`) — цей запит скасування не чіпає.
                body = try await transport == nil ? work() : Task.detached { try await work() }.value
            } catch {
                if transport == nil { transport = error }
                body = nil
            }
        }
    }

    private static func pairingFailure(_ status: Int32) -> StreamFailure {
        switch status {
        case LI_PS_INCORRECT_PIN: .wrongPIN
        case LI_PS_ALREADY_IN_PROGRESS: .pairingRejected("на ПК уже триває інше зв’язування")
        case LI_PS_SERVER_ERROR: .pairingRejected("ПК відхилив запит")
        default: .pairingRejected("незрозуміла відповідь (\(status))")
        }
    }
}
