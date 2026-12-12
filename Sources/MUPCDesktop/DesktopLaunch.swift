import Foundation
import MUPCStatus
import os

/// Как «Рабочий стол ПК» запускает Moonlight (moonlight-qt 6.2, `app/cli/commandlineparser.cpp`:
/// `stream <host> "<app>" --resolution WxH --fps N --bitrate K --display-mode fullscreen|windowed|borderless`).
///
/// `open -a Moonlight --args …` передаёт аргументы, только если Moonlight запускается: уже запущенный LaunchServices
/// лишь выводит вперёд, и аргументы теряются (так и было в тесте 321925a). Поэтому всегда `open -n` — новый экземпляр,
/// а запущенный Moonlight сначала закрывается (своя очередь у каждого экземпляра, единственного экземпляра у moonlight-qt нет;
/// экземпляр из CLI сам закрывается после конца стрима — `CliStartStreamSegue.qml`, `quitAfter`).
package enum DesktopLaunch {
    /// Аргументы `open`: с `-n`, чтобы `--args` дошли и при запущенном Moonlight.
    package static func arguments(_ openArguments: [String]) -> [String] {
        openArguments.first == "-n" ? openArguments : ["-n"] + openArguments
    }

    /// Строка для общего журнала: адрес ПК заменён на `<ПК>`.
    package static func redacted(_ arguments: [String], host: String?) -> String {
        let host = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MoonlightCommand.shellLine(arguments.map { $0 == host ? "<ПК>" : $0 })  // l10n: data — заглушка адреса в журнале
    }

    /// Что будет по нажатию: для самопроверки и журнала.
    package enum Plan: Equatable {
        /// Moonlight не запущен — сразу `open -n …`.
        case launch
        /// Запущен не с этим пресетом (сам человек, другой пресет, после перезапуска Mac Utils) — закрыть, дождаться, `open -n …`.
        case relaunch
        /// Уже показывает стрим с этим пресетом — вывести вперёд.
        case bringToFront
    }

    package static func plan(running: Bool, active: MoonlightPreset?, wanted: MoonlightPreset) -> Plan {
        guard running else { return .launch }
        return active == wanted ? .bringToFront : .relaunch
    }

    /// Названия приложений ПК в Moonlight (`hosts.N.apps.M.name` — разрешённый ключ). Пусто — Moonlight их ещё не получил.
    package static func appNames(read: MoonlightPrefs.Reader) -> [String] {
        let hosts = min((read("hosts.size") as? NSNumber)?.intValue ?? 0, 16)
        guard hosts > 0 else { return [] }
        return (1...hosts).flatMap { h -> [String] in
            let apps = min((read("hosts.\(h).apps.size") as? NSNumber)?.intValue ?? 0, 64)
            guard apps > 0 else { return [] }
            return (1...apps).compactMap { read("hosts.\(h).apps.\($0).name") as? String }
        }
    }

    /// Есть ли приложение (Moonlight сравнивает без учёта регистра — `startstream.cpp`). nil — список пуст, неизвестно.
    package static func hasApp(_ app: String, in names: [String]) -> Bool? {
        names.isEmpty ? nil : names.contains { $0.lowercased() == app.lowercased() }
    }
}

/// Общий журнал «Рабочего стола ПК» (`category: pc-desktop`, public): без адресов, только пресеты, план и команда с `<ПК>`.
package enum PCDesktopLog {
    private static let logger = Logger(subsystem: "com.mruzhynskyi.macutils", category: "pc-desktop")
    package static let system: (String) -> Void = { logger.info("\($0, privacy: .public)") }
}
