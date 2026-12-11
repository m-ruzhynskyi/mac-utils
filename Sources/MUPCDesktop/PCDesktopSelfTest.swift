import Foundation
import MUPCStatus

/// `--pc-desktop-selftest`: команды (Moonlight запущен / не запущен), выбранный монитор, разбор примера `vdd_settings.xml`. Ничего не запускается.
package enum PCDesktopSelfTest {
    package static let flag = "--pc-desktop-selftest"

    @MainActor
    package static func run(session: DesktopSession, monitor: PCStatusMonitor, screens: [DesktopScreen], log: (String) -> Void) -> [String] {
        var lines: [String] = []
        func say(_ s: String) { lines.append(s); log("самопроверка рабочего стола ПК: \(s)") }
        let parsed = VDDSettings.parse(xml: Data(VDDSettings.sampleXML.utf8))
        say("пример vdd_settings.xml: \(parsed.map(\.title).joined(separator: ", "))")
        say("разрешения ПК в настройках: \(session.vdd.map(\.title).joined(separator: ", "))")
        say("мониторы Mac: " + screens.map { "\($0.name) \(Int($0.pixels.width))×\(Int($0.pixels.height))\($0.isBuiltin ? " (встроенный)" : "")" }.joined(separator: ", "))
        let screen = session.targetScreen
        say("откроется на: \(screen?.name ?? "—") (\(PCDesktopPrefs.screenChoice().title))")
        switch session.desktopAppKnown {
        case true?: say("приложение «\(MoonlightCommand.app)» в Moonlight: есть")
        case false?: say("приложение «\(MoonlightCommand.app)» в Moonlight: нет — Moonlight не найдёт его на ПК")
        case nil: say("приложение «\(MoonlightCommand.app)» в Moonlight: список приложений ПК ещё не получен")
        }
        say("Moonlight сейчас: \(session.moonlightRunning ? "запущен" : "не запущен")")
        for preset in session.resolvedPresets() {
            guard let preview = session.launchPreview(preset) else { say("«\(preset.name)»: нет адреса ПК или пресет вне пределов"); continue }
            say("«\(preset.name)», Moonlight не запущен: \(preview.notRunning) — не запускаю")
            say("«\(preset.name)», Moonlight уже запущен: \(preview.running) — не запускаю")
        }
        if let host = monitor.target?.host, let quit = MoonlightCommand.quitArguments(host: host) {
            say("«Отключиться»: блокировка (MU Link, ack 3 с) → Moonlight \(quit.joined(separator: " ")) — не запускаю")
        }
        return lines
    }
}
