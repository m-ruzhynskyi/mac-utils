import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Кто меняет обои рабочего стола. Настоящий — `SystemDesktopSetter`; в тестах — подмена, реальные обои не трогаются.
@MainActor
package protocol WinterDesktopSetter: AnyObject {
    func current(for screen: NSScreen) -> URL?
    func set(_ url: URL, for screen: NSScreen) throws
}

package struct WinterWallpaperRefused: Error {}

@MainActor
package final class SystemDesktopSetter: WinterDesktopSetter {
    package init() {}
    package func current(for screen: NSScreen) -> URL? { NSWorkspace.shared.desktopImageURL(for: screen) }
    package func set(_ url: URL, for screen: NSScreen) throws {
        // Под тестами обои не меняются никогда, даже если тест забыл подменить установщик.
        guard !WinterTestGuard.underTests else { throw WinterWallpaperRefused() }
        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [
            .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
            .allowClipping: NSNumber(value: true),
        ])
    }
}

/// Обои «Зимы»: рисует картину под каждый экран (в фоне), ставит на все экраны и помнит прежние, чтобы вернуть.
/// Меняет обои только по явному действию пользователя — кнопкой в окне обоев.
@MainActor
package final class WinterWallpaperManager: ObservableObject {
    package static let shared = WinterWallpaperManager()

    @Published package private(set) var busy = false
    @Published package private(set) var applied: WinterWallpaper?
    @Published package private(set) var canRestore = false
    /// Меню «Обои…» просит открыть окно выбора.
    @Published package var showPicker = false

    package var setter: WinterDesktopSetter
    package var screens: () -> [NSScreen] = { NSScreen.screens }
    package let folder: URL
    private let defaults: UserDefaults
    private static let previousKey = "winter.wallpaper.previous"
    private static let appliedKey = "winter.wallpaper.applied"

    package nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Utils/Winter/Wallpapers", isDirectory: true)
    }

    package init(setter: WinterDesktopSetter? = nil, folder: URL = WinterWallpaperManager.defaultFolder, defaults: UserDefaults = .standard) {
        self.setter = setter ?? SystemDesktopSetter()
        self.folder = folder
        self.defaults = defaults
        applied = defaults.string(forKey: Self.appliedKey).flatMap(WinterWallpaper.init(rawValue:))
        canRestore = !previous.isEmpty
    }

    /// Прежние обои по экранам (ключ — UUID экрана), записываются только при первой смене.
    private var previous: [String: String] {
        get { defaults.dictionary(forKey: Self.previousKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.previousKey); canRestore = !newValue.isEmpty }
    }

    private static func key(_ screen: NSScreen) -> String {
        guard let id = screen.displayID else { return screen.localizedName }
        return WinterController.key(for: id)
    }

    private static func pixelSize(_ screen: NSScreen) -> (Int, Int) {
        let k = screen.backingScaleFactor
        return (Int((screen.frame.width * k).rounded()), Int((screen.frame.height * k).rounded()))
    }

    /// Файл картины нужного размера (рисуется один раз, потом берётся готовый).
    package nonisolated static func file(_ wp: WinterWallpaper, width: Int, height: Int, in folder: URL) -> URL? {
        let url = folder.appendingPathComponent("\(wp.rawValue)-\(width)x\(height).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let img = wp.render(width: width, height: height) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? url : nil
    }

    /// Поставить картину на все экраны. Возвращает, на скольких экранах получилось.
    @discardableResult
    package func apply(_ wp: WinterWallpaper) async -> Int {
        guard !busy else { return 0 }
        busy = true
        defer { busy = false }
        let targets = screens().map { ($0, Self.key($0), Self.pixelSize($0)) }
        let folder = self.folder
        let sizes = Array(Set(targets.map { "\($0.2.0)x\($0.2.1)" }))
        let files: [String: URL] = await Task.detached(priority: .userInitiated) {
            var out: [String: URL] = [:]
            for s in sizes {
                let p = s.split(separator: "x").compactMap { Int($0) }
                if p.count == 2, let url = Self.file(wp, width: p[0], height: p[1], in: folder) { out[s] = url }
            }
            return out
        }.value
        var prev = previous
        var done = 0
        for (screen, key, size) in targets {
            guard let url = files["\(size.0)x\(size.1)"] else { continue }
            if prev[key] == nil, let cur = setter.current(for: screen), !cur.path.hasPrefix(folder.path) {
                prev[key] = cur.absoluteString
            }
            do { try setter.set(url, for: screen); done += 1 } catch {}
        }
        previous = prev
        if done > 0 {
            applied = wp
            defaults.set(wp.rawValue, forKey: Self.appliedKey)
        }
        return done
    }

    /// Вернуть обои, которые стояли до «Зимы».
    @discardableResult
    package func restore() -> Int {
        let prev = previous
        var done = 0
        var left = prev
        for screen in screens() {
            let key = Self.key(screen)
            guard let s = prev[key], let url = URL(string: s) else { continue }
            if (try? setter.set(url, for: screen)) != nil { done += 1; left[key] = nil }
        }
        previous = left
        if left.isEmpty {
            applied = nil
            defaults.removeObject(forKey: Self.appliedKey)
        }
        return done
    }
}
