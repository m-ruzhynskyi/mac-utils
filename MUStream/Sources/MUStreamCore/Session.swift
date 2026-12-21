import Foundation

/// Стан сеансу. Змінюється лише через `apply`, тож вікно, рядок меню і Mac Utils бачать одне й те саме.
public enum SessionState: Equatable, Sendable {
    case idle
    /// Питаємо ПК, чи він на місці.
    case checking
    /// Людина вводить цей код у Sunshine.
    case pairing(pin: String)
    /// ПК запускає робочий стіл.
    case launching
    /// З’єднання встановлюється; етап — для журналу.
    case connecting(stage: String)
    /// З’єднано, чекаємо на перший кадр.
    case waitingForVideo
    case streaming
    case ended(EndReason)

    public var isActive: Bool {
        switch self {
        case .idle, .ended: false
        default: true
        }
    }
}

public enum EndReason: Equatable, Sendable {
    /// Людина відключилася.
    case user
    /// ПК завершив сеанс сам.
    case host
    /// Не вдалося або обірвалося.
    case failed(StreamFailure)
}

public enum StreamFailure: Error, Equatable, Sendable {
    case badAddress
    case unreachable(String)
    case pairingRejected(String)
    case wrongPIN
    case certificateChanged
    case appNotFound(String)
    case hostError(Int, String)
    case codecUnsupported
    case noVideo
    case connectionLost(Int)
    case stageFailed(String, Int)
    case slept
    /// Файл зв’язування MU Stream (шлях) не прочитався або його теку не відкрити — без нього до ПК не підключитися.
    case pairingStore(String)

    /// Назва для протоколу керування (стала, не перекладається).
    public var code: String {
        switch self {
        case .badAddress: "bad-address"
        case .unreachable: "unreachable"
        case .pairingRejected: "pairing-rejected"
        case .wrongPIN: "wrong-pin"
        case .certificateChanged: "certificate-changed"
        case .appNotFound: "app-not-found"
        case .hostError: "host-error"
        case .codecUnsupported: "codec-unsupported"
        case .noVideo: "no-video"
        case .connectionLost: "connection-lost"
        case .stageFailed: "stage-failed"
        case .slept: "mac-slept"
        case .pairingStore: "pairing-store"
        }
    }

    /// Код завершення moonlight-common-c. 0 — ПК завершив сеанс сам.
    public static func termination(_ code: Int) -> EndReason {
        switch code {
        case 0: .host
        case -100, -101: .failed(.noVideo)
        default: .failed(.connectionLost(code))
        }
    }

    public var message: String {
        switch self {
        case .badAddress: "Не схоже на адресу ПК."
        case let .unreachable(why): "ПК не відповідає: \(why)."
        case let .pairingRejected(why): "Не вдалося зв’язати: \(why)."
        case .wrongPIN: "Код не збігся. Спробуйте ще раз."
        case .certificateChanged: "ПК відповів з іншим сертифікатом. Якщо Sunshine перевстановлювали, зв’яжіть ПК заново."
        case let .appNotFound(name): "На ПК немає програми «\(name)»."
        case let .hostError(code, text): "ПК відмовив: \(text.isEmpty ? "помилка" : text) (\(code))."
        case .codecUnsupported: "ПК не підтримує вибраний кодек."
        case .noVideo: "ПК у мережі, але відео не дійшло. Найчастіше це закритий порт або зайнятий Sunshine."
        case let .connectionLost(code): "Зв’язок обірвався (\(code))."
        case let .stageFailed(stage, code): "Не вдалося з’єднатися: \(stage) (\(code))."
        case .slept: "Mac засинав, тож сеанс закрито."
        case let .pairingStore(path): "Не вдалося відкрити файл зв’язування MU Stream (\(path)): він пошкоджений або тека недоступна, тож підключитися не можна. Видаліть файл і зв’яжіть ПК заново."
        }
    }
}

public enum SessionEvent: Equatable, Sendable {
    case start
    case needsPairing(pin: String)
    case paired
    case launching
    case stage(String)
    case connected
    case firstFrame
    case finish(EndReason)
}

public struct SessionMachine: Sendable {
    public private(set) var state: SessionState = .idle
    public init() {}

    /// Повертає true, якщо стан змінився. Події, що запізнилися (після завершення), нічого не міняють.
    @discardableResult
    public mutating func apply(_ event: SessionEvent) -> Bool {
        let next: SessionState?
        switch (state, event) {
        case (.idle, .start), (.ended, .start): next = .checking
        case (.checking, let .needsPairing(pin)): next = .pairing(pin: pin)
        case (.pairing, .paired): next = .checking
        case (.checking, .launching): next = .launching
        case (.launching, let .stage(name)), (.connecting, let .stage(name)): next = .connecting(stage: name)
        case (.launching, .connected), (.connecting, .connected): next = .waitingForVideo
        // Перший кадр може випередити «з’єднано».
        case (.connecting, .firstFrame), (.waitingForVideo, .firstFrame): next = .streaming
        // Перша причина завершення — справжня, наступні — її наслідки.
        case (.ended, .finish), (.idle, .finish): next = nil
        case (_, let .finish(reason)): next = .ended(reason)
        default: next = nil
        }
        guard let next, next != state else { return false }
        state = next
        return true
    }
}
