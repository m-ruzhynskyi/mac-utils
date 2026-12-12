import SwiftUI
import MUCore
import MUDesign
import MUL10n
import MUFeatureCatalog

/// Какую карточку каталога показать и подсветить (выбрали выключенную функцию в поиске боковой панели).
@MainActor
final class FeatureFocus: ObservableObject {
    static let shared = FeatureFocus()
    @Published var id: String?
    /// «Больше функций…» из меню 🔧: открыть каталог с курсором в поле поиска.
    @Published var wantsSearch = false
    /// Избранное меню 🔧 (звёздочка на карточке).
    @Published private(set) var favorites = StatusMenu.favorites

    func setFavorite(_ id: String, _ on: Bool) {
        StatusMenu.setFavorite(id, on)
        favorites = StatusMenu.favorites
    }
}

/// Куда ведёт «Настроить»: раздел функции; у клавиатуры Moonlight своей страницы нет — она на странице ПК.
extension FeatureDescriptor {
    var settingsSection: SettingsSection? { section ?? (id == "moonlightKeys" ? .pc : nil) }

    /// Сочетания функции (для подписи в карточке).
    var hotKeyActions: [HotKeyAction] { hotKeyIDs.compactMap(HotKeyAction.action(forHotKeyID:)) }
}

/// Открыть раздел в окне настроек (`SettingsView` слушает `openSettingsSection`).
@MainActor
func openSettingsSection(_ section: SettingsSection) {
    NotificationCenter.default.post(name: .openSettingsSection, object: section)
}

/// «Функции» (экран a макета): каталог по категориям, выключатели, разрешения, поиск.
struct FeaturesPage: View {
    enum Filter: Hashable { case all, on, off }

    /// «Больше функций…» (меню 🔧): каталог, курсор — в поле поиска.
    static func openWithSearch() {
        FeatureFocus.shared.wantsSearch = true
        SettingsWindowController.shared.show(section: .features)
    }

    @FocusState private var searchFocused: Bool

    @ObservedObject private var model = FeatureGlue.model
    @ObservedObject private var focus = FeatureFocus.shared
    @State private var query = ""
    @State private var filter = Filter.all

    private var catalog: FeatureCatalog { model.catalog }

    private func shown(_ feature: FeatureDescriptor) -> Bool {
        switch filter {
        case .on where !model.isOn(feature.id), .off where model.isOn(feature.id): return false
        default: break
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        let own = MUL10n.everyLanguage {
            [feature.title, feature.summary, feature.keywords, feature.category.title].joined(separator: " ")
        }
        return FeatureSearch.matches(own + " " + (feature.section.map(\.searchText) ?? ""), query: query)
    }

    var body: some View {
        let total = catalog.features.count
        let on = model.enabled.count
        ScrollViewReader { proxy in
            SettingsPage(.features) {
                HStack(spacing: DS.Space.m) {
                    TextField(L("Найти функцию"), text: $query)
                        .textFieldStyle(.graphite)
                        .focused($searchFocused)
                        .frame(maxWidth: 280)
                    Segmented(selection: $filter, options: [(.all, L("Все %lld", total)), (.on, L("Включённые %lld", on)),
                                                            (.off, L("Выключенные %lld", total - on))])
                }
                let groups = SettingsGroup.allCases.compactMap { group -> (SettingsGroup, [FeatureDescriptor])? in
                    let all = catalog.features.filter { $0.category == group }
                    let list = all.filter(shown)
                    return list.isEmpty ? nil : (group, list)
                }
                if groups.isEmpty {
                    EmptyState(L("Ничего не найдено"), systemImage: "magnifyingglass", compact: true)
                }
                ForEach(groups, id: \.0) { group, list in
                    let all = catalog.features.filter { $0.category == group }
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            GroupLabel(group.title)
                            Text(L("%lld из %lld включено", all.filter { model.isOn($0.id) }.count, all.count))
                                .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Space.m, alignment: .top),
                                            GridItem(.flexible(), spacing: DS.Space.m, alignment: .top)],
                                  alignment: .leading, spacing: DS.Space.m) {
                            ForEach(list) { feature in
                                FeatureCard(feature: feature, on: model.isOn(feature.id), highlighted: focus.id == feature.id,
                                            sectionVisible: feature.settingsSection.map(catalog.isVisible) ?? false,
                                            favorite: StatusMenu.featuresInMenu.contains(feature.id)
                                                ? focus.favorites.contains(feature.id) : nil,
                                            setFavorite: { focus.setFavorite(feature.id, $0) }) {
                                    if $0 { FeatureGlue.enable(feature.id) } else { model.setOn(feature.id, false) }
                                }
                                .id(feature.id)
                            }
                        }
                    }
                }
            }
            .onAppear { scroll(proxy); focusSearch() }
            .onChange(of: focus.id) { _, _ in scroll(proxy) }
            .onChange(of: focus.wantsSearch) { _, _ in focusSearch() }
        }
    }

    private func focusSearch() {
        guard focus.wantsSearch else { return }
        focus.wantsSearch = false
        filter = .all
        query = ""
        DispatchQueue.main.async { searchFocused = true }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = focus.id else { return }
        filter = .all
        query = ""
        DispatchQueue.main.async { withAnimation(DS.Motion.quick) { proxy.scrollTo(id, anchor: .center) } }
    }
}

/// Карточка функции: значок, название, что делает; включённая — выключатель, сочетание и «Настроить»;
/// выключенная — какие разрешения попросит macOS и «Включить».
struct FeatureCard: View {
    let feature: FeatureDescriptor
    let on: Bool
    var highlighted = false
    var sectionVisible = false
    /// Звёздочка «В избранное меню 🔧»: `nil` — у функции нет пункта в меню (или она выключена).
    var favorite: Bool? = nil
    var setFavorite: (Bool) -> Void = { _ in }
    let setOn: (Bool) -> Void

    private var worksWith: String {
        feature.worksWith.compactMap { FeatureGlue.catalog.feature($0)?.title }.joined(separator: ", ")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                RowTile(systemImage: feature.symbol, kind: on ? .accent : .neutral)
                Text(feature.title)
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(.dsText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.xs)
                if on {
                    Toggle(feature.title, isOn: Binding(get: { on }, set: setOn))
                        .toggleStyle(.graphite)
                        .labelsHidden()
                }
            }
            Text(feature.summary)
                .font(DS.Font.rowSub)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: DS.Space.xs, lineSpacing: DS.Space.xs) {
                if on {
                    if let action = feature.hotKeyActions.first {
                        Keycap(resolving: { HotKeyRegistry.combo(for: action).keys }, compact: true)
                    }
                } else if feature.permissions.isEmpty {
                    Text(L("Без разрешений")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                } else {
                    Text(L("Попросит:")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    ForEach(feature.permissions, id: \.self) { Pill(.warning, $0.title) }
                }
                if !worksWith.isEmpty { Pill(.info, L("Работает с: %@", worksWith)) }
            }
            HStack {
                if on, let favorite {
                    Button { setFavorite(!favorite) } label: {
                        Label(favorite ? L("В избранном меню") : L("В избранное меню"), systemImage: favorite ? "star.fill" : "star")
                    }
                    .buttonStyle(.graphite(.ghost, size: .compact))
                    .help(L("«★ Избранное» — вверху меню значка 🔧 (правая кнопка)"))
                }
                Spacer()
                if on {
                    if sectionVisible, let section = feature.settingsSection {
                        Button(L("Настроить")) { openSettingsSection(section) }
                            .buttonStyle(.graphite(.ghost, size: .compact))
                    }
                } else {
                    Button(FeatureGlue.missingPermissions(feature.id).isEmpty ? L("Включить") : L("Включить и разрешить")) { setOn(true) }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(on ? Color.dsPanel : Color.clear, in: shape)
        .overlay {
            if highlighted {
                shape.strokeBorder(Color.dsAccLine, lineWidth: 2)
            } else if on {
                shape.strokeBorder(Color.dsLine, lineWidth: 1)
            } else {
                shape.strokeBorder(Color.dsLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(feature.title)
        .accessibilityValue(on ? L("Включена") : L("Выключена"))
    }
}

/// Раздел выключенной функции (открыли ссылкой или из поиска): что делает, что попросит, «Включить».
struct FeatureOffPage: View {
    let feature: FeatureDescriptor
    let section: SettingsSection

    var body: some View {
        SettingsPage(section, subtitle: feature.summary) {
            Banner(.info, title: L("Функция выключена"),
                   message: L("Её нет в меню, поиске и сочетаниях, она не просит разрешений и ничего не делает в фоне. Разрешения macOS спросит, когда включите.")) {
                Button(FeatureGlue.missingPermissions(feature.id).isEmpty ? L("Включить") : L("Включить и разрешить")) {
                    FeatureGlue.enable(feature.id)
                }
                .buttonStyle(.graphite(.primary, size: .compact))
            }
            if !feature.permissions.isEmpty {
                GroupLabel(L("При включении macOS попросит"))
                ListCard {
                    ForEach(feature.permissions, id: \.self) { permission in
                        Row(permission.title, systemImage: permission.symbol)
                    }
                }
            }
            Footnote(L("Все функции — в разделе «Функции»."))
        }
    }
}

extension FeaturePermission {
    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic"
        case .camera: return "camera"
        case .fullDiskAccess: return "externaldrive"
        case .automation: return "gearshape.2"
        }
    }
}
