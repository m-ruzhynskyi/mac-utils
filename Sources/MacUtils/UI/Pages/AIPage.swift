import AppKit
import SwiftUI
import MUAIBackend
import MUCore
import MUDesign
import MUDownloadsSorter
import MUScreenShare
import MUTextEditor

// MARK: - ИИ

struct AIPage: View {
    @ObservedObject private var hotKeys = HotKeyPrefs.shared
    @AppStorage(Pref.ai) private var enabled = true
    @AppStorage(Pref.aiProvider) private var provider = AIProvider.standard.rawValue
    @AppStorage(Pref.aiFallback) private var fallback = false
    @AppStorage(Pref.aiFixText) private var fixText = true
    @AppStorage(Pref.aiShotNames) private var shotNames = false
    @AppStorage(Pref.aiShotSearch) private var shotSearch = true
    @AppStorage(Pref.aiDownloads) private var downloads = true
    @AppStorage(Pref.aiDownloadsTags) private var downloadsTags = false
    @AppStorage(Pref.aiTasks) private var tasks = true
    @AppStorage(Pref.aiCleanup) private var cleanup = true
    @AppStorage(Pref.aiShelf) private var shelf = false
    @AppStorage(Pref.meetingsReport) private var meetings = false
    @ObservedObject private var status = AIStatus.shared
    @ObservedObject private var tagger = DocumentTagger.shared
    /// Демо для снимков интерфейса: не запускает codex и claude, состояния готовые.
    var demo = false

    var body: some View {
        SettingsPage(.ai, isOn: $enabled, toggleLabel: L("ИИ-функции")) {
            GroupLabel(L("Сервис"))
            ListCard {
                Row(L("ИИ для всех функций"), subtitle: L("Через программу на этом Mac, под вашим аккаунтом. Подсказчик на встрече отвечает тем же сервисом."), systemImage: "sparkles") {
                    Segmented(selection: providerBinding,
                              options: AIProvider.allCases.map { (value: $0, title: $0.title) })
                }
                ForEach(AIProvider.allCases, id: \.self) { item in
                    AIConnectionRow(provider: item, connection: connection(item),
                                    check: demo ? nil : { status.refresh() })
                }
                ToggleRow(L("Запасной сервис"),
                          subtitle: L("Если %@ не ответил за %lld с или ошибся — спросить %@.", selected.title, Int(AI.fallbackSeconds), selected.other.title),
                          systemImage: "arrow.triangle.branch", isOn: $fallback)
            }
            .disabled(!enabled)
            GroupLabel(L("Функции"))
            ListCard {
                ToggleRow(L("Исправить ошибки в выделенном тексте — %@", HotKeyRegistry.combo(for: .fixText).title),
                          subtitle: L("Опечатки, орфография, пунктуация; выделение заменяется исправленным текстом."),
                          systemImage: "text.badge.checkmark", isOn: $fixText)
                ToggleRow(L("Умные имена снимков"),
                          subtitle: L("По распознанному тексту: «Счёт за интернет 20.15.03.png». Текст каждого нового снимка уходит в %@.", selected.title),
                          systemImage: "camera.viewfinder", isOn: $shotNames)
                ToggleRow(L("Поиск снимков по смыслу"), subtitle: L("«оплата» найдёт и «счёт», и «invoice»."),
                          systemImage: "magnifyingglass", isOn: $shotSearch)
                ToggleRow(L("Папка для неизвестных типов в «Загрузках»"), subtitle: L("Кнопка «Предложить папку» в своих правилах."),
                          systemImage: "folder.badge.questionmark", isOn: $downloads)
                ToggleRow(L("Подписи файлов в «Загрузках»"),
                          subtitle: L("Каждому новому файлу при сортировке — короткая подпись по-английски в комментарии Spotlight: «📋 Spec — notch app for AI agents», «💿 Installer — Docker Desktop». Видно в ⌘I и в колонке «Комментарии», ищется через ⌘Пробел. Имя и начало каждого нового файла уходят в %@.", selected.title),
                          systemImage: "tag", isOn: $downloadsTags)
                if downloadsTags {
                    Row(taggerTitle, systemImage: "tag.circle") {
                        HStack(spacing: DS.Space.s) {
                            if tagger.pending > 0 { ProgressView().controlSize(.small) }
                            Button(L("Подписать уже лежащие")) { tagger.tagExisting(in: DownloadsSorter.shared.folder) }
                                .buttonStyle(.graphite(.secondary, size: .compact))
                                .disabled(tagger.pending > 0)
                        }
                    }
                }
                ToggleRow(L("Объяснения в диспетчере задач"), subtitle: L("Что за процесс и можно ли его закрыть; категории списка."),
                          systemImage: "list.bullet.rectangle", isOn: $tasks)
                ToggleRow(L("Разбор очистки диска"), subtitle: L("Что безопасно удалять и почему."),
                          systemImage: "externaldrive.badge.minus", isOn: $cleanup)
                ToggleRow(L("Группы на полке"), subtitle: L("Файлы на полке группируются по смыслу. Имена файлов уходят в %@.", selected.title),
                          systemImage: "tray.full", isOn: $shelf)
                ToggleRow(L("Отчёты о встречах"), subtitle: L("Итог, решения и задачи по расшифровке созвона. После каждой записи вся расшифровка уходит в %@.", selected.title),
                          systemImage: "waveform.badge.mic", isOn: $meetings)
            }
            .disabled(!enabled)
        }
        .onAppear { if !demo { status.refresh() } }
    }

    private var selected: AIProvider { AIProvider(stored: provider) }

    private var providerBinding: Binding<AIProvider> {
        Binding(get: { AIProvider(stored: provider) }, set: { provider = $0.rawValue })
    }

    private func connection(_ provider: AIProvider) -> AIConnection {
        demo ? (provider == .codex ? .connected : .notLoggedIn) : status.state(provider)
    }

    private var taggerTitle: String {
        if tagger.pending > 0 { return L("Осталось %lld, помечено %lld", tagger.pending, tagger.tagged) }
        if tagger.tagged > 0 { return L("Помечено документов: %lld", tagger.tagged) }
        return L("Подписи документов")
    }
}

/// Строка состояния сервиса: подключено / не найдено / как войти. Для страницы «ИИ» и быстрой панели.
struct AIConnectionRow: View {
    let provider: AIProvider
    let connection: AIConnection
    var check: (() -> Void)?

    var body: some View {
        let actions = check.map { [StatusAction(title: L("Проверить"), action: $0)] } ?? []
        switch connection {
        case .unknown, .checking:
            FeatureStatusRow(tone: .neutral, label: L("%@: проверяю…", provider.title))
        case .connected:
            FeatureStatusRow(tone: .success, label: L("%@: подключено", provider.title), actions: actions)
        case .notFound:
            FeatureStatusRow(tone: .warning, label: L("%@: не найден", provider.title), detail: provider.installHint, actions: actions)
        case .notLoggedIn:
            FeatureStatusRow(tone: .warning, label: L("%@: не выполнен вход", provider.title),
                             detail: L("Войдите в Терминале: %@", provider.loginCommand),
                             actions: [StatusAction(title: L("Скопировать команду")) { Self.copy(provider.loginCommand) }] + actions)
        case .problem(let message):
            FeatureStatusRow(tone: .warning, label: "\(provider.title): \(message)", actions: actions)
        }
    }

    private static func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
}
