import Foundation
import AppKit
import Combine

/// Общий список программ, в которых функции с перехватом клавиш и мыши (переключатель окон, подсказки по ⌘,
/// плавная прокрутка, исправление раскладки) не работают: виртуальные машины и удалённые рабочие столы сами забирают
/// клавиатуру, и наш перехват только мешает (⌥Tab, ⌘-сочетания, колесо мыши должны дойти до гостевой системы).
@MainActor
package final class AppExclusions: AppListStore {
    package static let shared = AppExclusions()

    package static let defaultsKey = "excludedApps"

    /// Передний план стал исключённым или перестал им быть (после обновления списка тоже): подписчики включают и выключают
    /// свои перехваты (системный ⌘Tab у переключателя, горячая клавиша раскладки).
    package static let didChangeNotification = Notification.Name("MacUtilsAppExclusionsDidChange")

    /// Значения по умолчанию: виртуальные машины и удалённые рабочие столы. Запись с точкой на конце — префикс
    /// (`com.parallels.` — вся семья Parallels, включая Windows-приложения), иначе точное совпадение bundle id.
    package static let defaultList: [String] = [
        // Parallels: сама программа, окна Windows-программ (Coherence) и виртуальные машины; Parallels Toolbox (обычные
        // утилиты Mac, `com.parallels.toolbox`) сюда не входит.
        "com.parallels.desktop.console", "com.parallels.winapp.", "com.parallels.vm.",
        "com.vmware.", "org.virtualbox.app.VirtualBoxVM", "com.utmapp.UTM",
        "com.apple.ScreenSharing", "com.apple.RemoteDesktop", "com.microsoft.rdc.macos", "com.microsoft.rdc.mac",
        "com.teamviewer.TeamViewer", "com.anydesk.anydesk", "com.philandro.anydesk", "tv.parsec.www",
        // Moonlight (стрим ПК через Sunshine): иначе «Клавиши Windows» превращали Ctrl+C в ⌘C, и на ПК уходило Win+C (MOON-1).
        "com.moonlight-stream.Moonlight",
        // MU Stream — отдельная программа стрима: клавиши ей нужны все, как Moonlight.
        "com.mruzhynskyi.mustream",
        "com.p5sys.jump.", "com.citrix.", "com.realvnc.", "com.nomachine.",
    ]

    /// Записи, добавленные в умолчания после выпуска. У кого список уже сохранён (ключ `excludedApps` есть), они
    /// добавляются один раз; удалил запись потом — второй раз она не возвращается (`addedLaterKey` помнит добавленные).
    package static let addedLater: [String] = ["com.moonlight-stream.Moonlight", "com.mruzhynskyi.mustream"]
    package static let addedLaterKey = "excludedAppsAddedLater"

    /// Сохранённый список; ключа нет — значения по умолчанию.
    @Published package private(set) var list: [String]
    /// На переднем плане программа из списка (обновляется при активации программ и при смене списка: в обработчиках tap
    /// запрашивать `frontmostApplication` на каждое событие незачем).
    package private(set) var isFrontExcluded = false
    private var frontBundleID: String?
    private var observer: Any?

    private convenience init() {
        self.init(list: Self.load(), frontBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, observeActivation: true)
    }

    /// Начальное состояние — без уведомления. Иначе (1.11.0, CRASH-EXCL) при запуске с AnyDesk или Parallels на переднем
    /// плане уведомление уходило синхронно, пока `shared` ещё создаётся; подписчик (`AppSwitcher.exclusionChanged`)
    /// обращался к `shared` — повторный вход в `dispatch_once`, падение. Подписчики читают `isFrontExcluded` сами,
    /// когда включаются (`sync`).
    package init(list: [String], frontBundleID: String?, observeActivation: Bool) {
        self.list = list
        self.frontBundleID = frontBundleID
        isFrontExcluded = Self.matches(frontBundleID, in: list)
        guard observeActivation else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.frontChanged(to: app?.bundleIdentifier) }
        }
    }

    // MARK: - Чистая логика

    /// bundle id попадает в список: точное совпадение или префикс (запись, оканчивающаяся на «.»). Регистр не важен.
    nonisolated package static func matches(_ bundleID: String?, in list: [String]) -> Bool {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
        return list.contains { entry in
            let item = entry.lowercased()
            guard !item.isEmpty else { return false }
            return item.hasSuffix(".") ? id.hasPrefix(item) : id == item
        }
    }

    /// Запись из ввода пользователя: пробелы убираются, пустое отбрасывается, повтор не добавляется.
    package static func adding(_ entry: String, to list: [String]) -> [String] {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return list }
        return list + [trimmed]
    }

    /// Сохранённый список (с разовой миграцией `addedLater`); ключа нет — значения по умолчанию.
    package static func load(defaults: UserDefaults = .standard) -> [String] {
        let saved = defaults.array(forKey: defaultsKey) as? [String]
        let applied = defaults.stringArray(forKey: addedLaterKey) ?? []
        let migrated = migrate(saved: saved, applied: applied)
        if migrated.applied != applied { defaults.set(migrated.applied, forKey: addedLaterKey) }
        if let list = migrated.saved {
            defaults.set(list, forKey: defaultsKey)
            return list
        }
        return saved ?? defaultList
    }

    /// Разовое добавление новых умолчаний. `saved` — сохранённый список (nil — ключа нет: действуют умолчания, новое
    /// в них уже есть), `applied` — записи, которые уже добавлялись. Возвращает список для сохранения (nil — не менять)
    /// и новую отметку «уже добавлены».
    package static func migrate(saved: [String]?, applied: [String]) -> (saved: [String]?, applied: [String]) {
        let pending = addedLater.filter { entry in !applied.contains { $0.caseInsensitiveCompare(entry) == .orderedSame } }
        guard !pending.isEmpty else { return (nil, applied) }
        guard var list = saved else { return (nil, applied + pending) }
        for entry in pending { list = adding(entry, to: list) }
        return (list, applied + pending)
    }

    // MARK: - Состояние

    package func isExcluded(_ bundleID: String?) -> Bool { Self.matches(bundleID, in: list) }

    /// Передний план сменился (из наблюдателя активации; для тестов — напрямую).
    package func frontChanged(to bundleID: String?) {
        frontBundleID = bundleID
        recompute()
    }

    private func recompute() {
        let now = Self.matches(frontBundleID, in: list)
        guard now != isFrontExcluded else { return }
        isFrontExcluded = now
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    package func set(_ newList: [String]) {
        list = newList
        UserDefaults.standard.set(newList, forKey: Self.defaultsKey)
        recompute()
    }

    package func add(_ entry: String) { set(Self.adding(entry, to: list)) }

    package func remove(_ entry: String) { set(list.filter { $0 != entry }) }

    package func resetToDefaults() {
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        list = Self.defaultList
        recompute()
    }

    /// Название для списка: имя программы, если она установлена, иначе сам bundle id.
    package static func title(for entry: String) -> String {
        if !entry.hasSuffix("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return entry
    }
}

/// Список программ, который правят на странице настроек: общий «Исключённые программы» и свой у «Клавиш Windows».
/// Запись — bundle id или префикс с точкой на конце.
@MainActor
package protocol AppListStore: ObservableObject {
    var list: [String] { get }
    func add(_ entry: String)
    func remove(_ entry: String)
    func resetToDefaults()
    func isExcluded(_ bundleID: String?) -> Bool
}
