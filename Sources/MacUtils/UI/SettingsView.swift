import AppKit
import ServiceManagement
import SwiftUI
import MUDesign
import MUFocus
import MUMusic
import MUDownloadsSorter
import MUScreenShare
import MUCopilot
import MUHiddenScreen
import MUScreenshot
import MUTextEditor
import MUFeatureCatalog

// MARK: - Модель разрешений

enum SettingsSearch {
    /// Каждое слово запроса должно встречаться в тексте (без учёта регистра, ё = е).
    static func matches(_ text: String, query: String) -> Bool {
        let words = normalize(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = normalize(text)
        return words.allSatisfy { haystack.contains($0) }
    }

    static func filter(_ sections: [SettingsSection], query: String) -> [SettingsSection] {
        sections.filter { matches($0.searchText, query: query) }
    }

    /// Порядок показа в боковой панели: по группам (`SettingsGroup.sections`), а не по `allCases`.
    static func displayOrder(_ sections: [SettingsSection]) -> [SettingsSection] {
        SettingsGroup.allCases.flatMap(\.sections).filter(sections.contains)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")  // l10n: data — нормализация поиска
    }

    /// Поиск с каталогом «Функции»: разделы включённых функций и общие разделы, ниже — выключенные функции.
    @MainActor
    static func results(_ query: String, catalog: FeatureCatalog = FeatureGlue.catalog) -> FeatureSearch.Result {
        FeatureSearch.search(query, catalog: catalog, order: SettingsGroup.allCases.flatMap(\.sections), sectionText: \.searchText)
    }

    /// Разделы боковой панели без поиска: только видимые (общие и включённых функций); выбранный — всегда, даже если
    /// его функцию только что выключили (страница не пропадает из-под курсора).
    static func visibleGroups(visible: (SettingsSection) -> Bool, selection: SettingsSection) -> [(SettingsGroup, [SettingsSection])] {
        SettingsGroup.allCases.compactMap { group in
            let list = group.sections.filter { visible($0) || $0 == selection }
            return list.isEmpty ? nil : (group, list)
        }
    }
}

/// Окно настроек Graphite (`.audit/design-spec-v2.md` §3): боковая панель 250 pt на `side` с группами и поиском,
/// справа — страница раздела на `bg`. Без `NavigationSplitView`: ширина и вид боковой панели под полным контролем.
struct SettingsView: View {
    @State private var selection: SettingsSection
    @State private var query = ""

    /// `query` — для снимков интерфейса (поиск в боковой панели).
    init(selection: SettingsSection = .general, query: String = "") {
        _selection = State(initialValue: selection)
        _query = State(initialValue: query)
    }

    var body: some View {
        HStack(spacing: 0) {
            // Смена языка пересоздаёт боковую панель и страницу (строки заново); раздел и поиск остаются.
            SettingsSidebar(selection: $selection, query: $query)
                .followsAppLanguage()
                .frame(width: DS.Size.sidebar)
            Rectangle().fill(Color.dsLine).frame(width: 1).accessibilityHidden(true)
            SettingsSectionPage(section: selection)
                .followsAppLanguage()
                // Страницы, ещё не переведённые на Graphite (Form), — на общем фоне `bg`.
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.dsBg)
        }
        .background(Color.dsBg)
        // Системные контролы прежних страниц — в акценте Graphite (`accText`: текст кнопок ≥ 4,5:1 в обеих темах).
        .tint(.dsAccText)
        .onChange(of: query) { _, newValue in
            // Единственный найденный раздел сразу открывается (если выключенных функций в выдаче нет).
            let now = SettingsSearch.results(newValue)
            if now.sections.count == 1, now.available.isEmpty { selection = now.sections[0] }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsSection)) { note in
            if let section = note.object as? SettingsSection { selection = section }
        }
    }
}

/// Боковая панель: поиск, группы капсом, разделы (значок + название). Выбранный — фон `field` и цвет `accText`.
/// ↑ ↓ с клавиатуры переходят по разделам.
struct SettingsSidebar: View {
    @Binding var selection: SettingsSection
    @Binding var query: String

    @FocusState private var listFocused: Bool
    /// Включили или выключили функцию — разделы пересчитываются.
    @ObservedObject private var features = FeatureGlue.model

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var results: FeatureSearch.Result { SettingsSearch.results(query) }
    private var groups: [(SettingsGroup, [SettingsSection])] {
        SettingsSearch.visibleGroups(visible: FeatureGlue.isVisible, selection: selection)
    }
    private var order: [SettingsSection] { searching ? results.sections : groups.flatMap(\.1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarSearchField(text: $query)
                .padding(.horizontal, DS.Space.s)
                .padding(.top, DS.Size.titlebar)
                .padding(.bottom, DS.Space.s)
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    if searching {
                        let results = self.results
                        if results.isEmpty {
                            EmptyState(L("Ничего не найдено"), systemImage: "magnifyingglass", compact: true)
                        }
                        ForEach(results.sections) { row($0, showsGroup: true) }
                        if !results.available.isEmpty {
                            groupLabel(L("Можно включить"), first: results.sections.isEmpty)
                            ForEach(results.available, id: \.self) { id in
                                if let feature = FeatureGlue.catalog.feature(id) { availableRow(feature) }
                            }
                        }
                    } else {
                        ForEach(Array(groups.enumerated()), id: \.element.0) { index, item in
                            groupLabel(item.0.title, first: index == 0)
                            ForEach(item.1) { row($0) }
                        }
                    }
                }
                .padding(.horizontal, DS.Space.s)
                .padding(.bottom, DS.Space.l)
            }
            .scrollIndicators(.never)
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onMoveCommand(perform: move)
            // Выбранный раздел всегда на виду (в том числе когда его открыли из панели или поиска).
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, new in
                withAnimation(DS.Motion.quick) { proxy.scrollTo(new, anchor: .center) }
            }
            }
        }
        .background(Color.dsSide)
    }

    private func groupLabel(_ title: String, first: Bool) -> some View {
        Text(title.uppercased())
            .font(DS.Font.groupLabel)
            .tracking(DS.Font.tracking(0.12, size: 11))
            .foregroundStyle(.dsMute)
            .padding(.top, first ? DS.Space.xs : 14)
            .padding(.bottom, DS.Space.xs)
            .padding(.horizontal, 10)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }

    /// Выключенная функция в поиске: клик — её карточка в «Функциях», «Включить» — включить и открыть раздел.
    private func availableRow(_ feature: FeatureDescriptor) -> some View {
        SidebarAvailableRow(feature: feature) {
            FeatureFocus.shared.id = feature.id
            selection = .features
        } enable: {
            // Включили из поиска — плашка с «Отменить».
            FeatureGlue.enableFromSearch(feature.id)
            query = ""
            if let section = feature.settingsSection, FeatureGlue.isVisible(section) {
                selection = section
            } else {
                FeatureFocus.shared.id = feature.id
                selection = .features
            }
        }
    }

    private func row(_ section: SettingsSection, showsGroup: Bool = false) -> some View {
        SettingsSidebarRow(section: section, selected: section == selection, showsGroup: showsGroup) {
            selection = section
        }
        .id(section)
    }

    private func move(_ direction: MoveCommandDirection) {
        guard let index = order.firstIndex(of: selection) else {
            if let first = order.first { selection = first }
            return
        }
        switch direction {
        case .up where index > 0: selection = order[index - 1]
        case .down where index < order.count - 1: selection = order[index + 1]
        default: break
        }
    }
}

/// Строка боковой панели: значок 18 + название 14/600; невыбранная — `mute`, выбранная — фон `field` и `accText`.
struct SettingsSidebarRow: View {
    let section: SettingsSection
    let selected: Bool
    var showsGroup = false
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    /// Выделение: в тёмной теме — `field` (как в концепте); в светлой `field` на `side` не виден (≈1,01:1),
    /// поэтому — `panel` с обводкой `line`.
    private var selectedFill: Color { scheme == .light ? .dsPanel : .dsField }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: section.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: DS.Size.rowIcon)
                Text(section.title)
                    .font(DS.Font.bodyStrong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                Spacer(minLength: DS.Space.xs)
                if showsGroup {
                    Text(section.group.title).font(DS.Font.caption).foregroundStyle(.dsMute).lineLimit(1)
                }
            }
            .foregroundStyle(selected ? Color.dsAccText : Color.dsMute)
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? selectedFill : (hovered ? selectedFill.opacity(0.6) : .clear), in: shape)
            .overlay { if selected && scheme == .light { shape.strokeBorder(Color.dsLine, lineWidth: 1) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(section.title)
        .accessibilityLabel(section.title)
        .accessibilityHint(showsGroup ? section.group.title : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Строка выключенной функции в поиске боковой панели: пунктирный значок, название, «Включить».
struct SidebarAvailableRow: View {
    let feature: FeatureDescriptor
    let open: () -> Void
    let enable: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        HStack(spacing: DS.Space.s) {
            Button(action: open) {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: feature.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: DS.Size.rowIcon)
                    Text(feature.title)
                        .font(DS.Font.bodyStrong)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Что делает «%@»", feature.title))
            Button(L("Включить"), action: enable)
                .buttonStyle(.plain)
                .font(DS.Font.caption)
                .foregroundStyle(.dsAccText)
                .accessibilityLabel(L("Включить «%@»", feature.title))
        }
        .foregroundStyle(.dsMute)
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(hovered ? Color.dsField.opacity(0.6) : .clear, in: shape)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("%@, выключена", feature.title))
    }
}

/// Поле поиска боковой панели: `field`, радиус 10, лупа; фокус — рамка `accLine`.
struct SidebarSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(.dsMute)
                .accessibilityHidden(true)
            TextField(L("Поиск настроек"), text: $text)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .foregroundStyle(.dsText)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.dsMute)
                    .help(L("Очистить поиск"))
                    .accessibilityLabel(L("Очистить поиск"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.dsField, in: shape)
        .overlay(shape.strokeBorder(focused ? Color.dsAccLine : Color.dsLine, lineWidth: focused ? DS.State.focusRing : 1))
    }
}

/// Страница раздела: в окне настроек и вкладкой в панели 🔧.
struct SettingsSectionPage: View {
    let section: SettingsSection
    var compact = false
    @ObservedObject private var features = FeatureGlue.model
    /// Снимки интерфейса: страницы с сетью показывают демо-состояние (`ScreenSharePage(demo:)`).
    @Environment(\.uiDemo) private var demo

    var body: some View {
        if !compact, let feature = FeatureGlue.catalog.feature(for: section), !FeatureGlue.isOn(feature.id) {
            // Выключенная функция: вместо её страницы — что делает и «Включить» (каталог «Функции»).
            FeatureOffPage(feature: feature, section: section)
        } else {
            page
        }
    }

    @ViewBuilder private var page: some View {
        switch section {
            case .general: GeneralPage()
            case .features: FeaturesPage()
            case .hotKeys: HotKeysPage()
            case .exclusions: ExclusionsPage()
            case .panel: PanelSettingsPage()
            case .music: NowPlayingView(compact: compact).navigationTitle(L("Музыка"))
            case .share: ScreenSharePage(compact: compact, demo: demo)
            case .textInput: TextInputPage()
            case .focus: FocusPage()
            case .cutPaste: CutPastePage()
            case .winKeys: WinKeysPage()
            case .copilot: CopilotPage()
            case .hiddenScreen: HiddenScreenPage()
            case .smoothScroll: SmoothScrollPage()
            case .switcher: SwitcherPage()
            case .screenshot: ScreenshotPage()
            case .windows: WindowsPage()
            case .volume: VolumePage()
            case .layout: LayoutPage()
            case .shelf: ShelfPage()
            case .cheatSheet: CheatSheetPage()
            case .downloads: DownloadsPage()
            case .qr: QRPage()
            case .annotate: AnnotatePage()
            case .wellbeing: WellbeingPage()
            case .meetings: MeetingsPage()
            case .gaze: GazePage()
            case .ai: AIPage()
            case .uninstaller: UninstallerPage(compact: compact)
            case .monitor: SystemMonitorView(model: .shared, compact: compact).navigationTitle(L("Монитор системы"))
            case .tasks: TaskManagerView(model: .shared, compact: compact).navigationTitle(L("Диспетчер задач"))
            case .cleanup: DiskCleanupView(model: .shared, compact: compact).navigationTitle(L("Очистка диска"))
            case .shots: ScreenshotLibraryView(library: .shared, compact: compact).navigationTitle(L("Мои снимки"))
            case .textEditor: TextEditorPage()
            case .videoPlayer: VideoPlayerPage()
            case .pc: PCPage()
            case .homeLight: PowerPage()
            case .winter: WinterPage()
            case .remote:
                // Вкладка панели — список компьютеров, окно настроек — параметры (m15).
                if compact { RemoteConnectionsPanel() } else { RemoteSettingsPage() }
        }
    }
}

// MARK: - Демо для снимков

private struct UIDemoKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Снимки интерфейса (`UISnapshotTests`): без сети и личных данных. В приложении всегда false.
    var uiDemo: Bool {
        get { self[UIDemoKey.self] }
        set { self[UIDemoKey.self] = newValue }
    }
}
