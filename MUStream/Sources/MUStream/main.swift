import AppKit

// `MUStream` — вікно підключення. `--connect <адреса>` — одразу підключитися з останніми параметрами.
// `--control` — керує інша програма через stdin/stdout (ControlProtocol.swift); вікно підключення не показується.
signal(SIGPIPE, SIG_IGN)
MainActor.assumeIsolated {
    let app = StreamApplication.shared
    let delegate = AppDelegate(arguments: Array(CommandLine.arguments.dropFirst()))
    app.delegate = delegate
    app.setActivationPolicy(.accessory)  // без значка в Dock
    withExtendedLifetime(delegate) { app.run() }
}
