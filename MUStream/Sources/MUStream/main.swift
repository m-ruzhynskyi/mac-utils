import AppKit
import MUStreamEngine

// `MUStream` — вікно підключення. `--connect <адреса>` — одразу підключитися з останніми параметрами.
// `--control` — керує інша програма через stdin/stdout (ControlProtocol.swift); вікно підключення не показується.
// `--help`, `--self-test` — відповідь у термінал і вихід, без вікон.
signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
    print("""
    MU Stream — робочий стіл ПК із Sunshine у вікні Mac. GPL-3.0, без гарантій.
      (без ключів)          вікно підключення
      --connect <адреса>    одразу підключитися з останніми параметрами
      --control             керування рядками JSON через stdin/stdout
      --self-test           перевірити складники без вікон, мережі та звуку
      --restore-keys        повернути macOS сполучення мови й ⌥⌘D після збою і вийти
                            (з --control — ті, що тримала копія під Mac Utils)
      --help                ця довідка
    """)
    exit(0)
}
if CommandLine.arguments.contains("--restore-keys") {
    // `--restore-keys --control` — позначка копії під Mac Utils.
    SystemHotKeys.marker = SystemHotKeys.markerURL(controlled: CommandLine.arguments.contains("--control"))
    SystemHotKeys.restoreAfterExit()
    exit(0)
}
if CommandLine.arguments.contains("--self-test") {
    let checks = SelfTest.run()
    for check in checks { print(check.ok ? "ok   " : "FAIL ", check.name) }
    exit(checks.allSatisfy(\.ok) ? 0 : 1)
}
MainActor.assumeIsolated {
    let app = StreamApplication.shared
    let delegate = AppDelegate(arguments: Array(CommandLine.arguments.dropFirst()))
    app.delegate = delegate
    app.setActivationPolicy(.regular)  // значок у Dock і в ⌘Tab, поки програма запущена
    withExtendedLifetime(delegate) { app.run() }
}
