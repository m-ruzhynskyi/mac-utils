import Foundation
import MUCore

/// Файлы, брошенные в окно MU Stream (pc-files, контракт в `.audit/pc-files-1221/plan.md` §6): что ответить на
/// перетаскивание (`files-target`) и что сделать с брошенным (`files-dropped`). Чистая логика — время и связь снаружи.
@MainActor
package enum PCStreamDrop {
    /// Курсор ПК должен дойти до точки броска: спросить ПК про папку через столько после события.
    package static let settle: TimeInterval = 0.15

    package enum Decision: Equatable {
        /// Чужой сеанс или пусто — молча мимо.
        case ignore
        /// Сказать человеку и ничего не слать.
        case refuse(String)
        /// Отправить; `drag` — в папку под курсором ПК (точка броска на картинке), nil — в «С Mac».
        case send([URL], drag: String?)
    }

    /// Почему файлы сейчас не уходят; nil — можно.
    package enum Blocker: Equatable {
        case off
        case noLink
        case oldPC
        case busy
        /// В окне — не тот ПК, куда уходят файлы (имя того ПК): брошенное легло бы не туда.
        case otherPC(String)
    }

    /// `files-dropped`: `session` события и текущего сеанса, пути, точка на картинке (false — на чёрной полосе), `drag` —
    /// номер этого перетаскивания для ПК (§7.2: папку под курсором ПК даёт только для свежей пробы с тем же `drag`).
    package static func decide(session: Int?, current: Int?, paths: [String], pointInside: Bool, truncated: Bool,
                               drag: String, blocker: Blocker?) -> Decision {
        guard let session, session == current else { return .ignore }
        if truncated { return .refuse(L("Слишком много файлов за раз — перетащите их папкой")) }
        let urls = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return .ignore }
        if let blocker { return .refuse(text(blocker)) }
        return .send(urls, drag: pointInside ? drag : nil)
    }

    /// Подсказка при перетаскивании: «Отпустите: 3 файла в «Отчёты» на «Рабочий ПК»». `place` nil — ПК ещё не ответил.
    package static func hint(count: Int, pcName: String, place: PCDropPlace?, blocker: Blocker?) -> (on: Bool, text: String) {
        if let blocker { return (false, text(blocker)) }
        let files = PCFileText.files(count)
        guard let place else { return (true, L("Отпустите: %1$@ на «%2$@»", files, pcName)) }
        return (true, L("Отпустите: %1$@ %2$@ на «%3$@»", files, place.phrase, pcName))
    }

    package static func text(_ blocker: Blocker) -> String {
        switch blocker {
        case .off: return L("Файлы на ПК выключены в настройках Mac Utils")
        case .noLink: return L("Файлы сейчас недоступны: нет связи с %@", PCAppName.current)
        case .oldPC: return L("%@ на ПК не принимает файлы — обновите его", PCAppName.current)
        case .busy: return PCFileTransfer.busyText
        case .otherPC(let name): return L("В окно этого ПК файлы не уходят: они идут на «%@» — перетащите на полку", name)
        }
    }
}
