import Foundation
import MUStreamCore
import MUStreamEngine

/// Сполучення macOS із `com.apple.symbolichotkeys`: прочитати й на час фокуса вимкнути. Налаштувань не змінює: вимкнення
/// живе лише у WindowServer до повернення (так само Mac Utils забирає ⌘Tab), дозволів не потребує.
enum SystemHotKeys {
    /// ⌥⌘D — «Сховати Dock»; у сеансі це Win+D (згорнути все на ПК).
    static let dockHiding = 52

    private static var saved: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }

    /// Сполучення перемикання мови, як їх записала macOS (лише читання).
    static func inputSourceKeys() -> InputSourceKeys { InputSourceKeys.parse(saved) }

    /// Що за налаштуваннями має бути ввімкнено: мова і ⌥⌘D (немає запису — типове, увімкнене).
    static func enabledInSettings() -> [Int] {
        let dock = (saved?[String(dockHiding)] as? [String: Any]).map { ($0["enabled"] as? NSNumber)?.boolValue ?? false } ?? true
        return inputSourceKeys().shortcuts.map(\.id) + (dock ? [dockHiding] : [])
    }

    private typealias SetEnabled = @convention(c) (Int32, Bool) -> Int32
    private typealias IsEnabled = @convention(c) (Int32) -> Bool
    private nonisolated(unsafe) static let handle = dlopen(nil, RTLD_NOW)
    private nonisolated(unsafe) static let setter: SetEnabled? = dlsym(handle, "CGSSetSymbolicHotKeyEnabled").map { unsafeBitCast($0, to: SetEnabled.self) }
    private nonisolated(unsafe) static let getter: IsEnabled? = dlsym(handle, "CGSIsSymbolicHotKeyEnabled").map { unsafeBitCast($0, to: IsEnabled.self) }

    /// Вимкнути ті з `ids`, що зараз увімкнені; повертає їх — саме їх і треба потім увімкнути.
    /// Вимкнення живе у WindowServer і з процесом не зникає: поки вони вимкнені, лежить позначка `marker` —
    /// за нею Mac Utils після виходу MU Stream (зокрема збою) запускає `--restore-keys`.
    static func take(_ ids: [Int]) -> [Int] {
        guard let setter, let getter else { return [] }
        let on = ids.filter { getter(Int32($0)) }
        guard !on.isEmpty else { return [] }
        HeldKeysMarker.write(Array(Set(HeldKeysMarker.read(marker) + on)).sorted(), to: marker)
        for id in on { _ = setter(Int32(id), false) }
        return on
    }

    static func give(_ ids: [Int]) {
        for id in ids { _ = setter?(Int32(id), true) }
        guard !ids.isEmpty else { return }
        HeldKeysMarker.write(HeldKeysMarker.read(marker).filter { !ids.contains($0) }, to: marker)
    }

    /// Своя позначка в окремої MU Stream і в тієї, що під Mac Utils (`--control`): одна копія не повертає сполучень,
    /// які тримає інша. `~/Library/Application Support/MU Stream/held-keys(-mac-utils).json`.
    nonisolated(unsafe) static var marker = markerURL(controlled: false)

    static func markerURL(controlled: Bool) -> URL {
        HostStore.defaultFolder.appending(path: controlled ? HeldKeysMarker.macUtilsFileName : HeldKeysMarker.fileName)
    }

    /// Повернути те, що вимкнула минула копія того ж режиму (за її позначкою): запуск і `--restore-keys`.
    /// Лише ці номери — не «все ввімкнене в налаштуваннях»: друга копія могла тримати свої.
    static func restoreAfterExit() {
        let held = HeldKeysMarker.read(marker)
        guard !held.isEmpty else { return }
        give(held)
        HeldKeysMarker.write([], to: marker)
    }
}
