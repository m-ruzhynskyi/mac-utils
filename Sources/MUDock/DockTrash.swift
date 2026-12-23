import AppKit
import MUCore
import MUDesign

/// Полна ли корзина; nil в составе панели — корзину не показываем.
package enum DockTrashState: Equatable, Sendable { case empty, full }

/// Системная корзина на панели: значок, открыть в Finder, переместить в неё файлы. Своей корзины у Mac Utils нет,
/// очистка — в `DockTrashEmptier`. Обращения к системе подменяются: тесты настоящую корзину не трогают.
@MainActor
package struct DockTrash {
    package var state: () -> DockTrashState
    package var open: () -> Void
    package var recycle: ([URL]) -> Void

    package init(state: @escaping () -> DockTrashState, open: @escaping () -> Void, recycle: @escaping ([URL]) -> Void) {
        self.state = state; self.open = open; self.recycle = recycle
    }

    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)

    package static let system = DockTrash(
        state: { AppEnvironment.isRunningTests ? .empty : state(of: folder) },
        open: {
            guard ScreenOutput.mayShow("Dock: открыть корзину") else { return }
            NSWorkspace.shared.open(folder)
        },
        recycle: { urls in
            guard !AppEnvironment.isRunningTests, !urls.isEmpty else { return }
            NSWorkspace.shared.recycle(urls) { moved, error in
                // Без имён файлов.
                Log.window.info("Dock: в корзину \(moved.count) из \(urls.count), ошибка: \((error as NSError?)?.code ?? 0)")
                guard error != nil || moved.count < urls.count else { return }
                Task { @MainActor in
                    Toast.show(L("Не всё удалось переместить в корзину"), symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
            }
        })

    /// Сколько записей в папке, видно по её числу ссылок (APFS): содержимое не читаем, поэтому «Полный доступ к диску»
    /// не нужен. Не узнали — считаем пустой. Корзины внешних дисков не учитываются.
    package nonisolated static func state(of folder: URL) -> DockTrashState {
        var info = stat(), service = stat()
        guard lstat(folder.path, &info) == 0 else { return .empty }
        // «.» и «..», а ещё служебный .DS_Store Finder.
        let own = 2 + (lstat(folder.appendingPathComponent(".DS_Store").path, &service) == 0 ? 1 : 0)
        return Int(info.st_nlink) > own ? .full : .empty
    }

    /// Что из перетащенного можно убрать: только файлы и папки. Диск не трогаем, лежащее в корзине — тоже.
    package nonisolated static func movable(_ urls: [URL], trash: URL = folder) -> [URL] {
        let inside = trash.standardizedFileURL.path
        return urls.filter { url in
            guard url.isFileURL else { return false }
            let path = url.standardizedFileURL.path
            guard path != "/", path != inside, !path.hasPrefix(inside + "/") else { return false }
            return (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume != true
        }
    }
}
