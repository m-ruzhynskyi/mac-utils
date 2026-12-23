import Foundation
import MUL10n

/// Дневной лимит сервера трансляций (Cloudflare Durable Objects, бесплатный тариф): сброс в 00:00 UTC. Пока лимит исчерпан, повторы
/// бесполезны — говорим причину и время. Сервер отвечает 503 с заголовком `x-relay-error: daily-limit` (SHARE-PROTOCOL §6).
package enum ShareQuota {
    /// Условный «код ответа» для этого отказа: дальше по коду ходит одно число статуса.
    package static let status = -503

    /// Код отказа по ответу на запрос или рукопожатие; nil — ответа не было.
    package static func status(of response: URLResponse?) -> Int? {
        guard let http = response as? HTTPURLResponse else { return nil }
        return http.statusCode == 503 && http.value(forHTTPHeaderField: "x-relay-error") == "daily-limit" ? status : http.statusCode
    }

    package static func resetDate(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
    }

    private static func resetTime(_ now: Date) -> String {
        resetDate(after: now).formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(MUL10n.locale))
    }

    package static func message(now: Date = Date()) -> String {
        L("Дневной лимит сервера трансляций исчерпан. Трансляции снова заработают после %@.", resetTime(now))
    }

    /// Сколько не спрашивать «кто в эфире» после отказа сервера: лимит могут поднять раньше сброса, поэтому не до самой полуночи.
    package static func statusPause(status: Int) -> TimeInterval? {
        switch status {
        case Self.status: return 600
        case 429, 500...599: return 60
        default: return nil
        }
    }
}

/// Склейка звука: система отдаёт его кусочками по 10–20 мс, а каждое сообщение считается в дневной лимит сервера. Копим до 40 мс —
/// на слух и по отставанию от картинки незаметно. Остаток после перерыва в звуке отбрасывается: он попал бы в начало новой фразы.
package final class ShareAudioJoiner: @unchecked Sendable {
    /// 40 мс звука трансляции, байт.
    package static let target = Int(ShareProtocol.sampleRate * 0.04) * 2
    package static let maxGap: TimeInterval = 0.2

    private let lock = NSLock()
    private var payload = Data()
    private var last = -TimeInterval.infinity

    package init() {}

    /// `packet` — готовый пакет звука (тип и сэмплы); возвращает склеенный, когда набралось.
    package func add(_ packet: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if now - last > Self.maxGap { payload.removeAll(keepingCapacity: true) }
        last = now
        payload.append(packet.dropFirst())
        guard payload.count >= Self.target else { return nil }
        let joined = Data([ShareProtocol.audio]) + payload
        payload.removeAll(keepingCapacity: true)
        return joined
    }
}
