import Foundation

/// Срок работы «Не засыпать».
package enum KeepAwakeDuration: String, CaseIterable, Identifiable {
    case indefinite, hour1, hours3, hours8

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .indefinite: return L("Пока не выключу")
        case .hour1: return L("%lld час", 1)
        case .hours3: return L("%lld час", 3)
        case .hours8: return L("%lld час", 8)
        }
    }

    /// nil — без ограничения.
    package var seconds: TimeInterval? {
        switch self {
        case .indefinite: return nil
        case .hour1: return 3_600
        case .hours3: return 3 * 3_600
        case .hours8: return 8 * 3_600
        }
    }
}
