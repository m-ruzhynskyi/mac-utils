import CoreGraphics
import MUStreamCore

/// Режими екрана: прочитати й перемкнути. Перемикання — `forAppOnly`: macOS сама повертає режим, щойно програма
/// завершилася (і після збою теж); у межах роботи ми повертаємо його самі.
enum DisplayModeSystem {
    private static let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary

    private static func mode(_ m: CGDisplayMode) -> DisplayModes.Mode {
        DisplayModes.Mode(id: m.ioDisplayModeID, width: m.width, height: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight, refresh: m.refreshRate)
    }

    private static func all(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
    }

    static func current(_ display: CGDirectDisplayID) -> DisplayModes.Mode? { CGDisplayCopyDisplayMode(display).map(mode) }

    static func modes(_ display: CGDirectDisplayID) -> [DisplayModes.Mode] { all(display).map(mode) }

    static func isOnline(_ display: CGDirectDisplayID) -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var list = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &list, &count) == .success else { return false }
        return list.prefix(Int(count)).contains(display)
    }

    static func apply(_ display: CGDirectDisplayID, _ id: Int32) -> Bool {
        guard let target = all(display).first(where: { $0.ioDisplayModeID == id }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, display, target, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
    }
}
