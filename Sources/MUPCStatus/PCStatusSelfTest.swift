import Foundation

/// `--pc-status-selftest`: адрес и откуда он, одна TCP-проверка порта Moonlight, пир Tailscale (только чтение),
/// сеть Mac и команда «Подключить» — строкой в журнал, без запуска Moonlight.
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
        say("ПК «\(target.name)», адрес \(target.host) (\(target.source.text))")
        say("сеть Mac: \(macOnline ? "есть" : "нет")")
        let ms = await probe.probe(host: target.host, port: PCPorts.moonlight, timeout: PCStatusMonitor.probeTimeout)
        say("порт \(PCPorts.moonlight): \(ms.map { "отвечает, \($0) мс" } ?? "молчит")")
        let peer = await tailscale.peerOnline(address: target.host)
        say("Tailscale: \(peer.map { $0 ? "пир в сети" : "пир не в сети" } ?? "нет CLI или пир не найден")")
        let preset = monitor.selectedPreset
        let command = monitor.connectArguments(preset).map(MoonlightCommand.shellLine)
        say("«Подключить» (\(preset.name)): \(command ?? "адрес не годится для команды") — не запускаю")
        return Report(lines: lines, command: command)
    }
}
