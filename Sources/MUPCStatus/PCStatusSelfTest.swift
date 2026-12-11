import Foundation

/// `--pc-status-selftest`: адрес и откуда он, одна TCP-проверка порта Moonlight, пир Tailscale (только чтение),
/// сеть Mac и команда «Подключить» — строкой в журнал, без запуска Moonlight.
/// Строки — журнал и stdout для разработчика, не интерфейс: по-русски, без `L` (файл — в `skip` «храповика» переводов).
package enum PCStatusSelfTest {
    package static let flag = "--pc-status-selftest"

    package struct Report: Equatable, Sendable {
        package var lines: [String]
        package var command: String?
    }

    @MainActor
    package static func run(monitor: PCStatusMonitor, probe: PCPortProbing = TCPPortProbe(),
                            tailscale: TailscaleReading = TailscaleCLI(), macOnline: Bool,
                            log: (String) -> Void) async -> Report {
        var lines: [String] = []
        func say(_ s: String) { lines.append(s); log("самопроверка ПК: \(s)") }
        guard let target = monitor.resolveTarget() else {
            say("адреса ПК нет: ни в Moonlight, ни в MU Link, ни вручную")
            return Report(lines: lines, command: nil)
        }
        say("ПК «\(target.name)», адрес \(target.host) (\(source(target.source)))")
        say("сеть Mac: \(macOnline ? "есть" : "нет")")
        let ms = await probe.probe(host: target.host, port: PCPorts.moonlight, timeout: PCStatusMonitor.probeTimeout)
        say("порт \(PCPorts.moonlight): \(ms.map { "отвечает, \($0) мс" } ?? "молчит")")
        if let t = await tailscale.status(address: target.host) {
            let peer = t.peerOnline.map { $0 ? "пир ПК в сети" : "пир ПК не в сети" } ?? "пир ПК не найден"
            let mac = t.selfOnline.map { $0 ? "Mac в сети" : "Mac не в сети" } ?? "Mac —"
            say("Tailscale: \(t.running ? "работает" : "на Mac выключен"), \(mac), \(peer)")
        } else {
            say("Tailscale: нет CLI или не ответил")
        }
        let preset = monitor.selectedPreset
        let command = monitor.connectArguments(preset).map(MoonlightCommand.shellLine)
        say("«Подключить» (\(preset.name)): \(command ?? "адрес не годится для команды") — не запускаю")
        return Report(lines: lines, command: command)
    }

    /// Откуда адрес — для журнала (`PCTarget.Source.text` — на языке интерфейса).
    static func source(_ source: PCTarget.Source) -> String {
        switch source {
        case .manual: return "задан вручную"
        case .moonlight: return "из настроек Moonlight"
        case .link: return "из связи MU Link"
        }
    }
}
