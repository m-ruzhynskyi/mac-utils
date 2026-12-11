import AVFoundation
import AppKit
import SwiftUI
import Vision
import MUAIBackend
import MUCore
import MUL10n
import MUDesign
import MUDownloadsSorter

/// Пустые папки дней и программ внутри умной папки — после очистки и ручного удаления снимков.
package enum ShotFolderCleanup {
    /// Удаляет пустые папки «дата/программа» и «дата» внутри `root` («…/Снимки экрана»). Пустая — внутри ничего,
    /// кроме `.DS_Store`. Сам корень, папки не с датой в имени, ссылки и всё за пределами корня не трогаются.
    /// Сегодняшняя и вчерашняя папки дня тоже: снимок сначала получает папку, а файл пишется чуть позже
    /// (кодирование в фоне), в том числе и после полуночи. Возвращает число удалённых папок.
    @discardableResult
    package static func removeEmptyFolders(in root: URL, now: Date = Date(), manager: FileManager = .default) -> Int {
        guard root.lastPathComponent == ShotLibraryRules.smartFolderName, isPlainDirectory(root) else { return 0 }
        let calendar = Calendar.current
        let recent: Set<String> = [ShotLibraryRules.dayName(now),
                                   ShotLibraryRules.dayName(calendar.date(byAdding: .day, value: -1, to: now) ?? now)]
        var removed = 0
        for day in subdirectories(of: root, manager: manager)
            where ShotLibraryRules.isDayName(day.lastPathComponent) && !recent.contains(day.lastPathComponent) {
            for app in subdirectories(of: day, manager: manager) where removeIfEmpty(app, manager: manager) {
                removed += 1
            }
            if removeIfEmpty(day, manager: manager) { removed += 1 }
        }
        return removed
    }

    /// Каталог, а не ссылка на него.
    private static func isPlainDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private static func subdirectories(of folder: URL, manager: FileManager) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        return ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []).filter(isPlainDirectory)
    }

    /// `.DS_Store` убирается, сам каталог — `rmdir`: он не удаляет непустое, даже если файл появился только что.
    private static func removeIfEmpty(_ folder: URL, manager: FileManager) -> Bool {
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path),
              names.allSatisfy({ $0 == ".DS_Store" }) else { return false }
        if !names.isEmpty { unlink(folder.appendingPathComponent(".DS_Store").path) }
        return rmdir(folder.path) == 0
    }
}

/// «Умная папка» снимков: свои снимки сохраняются по дням и программам, системные
/// (⌘⇧3/4) — по желанию тоже; текст на картинках распознаётся для поиска.
@MainActor
package final class ScreenshotLibrary: ObservableObject {
    package static let shared = ScreenshotLibrary()

    @Published package private(set) var records: [ShotRecord] = []
    @Published package private(set) var indexing = 0

    /// Программа, которая была впереди, когда начали снимок.
    package var captureApp = ""

    private var watcher: DispatchSourceFileSystemObject?
    private var watchedFolder: URL?
    private var cleanupTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    /// Последняя проверка срока и срок, с которым она шла: `sync()` на каждую запись в настройки не обходит диск.
    private var lastCheck: Date?
    private var lastCheckDays: Int?
    /// Когда в последний раз писали в журнал про файлы, не ушедшие в Корзину.
    private var lastFailureLog: Date?
    package static let checkInterval: TimeInterval = 600
    package static let failureLogInterval: TimeInterval = 3600

    /// Файл индекса; nil — индекс не пишется (тесты, снимки интерфейса).
    private let indexFile: URL?
    /// Корни умной папки, где убираются пустые папки (кроме корней удалённых снимков).
    private let folderRoots: () -> [URL]
    /// В Корзину. Подменяется в тестах: настоящая Корзина и папки пользователя не трогаются.
    private let trash: (URL) throws -> Void

    private static var indexURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Mac Utils", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("screenshots.json")
    }

    /// Для тестов и снимков интерфейса: готовые записи, индекс на диске не читается. Без `indexFile` индекс
    /// не пишется, без `folderRoots` пустые папки убираются только там, где лежали удалённые снимки.
    package init(records: [ShotRecord], indexFile: URL? = nil, folderRoots: [URL] = [],
         trash: @escaping (URL) throws -> Void = { _ in throw CocoaError(.featureUnsupported) }) {
        self.records = records
        self.indexFile = indexFile
        self.folderRoots = { folderRoots }
        self.trash = trash
    }

    private init() {
        indexFile = Self.indexURL
        folderRoots = {
            [Pref.screenshotDirectory, Pref.recordingDirectory].map { ShotLibraryRules.smartRoot(in: $0.standardizedFileURL) }
        }
        trash = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        if let data = try? Data(contentsOf: Self.indexURL),
           let decoded = try? JSONDecoder().decode([ShotRecord].self, from: data) {
            records = decoded.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        // Часовой таймер во сне стоит: после пробуждения срок проверяется сразу.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let library = ScreenshotLibrary.shared
                if library.enabled { library.removeExpired() }
            }
        }
    }

    package var enabled: Bool { ShotLibraryRules.libraryEnabled }

    /// Проверка из `sync()`: сразу при включении и смене срока, иначе не чаще `checkInterval`. Возвращает, была ли проверка.
    @discardableResult
    package func checkIfDue(now: Date = Date(), days: Int? = nil) -> Bool {
        let days = days ?? UserDefaults.standard.integer(forKey: Pref.screenshotLibraryTrashDays)
        if let lastCheck, lastCheckDays == days, now >= lastCheck, now.timeIntervalSince(lastCheck) < Self.checkInterval {
            return false
        }
        removeExpired(now: now, days: days)
        return true
    }

    package func sync() {
        watcher?.cancel()
        watcher = nil
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        // sync() вызывается при любой записи в UserDefaults: проверка — только при включении и смене срока
        // или не чаще раза в 10 минут. Таймер и пробуждение проверяют сами.
        if enabled { checkIfDue() } else { lastCheck = nil }
        if enabled, UserDefaults.standard.integer(forKey: Pref.screenshotLibraryTrashDays) > 0 {
            let timer = Timer(timeInterval: 3600, repeats: true) { _ in
                MainActor.assumeIsolated { _ = ScreenshotLibrary.shared.removeExpired() }
            }
            timer.tolerance = 300
            RunLoop.main.add(timer, forMode: .common)
            cleanupTimer = timer
        }
        // Один раз забираем то, что лежало в папке до умной папки.
        if enabled, !UserDefaults.standard.bool(forKey: Pref.screenshotLibraryImported) {
            UserDefaults.standard.set(true, forKey: Pref.screenshotLibraryImported)
            importExisting()
        }
        guard enabled, UserDefaults.standard.bool(forKey: Pref.screenshotLibrarySystem) else { return }
        let folder = Self.systemScreenshotFolder
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { ScreenshotLibrary.shared.collectSystemScreenshots() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        watchedFolder = folder
    }

    /// Куда macOS кладёт снимки ⌘⇧3/4 (com.apple.screencapture location, иначе Рабочий стол).
    package static var systemScreenshotFolder: URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
    }

    // MARK: - Сохранение

    /// Путь для нового снимка: в умной папке — по дню и программе.
    package func destination(fileName: String, root: URL) -> URL {
        guard enabled else { return root.appendingPathComponent(fileName) }
        let folder = ShotLibraryRules.folder(root: root, date: Date(), app: captureApp)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(fileName)
    }

    /// Запомнить снимок и распознать текст в фоне.
    package func add(_ url: URL, image: CGImage?, app: String, date: Date = Date()) {
        guard enabled else { return }
        let record = ShotRecord(path: url.path, date: date, app: ShotLibraryRules.sanitized(app), text: "")
        records.removeAll { $0.path == record.path }
        records.append(record)
        records.sort { $0.date > $1.date }
        save()
        indexing += 1
        let isVideo = record.isVideo
        Task.detached(priority: .utility) {
            // В видео текст не распознаём — ищутся по программе, дате и имени.
            let cgImage = isVideo ? nil : (image ?? NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let text = cgImage.map(TextRecognizer.recognize) ?? ""
            await MainActor.run {
                let library = ScreenshotLibrary.shared
                if let index = library.records.firstIndex(where: { $0.path == record.path }) {
                    library.records[index].text = text
                }
                library.indexing -= 1
                library.save()
                library.nameWithAI(record.path, text: text, app: record.app)
            }
        }
    }

    /// Умное имя по распознанному тексту (ИИ); файл переименовывается.
    package func nameWithAI(_ path: String, text: String, app: String) {
        guard AI.isOn(Pref.aiShotNames), text.count >= 12 else { return }
        Task {
            guard let name = try? await ShotNamer.name(for: text, app: app),
                  let index = records.firstIndex(where: { $0.path == path }),
                  let renamed = ShotNamer.renamed(URL(fileURLWithPath: path), to: name) else { return }
            records[index].path = renamed.path
            save()
            Log.ai.info("Снимок назван: \(renamed.lastPathComponent, privacy: .private)")
        }
    }

    /// Системные снимки с Рабочего стола (или их папки) — в умную папку.
    package func collectSystemScreenshots() {
        guard enabled, let folder = watchedFolder else { return }
        let manager = FileManager.default
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Другое"  // l10n: data — имя папки на диске
        for url in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where ShotLibraryRules.isSystemScreenshot(url.lastPathComponent) {
            let target = destination(fileName: url.lastPathComponent, root: Pref.screenshotDirectory)
            guard (try? manager.moveItem(at: url, to: target)) != nil else { continue }
            add(target, image: nil, app: app)
        }
    }

    /// Уже сохранённые снимки и записи из корня папки — в «Снимки экрана/дата/Другое».
    /// Из папки снимков и из папки видео (если она своя).
    @discardableResult
    package func importExisting() -> Int {
        let roots = Set([Pref.screenshotDirectory.standardizedFileURL, Pref.recordingDirectory.standardizedFileURL])
        return roots.reduce(0) { $0 + importExisting(from: $1) }
    }

    @discardableResult
    package func importExisting(from root: URL) -> Int {
        guard enabled else { return 0 }
        let manager = FileManager.default
        var count = 0
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey]
        for url in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
            where ShotLibraryRules.isCapture(url.lastPathComponent) {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            let date = values?.creationDate ?? Date()
            let folder = ShotLibraryRules.folder(root: root, date: date, app: "Другое")  // l10n: data — имя папки на диске
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let existing = Set((try? manager.contentsOfDirectory(atPath: folder.path)) ?? [])
            let target = folder.appendingPathComponent(DownloadsRules.uniqueName(url.lastPathComponent, existing: existing))
            guard (try? manager.moveItem(at: url, to: target)) != nil else { continue }
            add(target, image: nil, app: "Другое", date: date)  // l10n: data — имя папки на диске
            count += 1
        }
        return count
    }

    /// Снимки и видео старше срока — в Корзину (безвозвратно ничего не удаляется). Не ушёл в Корзину — запись
    /// остаётся, попытка повторится при следующей проверке. Файл удалили руками — запись уходит из индекса.
    /// Потом убираются пустые папки дней и программ. Возвращает, сколько файлов ушло в Корзину.
    @discardableResult
    package func removeExpired(now: Date = Date(), days: Int? = nil) -> Int {
        let days = days ?? UserDefaults.standard.integer(forKey: Pref.screenshotLibraryTrashDays)
        lastCheck = now
        lastCheckDays = days
        let manager = FileManager.default
        // Нет файла — запись уходит из индекса, но только если корень умной папки на месте: иначе том не
        // смонтирован (внешний диск, сеть после пробуждения), и записи нужны, когда он вернётся.
        var rootExists: [String: Bool] = [:]
        func isAvailable(_ record: ShotRecord) -> Bool {
            let root = (ShotLibraryRules.smartRoot(of: record) ?? record.url.deletingLastPathComponent()).path
            if let known = rootExists[root] { return known }
            var isDirectory: ObjCBool = false
            let exists = manager.fileExists(atPath: root, isDirectory: &isDirectory) && isDirectory.boolValue
            rootExists[root] = exists
            return exists
        }
        var gone = Set<String>(), unavailable = Set<String>()
        for record in records where !manager.fileExists(atPath: record.path) {
            if isAvailable(record) { gone.insert(record.path) } else { unavailable.insert(record.path) }
        }
        let missing = gone.count
        var roots = Set(records.filter { gone.contains($0.path) }.compactMap(ShotLibraryRules.smartRoot(of:)))
        var trashed = 0, failed = 0
        var lastError: NSError?
        for record in records where !gone.contains(record.path) && !unavailable.contains(record.path)
            && ShotLibraryRules.isExpired(record, days: days, now: now) {
            do {
                try trash(record.url)
                trashed += 1
                gone.insert(record.path)
                if let root = ShotLibraryRules.smartRoot(of: record) { roots.insert(root) }
            } catch {
                failed += 1
                lastError = error as NSError
            }
        }
        if !gone.isEmpty {
            records.removeAll { gone.contains($0.path) }
            save()
        }
        if trashed > 0 { Log.capture.info("Умная папка: в Корзину \(trashed) старых снимков и видео") }
        if missing > 0 { Log.capture.info("Умная папка: \(missing) записей без файла убрано из индекса") }
        if failed > 0, let lastError, lastFailureLog.map({ now < $0 || now.timeIntervalSince($0) >= Self.failureLogInterval }) ?? true {
            lastFailureLog = now
            Log.capture.error("Умная папка: \(failed) снимков не ушло в Корзину, повторим позже (\(lastError.domain, privacy: .public) \(lastError.code))")
        }
        removeEmptyFolders(roots.union(folderRoots()), now: now)
        return trashed
    }

    /// «В Корзину» из умной папки. Не получилось — снимок остаётся в списке.
    @discardableResult
    package func remove(_ record: ShotRecord) -> Bool {
        if FileManager.default.fileExists(atPath: record.path) {
            do {
                try trash(record.url)
            } catch {
                let error = error as NSError
                Log.capture.error("Умная папка: снимок не ушёл в Корзину (\(error.domain, privacy: .public) \(error.code))")
                return false
            }
        }
        records.removeAll { $0.path == record.path }
        save()
        removeEmptyFolders(Set(ShotLibraryRules.smartRoot(of: record).map { [$0] } ?? []), now: Date())
        return true
    }

    private func removeEmptyFolders(_ roots: Set<URL>, now: Date) {
        let removed = roots.reduce(0) { $0 + ShotFolderCleanup.removeEmptyFolders(in: $1, now: now) }
        if removed > 0 { Log.capture.info("Умная папка: убрано пустых папок: \(removed)") }
    }

    private func save() {
        guard let indexFile, let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: indexFile, options: .atomic)
    }
}

// MARK: - Вид

package struct ScreenshotLibraryView: View {
    package init(library: ScreenshotLibrary, compact: Bool = false) {
        self.library = library
        self.compact = compact
    }

    @ObservedObject package var library: ScreenshotLibrary
    package var compact = false
    @State private var query = ""
    @State private var kind = 0
    @AppStorage(Pref.screenshotLibrary) private var enabled = true

    @ObservedObject private var semantic = SemanticShotSearch.shared

    private var results: [ShotRecord] {
        let words = semantic.words(for: query)
        return library.records.filter {
            (ShotLibraryRules.matches($0, query: query) || SemanticShotSearch.matches($0, words: words))
                && (kind == 0 || (kind == 2) == $0.isVideo)
        }
    }

    package var body: some View {
        ToolsPageFrame(.shots, compact: compact) {
            VStack(spacing: compact ? DS.Space.s : DS.Space.m) {
                toolbar
                if !enabled {
                    EmptyState(L("Умная папка выключена"), systemImage: "photo.on.rectangle.angled",
                               message: L("Включите её в настройках «Снимки экрана»."))
                } else if results.isEmpty {
                    EmptyState(library.records.isEmpty ? L("Здесь появятся ваши снимки (⌘⇧X)") : L("Ничего не найдено"),
                               systemImage: "photo.on.rectangle.angled")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 104 : 150), spacing: DS.Space.m)], spacing: DS.Space.m) {
                            ForEach(results) { record in
                                ShotThumbnail(record: record, compact: compact)
                                    .onTapGesture(count: 2) { Self.open(record) }
                                    .onDrag { NSItemProvider(contentsOf: record.url) ?? NSItemProvider() }
                                    .contextMenu {
                                        Button(L("Скопировать")) { Self.copy(record) }
                                        Button(L("Открыть")) { Self.open(record) }
                                        if record.isVideo, record.url.pathExtension.lowercased() != "gif", !UserDefaults.standard.bool(forKey: Pref.playerOpensShots) {
                                            Button(L("Открыть в плеере Mac Utils")) { AppRouter.shared.openMedia([record.url]) }
                                        }
                                        Button(L("Показать в Finder")) { NSWorkspace.shared.activateFileViewerSelecting([record.url]) }
                                        Button(L("Скопировать текст")) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(record.text, forType: .string)
                                        }
                                        .disabled(record.text.isEmpty)
                                        Divider()
                                        Button(L("В Корзину")) {
                                            if !library.remove(record) {
                                                Toast.show(L("Не удалось переместить в Корзину"), symbol: "exclamationmark.triangle.fill", tint: .orange)
                                            }
                                        }
                                    }
                            }
                        }
                        .padding(.vertical, compact ? 0 : DS.Space.xs)
                        .padding(.bottom, compact ? DS.Space.s : 0)
                    }
                }
            }
            .padding(.horizontal, compact ? DS.Space.m : 0)
            .padding(.top, compact ? DS.Space.s : 0)
        }
    }

    /// Поиск, фильтр (все / снимки / видео), прогресс распознавания и папка.
    private var toolbar: some View {
        VStack(spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                ToolsSearchField(prompt: L("Поиск по тексту на снимке, программе, дате"), text: $query)
                    .onChange(of: query) { _, value in semantic.expand(value) }
                if semantic.thinking {
                    Image(systemName: "sparkles").foregroundStyle(.dsAccText).help(L("Ищу по смыслу…"))
                } else if !semantic.words(for: query).isEmpty {
                    Image(systemName: "sparkles").foregroundStyle(.dsMute)
                        .help(L("Ищу и по смыслу: ") + semantic.words(for: query).joined(separator: ", "))
                }
            }
            HStack(spacing: DS.Space.s) {
                Chip(L("Все"), selected: kind == 0) { kind = 0 }.help(L("Все"))
                Chip(L("Снимки"), selected: kind == 1) { kind = 1 }.help(L("Только снимки"))
                Chip(L("Видео"), selected: kind == 2) { kind = 2 }.help(L("Только видео"))
                Spacer()
                if library.indexing > 0 {
                    ProgressView().controlSize(.small).help(L("Распознаётся текст…"))
                }
                IconButton(L("Открыть папку снимков"), systemImage: "folder", compact: true) {
                    NSWorkspace.shared.open(Pref.screenshotDirectory.appendingPathComponent("Снимки экрана"))  // l10n: data — имя папки на диске
                }
            }
        }
    }
}

extension ScreenshotLibraryView {
    /// Видео (кроме GIF) — в плеере Mac Utils, если так выбрано в настройках плеера; остальное — программой по умолчанию.
    package static func open(_ record: ShotRecord) {
        if record.isVideo, record.url.pathExtension.lowercased() != "gif", UserDefaults.standard.bool(forKey: Pref.playerOpensShots) {
            AppRouter.shared.openMedia([record.url])
        } else {
            NSWorkspace.shared.open(record.url)
        }
    }

    /// В буфер — и файл (вставка в Finder, Telegram, почту), и картинка (вставка в редакторы и чаты).
    package static func copy(_ record: ShotRecord) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var objects: [NSPasteboardWriting] = [record.url as NSURL]
        if !record.isVideo, let image = NSImage(contentsOf: record.url) { objects.append(image) }
        pasteboard.writeObjects(objects)
        Toast.show(L("Скопировано"), symbol: "doc.on.doc.fill")
    }
}

private struct ShotThumbnail: View {
    @State private var hovering = false

    package let record: ShotRecord
    package let compact: Bool
    @State private var image: NSImage?

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            ZStack {
                Color.dsField
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                }
                if record.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: compact ? 20 : 26))
                        .foregroundStyle(.white, .black.opacity(0.45))
                }
            }
            .frame(height: compact ? 64 : 96)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if hovering {
                    IconButton(L("Скопировать (или перетащите снимок куда нужно)"), systemImage: "doc.on.doc", compact: true) {
                        ScreenshotLibraryView.copy(record)
                    }
                    .scaleEffect(0.8)
                    .padding(2)
                }
            }
            .onHover { hovering = $0 }
            Text(record.app == LK("Другое") ? L("Другое") : record.app).font(DS.Font.caption).foregroundStyle(.dsText).lineLimit(1)
            Text(record.date, format: .dateTime.day().month().hour().minute().locale(MUL10n.locale))
                .font(DS.Font.mono(11, relativeTo: .caption2)).foregroundStyle(.dsMute)
        }
        .padding(DS.Space.s)
        .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
        .help(record.text.isEmpty ? record.url.lastPathComponent : String(record.text.prefix(300)))
        .task(id: record.path) {
            let url = record.url
            if record.isVideo && url.pathExtension.lowercased() != "gif" {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 240, height: 240)
                if let frame = try? await generator.image(at: .zero).image {
                    image = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
                }
                return
            }
            image = await Task.detached(priority: .utility) {
                NSImage(contentsOf: url).flatMap { Self.thumbnail($0) }
            }.value
        }
    }

    nonisolated private static func thumbnail(_ image: NSImage) -> NSImage? {
        let side: CGFloat = 240
        let scale = min(side / max(image.size.width, 1), side / max(image.size.height, 1), 1)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let thumb = NSImage(size: size)
        thumb.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        thumb.unlockFocus()
        return thumb
    }
}
