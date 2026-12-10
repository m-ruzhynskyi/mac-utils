import AppKit
import Foundation
import Security
import MUCore
import MUDesign

/// Автообновление из GitHub Releases: раз в несколько часов смотрит последний
/// релиз репозитория, скачивает MacUtils.zip, подменяет приложение и перезапускает его.
@MainActor
package final class Updater: NSObject, ObservableObject {
    package static let shared = Updater()

    package enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    @Published package private(set) var state: State = .idle
    @Published package private(set) var lastCheck: Date?

    private static let assetName = "MacUtils.zip"
    private var timer: Timer?

    package var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Канал сборки. Ключ `MUReleaseChannel` прописывает `build.sh`: `release` при `MU_RELEASE=1`, иначе `dev`.
    /// Нет ключа (запуск без бандла, чужая сборка) — `dev`: сам ничего не ставит.
    package enum Channel: Equatable {
        case release, dev

        package init(infoValue: Any?) {
            self = (infoValue as? String) == "release" ? .release : .dev
        }

        /// Только релизные сборки ставят обновления без нажатия кнопки.
        package var installsAutomatically: Bool { self == .release }
    }

    package var releaseChannel: Channel {
        Channel(infoValue: Bundle.main.object(forInfoDictionaryKey: "MUReleaseChannel"))
    }

    /// Версия для интерфейса: `1.4.3` у релиза, `1.4.3 · dev abc1234+12` у dev-сборки, `1.4.3 · тест abc1234` у тестовой
    /// сборки из CI (см. docs/VERSIONING.md).
    package var displayVersion: String {
        let info = Bundle.main
        return Self.displayVersion(short: currentVersion, channel: releaseChannel,
                                   commit: info.object(forInfoDictionaryKey: "MUGitCommit") as? String,
                                   since: info.object(forInfoDictionaryKey: "MUCommitsSinceRelease") as? String,
                                   testBuild: Self.isTestBuild(info.object(forInfoDictionaryKey: "MUTestBuild")))
    }

    /// Ключ `MUTestBuild` прописывает `build.sh` при `MU_TEST_BUILD=1`. На проверку обновлений не влияет: тестовая сборка
    /// несёт номер последнего выпуска и канал release, поэтому следующий выпуск ставится как обычно.
    package nonisolated static func isTestBuild(_ infoValue: Any?) -> Bool {
        (infoValue as? String) == "1" || (infoValue as? Bool) == true || (infoValue as? NSNumber)?.intValue == 1
    }

    package nonisolated static func displayVersion(short: String, channel: Channel, commit: String?, since: String?,
                                                   testBuild: Bool = false) -> String {
        if testBuild {
            guard let commit, !commit.isEmpty, commit != "unknown" else { return L("%@ · тест", short) }
            return L("%@ · тест %@", short, commit)
        }
        guard channel == .dev else { return short }
        var text = "\(short) · dev"
        if let commit, !commit.isEmpty, commit != "unknown" {
            text += " \(commit)"
            if let since, !since.isEmpty, since != "?" { text += "+\(since)" }
        }
        return text
    }

    /// Репозиторий «владелец/имя»: из настроек или из Info.plist (его прописывает сборка на GitHub).
    package var repository: String {
        let custom = UserDefaults.standard.string(forKey: Pref.updateRepo)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        return (Bundle.main.object(forInfoDictionaryKey: "MUUpdateRepo") as? String) ?? ""
    }

    // MARK: - Расписание

    package func start() {
        let defaults = UserDefaults.standard
        if let updated = defaults.string(forKey: Pref.justUpdatedTo) {
            defaults.removeObject(forKey: Pref.justUpdatedTo)
            if updated == currentVersion {
                Toast.show(L("Mac Utils обновлён до %@", updated), symbol: "arrow.down.circle.fill", tint: .green)
            } else {
                // Скрипт замены не отработал (процесс не вышел вовремя, нет прав): остались на старой версии.
                Toast.show(L("Обновление до %@ не установилось", updated), symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
        // Новая линейка версий — один раз показываем «Что нового».
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated { AppRouter.shared.showWhatsNewIfUpdated() }
        }
        let timer = Timer(timeInterval: 6 * 3600, target: self, selector: #selector(scheduledCheck),
                          userInfo: nil, repeats: true)
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            self.scheduledCheck()
        }
    }

    /// Повторная попытка отложена: одна цепочка, а не по одной на каждую «занятую» проверку.
    private var deferredCheck: DispatchWorkItem?
    package static let deferDelay: TimeInterval = 600

    @objc private func scheduledCheck() {
        guard UserDefaults.standard.bool(forKey: Pref.autoUpdate) else { return }
        // Идёт запись, эфир, просмотр, удаление и т. п. — перезапуск всё оборвёт; попробуем позже.
        if BusyRegistry.shouldDefer(BusyRegistry.shared.active) {
            deferInstall()
            return
        }
        check(install: releaseChannel.installsAutomatically, userInitiated: false)
    }

    private func deferInstall() {
        deferredCheck?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { Updater.shared.scheduledCheck() } }
        deferredCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deferDelay, execute: work)
    }

    // MARK: - Проверка

    package func check(install: Bool, userInitiated: Bool) {
        switch state {
        case .checking, .installing: return
        default: break
        }
        let repo = repository
        guard repo.split(separator: "/").count == 2 else {
            if userInitiated { state = .failed(L("Укажите репозиторий в формате владелец/имя")) }
            return
        }
        state = .checking
        Task { @MainActor in
            do {
                let release = try await Self.fetchLatest(repo: repo)
                self.lastCheck = Date()
                guard Self.isVersion(release.version, newerThan: self.currentVersion) else {
                    self.state = .upToDate
                    return
                }
                self.state = .available(release.version)
                if install {
                    // Автоматическая установка не перезапускает приложение посреди записи или эфира.
                    if !userInitiated, BusyRegistry.shouldDefer(BusyRegistry.shared.active) {
                        self.deferInstall()
                        return
                    }
                    try await self.install(release, automatic: !userInitiated)
                }
            } catch {
                // Установка не удалась — подтверждение перезапуска ради неё больше не действует.
                BusyRegistry.shared.terminationConfirmed = false
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    package func installAvailable() {
        if case .available = state {
            check(install: true, userInitiated: true)
        }
    }

    // MARK: - GitHub

    package struct ReleaseInfo {
        package let version: String
        package let zipURL: URL
    }

    private struct ReleaseDTO: Decodable {
        package let tagName: String
        package let draft: Bool
        package let prerelease: Bool
        package let assets: [Asset]

        package struct Asset: Decodable {
            package let name: String
            package let browserDownloadURL: URL

            package enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        package enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }
    }

    private static func fetchLatest(repo: String) async throws -> ReleaseInfo {
        // Список, а не /latest: в том же репозитории есть релизы Windows-версии — берём только Mac-релиз.
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=20") else {
            throw UpdateError(L("Неверное имя репозитория"))
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacUtils-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            throw UpdateError(L("Релизы не найдены (репозиторий приватный или релизов ещё нет)"))
        }
        guard status == 200 else { throw UpdateError(L("GitHub ответил %lld", status)) }
        return try parseRelease(data)
    }

    /// Компоненты версии из тега строго вида `v<цифры>.<цифры>.<цифры>`; всё остальное
    /// (`windows-latest`, `v1.4.0-beta.1`, `v1.4`, `v1.4.0.1`) — nil.
    package nonisolated static func strictVersion(tag: String) -> [Int]? {
        guard tag.hasPrefix("v") else { return nil }
        let parts = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count == 1 || part.first != "0", part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        return numbers
    }

    /// Самый новый Mac-релиз из ответа GitHub (список релизов), независимо от порядка в списке.
    package static func parseRelease(_ data: Data) throws -> ReleaseInfo {
        let releases = try JSONDecoder().decode([ReleaseDTO].self, from: data)
        var best: (numbers: [Int], tag: String, url: URL)?
        for release in releases where !release.draft && !release.prerelease {
            guard let numbers = strictVersion(tag: release.tagName),
                  let asset = release.assets.first(where: { $0.name == assetName }) else { continue }
            if let current = best, numbers.lexicographicallyPrecedes(current.numbers) { continue }
            best = (numbers, release.tagName, asset.browserDownloadURL)
        }
        guard let best else { throw UpdateError(L("Релиз Mac Utils не найден")) }
        return ReleaseInfo(version: String(best.tag.dropFirst()), zipURL: best.url)
    }

    package nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Установка

    private func install(_ release: ReleaseInfo, automatic: Bool) async throws {
        // Ручная установка во время записи или эфира: спрашиваем до скачивания. Согласие учитывается при выходе,
        // отказ оставляет всё как было (не «Устанавливаю…» навсегда).
        if !automatic, let prompt = BusyRegistry.quitPrompt(for: BusyRegistry.shared.active) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Обновление перезапустит Mac Utils")
            alert.informativeText = prompt.title + ". " + prompt.message
            alert.addButton(withTitle: L("Обновить и перезапустить"))
            alert.addButton(withTitle: L("Не сейчас"))
            ScreenOutput.activateApp(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else {
                state = .available(release.version)
                return
            }
            BusyRegistry.shared.terminationConfirmed = true
        }
        state = .installing(release.version)
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError(AppRouter.shared.isInApplications()
                ? L("Нет прав на запись в %@", parent.path)
                : L("Перенесите Mac Utils в «Программы» и запустите оттуда — тогда он сможет обновляться"))
        }

        let (downloaded, response) = try await URLSession.shared.download(from: release.zipURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError(L("Не удалось скачать обновление"))
        }
        let bundleID = Bundle.main.bundleIdentifier
        let staged = target.appendingPathExtension("new")
        let currentShort = currentVersion
        let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        do {
            // Требование — из запущенного кода, а не из бандла на диске, который мог измениться.
            let requirement = try Self.currentRequirement()
            let work = try await Task.detached(priority: .userInitiated) { () -> URL in
                let fm = FileManager.default
                let work = fm.temporaryDirectory.appendingPathComponent("MacUtilsUpdate-\(UUID().uuidString)")
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent("update.zip")
                try fm.moveItem(at: downloaded, to: zip)
                // Размер — до распаковки: подпись проверяется только после неё, а архив-«бомба» мог бы забить диск.
                try Self.checkArchive(zip)
                let unpacked = work.appendingPathComponent("unpacked")
                try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
                try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
                guard let app = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: [.isSymbolicLinkKey])
                    .first(where: { $0.pathExtension == "app" }) else {
                    throw UpdateError(L("В архиве нет приложения"))
                }
                if (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                    throw UpdateError(L("В архиве символическая ссылка вместо приложения"))
                }
                guard let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleID else {
                    throw UpdateError(L("Архив содержит другое приложение"))
                }
                // Версия внутри бандла должна совпасть с релизом и быть новее: иначе подсунут старую подписанную сборку.
                try Self.checkVersions(bundleShort: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                       bundleBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                                       release: release.version, currentShort: currentShort, currentBuild: currentBuild)
                try Self.verifySignature(of: app, requirement: requirement)
                // Рядом с целью, чтобы последующая замена была переименованием на одном томе.
                try? fm.removeItem(at: staged)
                try Self.run("/usr/bin/ditto", [app.path, staged.path])
                // Карантин снимаем только у проверенной сборки, и копию, которая встанет на место, проверяем ещё раз.
                try? Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
                try Self.verifySignature(of: staged, requirement: requirement)
                return work
            }.value

            // Пока скачивали, могла начаться запись или эфир: автоматическую установку откладываем.
            if automatic, BusyRegistry.shouldDefer(BusyRegistry.shared.active) {
                try? FileManager.default.removeItem(at: staged)
                try? FileManager.default.removeItem(at: work)
                state = .available(release.version)
                deferInstall()
                return
            }
            // Скрипт ждёт выхода текущего процесса, меняет бандлы местами с откатом и запускает новую версию.
            let script = Self.installScript(pid: ProcessInfo.processInfo.processIdentifier,
                                            target: target, staged: staged, work: work)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }

        UserDefaults.standard.set(release.version, forKey: Pref.justUpdatedTo)
        AppRouter.shared.prepareForRelaunch()
        // Не прямо из этой задачи: при идущей записи или эфире выход ждёт `.terminateLater`, а вложенный цикл внутри
        // блока главной очереди её не разбирает — приложение зависало «на выходе» навсегда (см. AppTermination).
        AppTermination.terminate()
    }

    /// Версия внутри скачанного бандла: совпадает с релизом, новее текущей, номер сборки больше текущего.
    package nonisolated static func checkVersions(bundleShort: String?, bundleBuild: String?, release: String,
                                          currentShort: String, currentBuild: String?) throws {
        guard bundleShort == release else {
            throw UpdateError(L("Версия в архиве (%@) не совпадает с релизом %@", bundleShort ?? L("нет"), release))
        }
        guard isVersion(release, newerThan: currentShort) else {
            throw UpdateError(L("Версия %@ не новее установленной %@", release, currentShort))
        }
        guard let bundleBuild, isVersion(bundleBuild, newerThan: currentBuild ?? "0") else {
            throw UpdateError(L("Номер сборки в архиве (%@) не больше текущего (%@)", bundleBuild ?? L("нет"), currentBuild ?? "0"))
        }
    }

    /// Скрипт замены: `target` → `target.old`, `staged` → `target`; если второй `mv` не удался, старая версия возвращается.
    /// Ждёт выхода процесса не дольше `waitSeconds`: иначе убирает `staged` и ничего не меняет.
    package nonisolated static func installScript(pid: Int32, target: URL, staged: URL, work: URL, waitSeconds: Int = 60) -> String {
        let old = quote(target.path + ".old")
        let target = quote(target.path)
        let staged = quote(staged.path)
        return """
        waited=0
        while /bin/kill -0 \(pid) 2>/dev/null; do
          /bin/sleep 0.2
          waited=$((waited + 1))
          if [ "$waited" -ge \(waitSeconds * 5) ]; then
            /bin/rm -rf \(staged) \(quote(work.path))
            exit 1
          fi
        done
        /bin/rm -rf \(old)
        if /bin/mv \(target) \(old); then
          if /bin/mv \(staged) \(target); then
            /bin/rm -rf \(old)
          else
            /bin/mv \(old) \(target)
            /bin/rm -rf \(staged)
          fi
        else
          /bin/rm -rf \(staged)
        fi
        /usr/bin/touch \(target)
        /usr/bin/open \(target)
        /bin/rm -rf \(quote(work.path))
        """
    }

    /// Designated requirement запущенного приложения. Ad-hoc сборка требует точного cdhash,
    /// поэтому проверить издателя обновления по ней нельзя — отказываем.
    package nonisolated static func currentRequirement() throws -> SecRequirement {
        var selfCode: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode,
              SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else {
            throw UpdateError(L("Не удалось прочитать подпись текущей версии"))
        }
        var text: CFString?
        if SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text,
           (text as String).hasPrefix("cdhash") {
            throw UpdateError(L("Текущая сборка подписана ad-hoc: проверить издателя обновления нельзя"))
        }
        return requirement
    }

    /// То же по требованию бандла на диске (для тестов; в установке требование берётся из запущенного кода).
    package nonisolated static func verifySignature(of app: URL, matchingBundleAt current: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(current as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else {
            throw UpdateError(L("Не удалось прочитать подпись текущей версии"))
        }
        var text: CFString?
        if SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text,
           (text as String).hasPrefix("cdhash") {
            throw UpdateError(L("Текущая сборка подписана ad-hoc: проверить издателя обновления нельзя"))
        }
        try verifySignature(of: app, requirement: requirement)
    }

    /// Пределы архива обновления: само приложение с запасом (сейчас порядка 50–100 МБ).
    package nonisolated static let maxZipBytes = 500 * 1024 * 1024
    package nonisolated static let maxUnpackedBytes = 1500 * 1024 * 1024

    /// Размер zip и заявленный размер распакованного (из оглавления `unzip -l`) в пределах; иначе ошибка, распаковки не будет.
    package nonisolated static func checkArchive(_ zip: URL) throws {
        let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let listing = try? unzipListing(zip)
        try checkArchive(zipBytes: size, listing: listing)
    }

    package nonisolated static func checkArchive(zipBytes: Int, listing: String?) throws {
        guard zipBytes <= maxZipBytes else { throw UpdateError(L("Архив обновления слишком большой")) }
        guard let listing, let total = unpackedTotal(fromListing: listing) else {
            throw UpdateError(L("Не удалось прочитать оглавление архива обновления"))
        }
        guard total <= maxUnpackedBytes else { throw UpdateError(L("Архив обновления слишком велик после распаковки")) }
    }

    /// Итоговая строка `unzip -l`: « 123456  42 files».
    package nonisolated static func unpackedTotal(fromListing listing: String) -> Int? {
        for line in listing.split(separator: "\n").reversed() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 3, parts[1...].contains(where: { $0 == "files" || $0 == "file" }), let total = Int(parts[0]) { return total }
        }
        return nil
    }

    private nonisolated static func unzipListing(_ zip: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-l", zip.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError(L("Не удалось прочитать оглавление архива обновления")) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Бандл целостный и подписан по `requirement` (тот же издатель), без символических ссылок внутри.
    package nonisolated static func verifySignature(of app: URL, requirement: SecRequirement) throws {
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode else {
            throw UpdateError(L("Не удалось прочитать подпись обновления"))
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate
                               | kSecCSCheckNestedCode | kSecCSRestrictSymlinks | kSecCSRestrictToAppLike)
        var failure: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(newCode, flags, requirement, &failure) == errSecSuccess else {
            let reason = failure?.takeRetainedValue().localizedDescription ?? L("подпись не совпадает")
            throw UpdateError(L("Обновление подписано другим издателем или повреждено (%@)", reason))
        }
    }

    package nonisolated static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 120) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw UpdateError(L("%@ не ответил за %lld с", (tool as NSString).lastPathComponent, Int(timeout)))
        }
        guard process.terminationStatus == 0 else {
            throw UpdateError(L("%@ завершился с ошибкой %lld", (tool as NSString).lastPathComponent, Int(process.terminationStatus)))
        }
    }

    /// Экранирование для sh: 'путь с пробелами'.
    package nonisolated static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

package struct UpdateError: LocalizedError {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}
