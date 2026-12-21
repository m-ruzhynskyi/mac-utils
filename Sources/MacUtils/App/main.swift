import AppKit
import Darwin
import MUMoonlightKeys
import MUMoonlightStream

MainActor.assumeIsolated {
    // Проверка клавиш Moonlight без Moonlight (`--moonlight-keys-selftest`, `--moonlight-keys-detect=<с>`): печать и выход
    // до запуска приложения — без перехвата, горячих клавиш, меню и диалогов; запущенный Mac Utils не трогается.
    if let code = MoonlightKeysCLI.run(arguments: CommandLine.arguments, reserved: { MoonlightKeysGlue.reservedKeys() },
                                       output: { print($0); fflush(stdout) }) {
        exit(code)
    }
    // Прототип встроенного стрима: `--mu-stream-debug` открывает отдельную программу MU Stream и выходит.
    if let code = StreamDebugLaunch.run(arguments: CommandLine.arguments, output: { print($0); fflush(stdout) }) { exit(code) }
    // ПК в строке меню: `--pc-status-selftest` — печать и выход до запуска приложения.
    PCStatusCenter.runSelfTestAndExitIfRequested()
    // Рабочий стол ПК: `--pc-desktop-selftest` — команды пресетов, монитор, пример vdd_settings.xml; ничего не запускается.
    PCDesktopCenter.runSelfTestAndExitIfRequested()
    let delegate = AppDelegate()
    let app = NSApplication.shared
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
