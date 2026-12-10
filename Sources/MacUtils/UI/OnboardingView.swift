import SwiftUI
import MUCore
import MUDesign
import MUFeatureCatalog
import MUL10n
import MUScreenshot

/// Первый запуск (экран b концепта каталога «Функции»): слева — знак, приветствие и прогресс, справа — шаг.
/// Шаги: «Язык» (пока выбор языка не скрыт, `.audit/lang-1210`) → «Что вам нужно?» (наборы, сочетаются) → разрешения,
/// только для выбранного. Больше никаких «трёх разрешений
/// сразу»: остальное macOS спросит, когда человек включит функцию. Показывается в окне настроек (`SettingsRootView`).
/// Выбор пишется в настройки на «Продолжить» и «Выбрать самому…» (`FeatureCatalog.applyPresets`); до этого на чистой
/// установке включён рекомендуемый набор (`FeatureGlue.prepare`).
struct OnboardingView: View {
    /// Закончить и открыть раздел (`.general` после разрешений, `.features` после «Выбрать самому…»).
    var onFinish: (SettingsSection) -> Void

    @State private var step: OnboardingContent.Step
    @State private var selected = Set(FeatureList.presets.filter(\.recommended).map(\.id))
    /// Разрешения шага 2 — запомнены при переходе: выданное остаётся в списке с отметкой, а не пропадает.
    @State private var asked: [FeaturePermission] = []
    @ObservedObject private var permissions = PermissionsModel.shared
    /// Шаг «Язык»: нажатая карточка сразу переводит экран (`preview`), выбор сохраняется на «Продолжить».
    @ObservedObject private var language = LanguageModel.shared
    private let steps: [OnboardingContent.Step]

    init(onFinish: @escaping (SettingsSection) -> Void) {
        self.onFinish = onFinish
        let steps = OnboardingContent.Step.steps(languages: LanguageModel.shared.isActive)
        self.steps = steps
        _step = State(initialValue: steps[0])
    }

    private var chosen: Set<String> { OnboardingPlan.features(FeatureList.presets, selected: selected) }

    var body: some View {
        OnboardingContent(
            step: step,
            steps: steps,
            language: language.current,
            systemLanguage: AppLanguage.system(),
            presets: FeatureList.presets,
            selected: selected,
            missing: step == .presets ? OnboardingPlan.missing(chosen, isGranted: FeatureGlue.isGranted) : asked,
            accessibility: permissions.accessibility ? .granted : .needed,
            screenRecording: permissions.screenRecording ? .granted : .needed,
            microphone: permissions.microphone == .granted ? .granted : permissions.microphone == .denied ? .denied : .needed,
            toggle: { id in if selected.contains(id) { selected.remove(id) } else { selected.insert(id) } },
            chooseLanguage: { language.preview($0) },
            openAccessibility: {
                Permissions.requestAccessibility()
                Permissions.open(.accessibility)
            },
            openScreenRecording: {
                Permissions.requestScreenRecording()
                Permissions.open(.screenRecording)
            },
            openMicrophone: { if permissions.microphone == .notAsked { Permissions.requestMicrophone() } else { Permissions.open(.microphone) } },
            chooseYourself: {
                FeatureGlue.catalog.applyPresets(chosen)
                onFinish(.features)
            },
            back: { step = .presets },
            next: {
                switch step {
                case .language:
                    language.choose(language.current)
                    step = .presets
                case .presets:
                    FeatureGlue.catalog.applyPresets(chosen)
                    asked = OnboardingPlan.missing(chosen, isGranted: FeatureGlue.isGranted)
                    step = .permissions
                case .permissions:
                    onFinish(.general)
                }
            }
        )
        .onAppear { permissions.refresh() }
    }
}

/// Счёт первого запуска (без интерфейса — для тестов).
enum OnboardingPlan {
    /// Функции выбранных наборов.
    static func features(_ presets: [FeaturePreset], selected: Set<String>) -> Set<String> {
        Set(presets.filter { selected.contains($0.id) }.flatMap(\.featureIDs))
    }

    /// Разрешения, которые macOS спросит у выбранного (без уже выданных и без тех, что спрашиваются при первом использовании).
    static func missing(_ features: Set<String>, catalog: FeatureCatalog = FeatureGlue.catalog,
                        isGranted: (FeaturePermission) -> Bool) -> [FeaturePermission] {
        catalog.permissions(of: features).filter { PermissionAccess.askable.contains($0) && !isGranted($0) }
    }

    /// «Будет включено 4 функции · macOS спросит 1 разрешение: Универсальный доступ».
    static func summary(features: Int, missing: [FeaturePermission]) -> String {
        let count = L("Будет включено %lld функций", features)
        guard features > 0 else { return L("Ничего не выбрано — функции можно включить в каталоге") }
        guard !missing.isEmpty else { return count + " · " + L("разрешения не нужны") }
        return count + " · " + L("macOS спросит %lld разрешений: %@", missing.count, missing.map(\.title).joined(separator: ", "))
    }
}

/// Вид первого запуска на готовых значениях (без моделей разрешений) — для снимков интерфейса.
struct OnboardingContent: View {
    enum Step: Int, CaseIterable {
        case language, presets, permissions

        /// Видимые шаги: «Язык» — только когда выбор языка не скрыт.
        static func steps(languages: Bool) -> [Step] { languages ? allCases : [.presets, .permissions] }

        var label: String {
            switch self {
            case .language: return L("Язык").uppercased()
            case .presets: return L("Ваши функции").uppercased()
            case .permissions: return L("Разрешения").uppercased()
            }
        }
    }

    var step: Step
    var steps: [Step] = Step.steps(languages: false)
    /// Шаг «Язык»: выбранный язык (экран уже на нём) и язык системы (метка «Как в системе»).
    var language: AppLanguage = .ru
    var systemLanguage: AppLanguage = .ru
    var presets: [FeaturePreset] = FeatureList.presets
    var selected: Set<String> = Set(FeatureList.presets.filter(\.recommended).map(\.id))
    var missing: [FeaturePermission] = []
    var accessibility: PermissionState
    var screenRecording: PermissionState
    var microphone: PermissionState
    var toggle: (String) -> Void = { _ in }
    var chooseLanguage: (AppLanguage) -> Void = { _ in }
    var openAccessibility: () -> Void = {}
    var openScreenRecording: () -> Void = {}
    var openMicrophone: () -> Void = {}
    var chooseYourself: () -> Void = {}
    var back: () -> Void = {}
    var next: () -> Void = {}

    private var chosen: Set<String> { OnboardingPlan.features(presets, selected: selected) }
    private var stepIndex: Int { steps.firstIndex(of: step) ?? 0 }

    var body: some View {
        HStack(spacing: 0) {
            welcomeColumn
                .frame(width: 280)
                .frame(maxHeight: .infinity)
                .background(Color.dsSide)
                .overlay(alignment: .trailing) { Rectangle().fill(Color.dsLine).frame(width: 1).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 14) {
                Text(step.label)
                    .font(DS.Font.manrope(12, .bold, relativeTo: .caption))
                    .tracking(DS.Font.tracking(0.1, size: 12))
                    .foregroundStyle(.dsAccText)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 36)
                // Наборы не помещаются в наименьшее окно настроек — прокрутка; кнопки всегда видны.
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { stepContent }
                        .padding(.horizontal, 36)
                        .padding(.bottom, DS.Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                navigation
                    .padding(.horizontal, 36)
                    .padding(.top, DS.Space.s)
                    .overlay(alignment: .top) { Rectangle().fill(Color.dsLine).frame(height: 1).accessibilityHidden(true) }
            }
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.dsBg)
    }

    // MARK: Левая колонка

    private var welcomeColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            let tile = RoundedRectangle(cornerRadius: 20, style: .continuous)
            AppMark(size: 38, color: .dsAccLine)
                .frame(width: 72, height: 72)
                .background(Color.dsPanel, in: tile)
                .overlay(tile.strokeBorder(Color.dsLine, lineWidth: 1))
            Text(L("Добро пожаловать в Mac Utils"))
                .font(DS.Font.welcomeTitle)
                .tracking(DS.Font.tracking(-0.03, size: 30))
                .foregroundStyle(.dsText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(step == .language ? L("Сначала — язык. Потом выберем функции и разрешения: только то, что вам нужно.") :
                    L("Включим только нужное. Остальное найдёте в любой момент: Параметры → «Функции» или поиск. Ничего не уходит в сеть: OCR и подсказки считаются на вашем Mac."))
                .font(DS.Font.body)
                .lineSpacing(4)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.element) { index, _ in
                    Capsule().fill(index <= stepIndex ? Color.dsAccLine : Color.dsOff).frame(width: 28, height: 5)
                }
            }
            .accessibilityHidden(true)
            Text(L("Шаг %lld из %lld", stepIndex + 1, steps.count))
                .font(DS.Font.rowSub)
                .foregroundStyle(.dsMute)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Шаги

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .language:
            VStack(alignment: .leading, spacing: 4) {
                Text(L("На каком языке говорить?"))
                    .font(DS.Font.manrope(24, .heavy, relativeTo: .title))
                    .tracking(DS.Font.tracking(-0.02, size: 24))
                    .foregroundStyle(.dsText)
                Text(L("Меню, Параметры и все окна Mac Utils будут на этом языке."))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LanguageCards(style: .cards, selection: language, system: systemLanguage, select: chooseLanguage)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(.dsMute).accessibilityHidden(true)
                Text(L("Поменять можно в любой момент: Параметры → Общие → «Язык интерфейса»."))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.dsField, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .presets:
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Что вам нужно?"))
                    .font(DS.Font.manrope(24, .heavy, relativeTo: .title))
                    .tracking(DS.Font.tracking(-0.02, size: 24))
                    .foregroundStyle(.dsText)
                Text(L("Наборы сочетаются. Личное (ПК, Moonlight, свет, скрытый экран, подсказчик) — только в каталоге."))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                ForEach(presets) { preset in
                    PresetCard(preset: preset, selected: selected.contains(preset.id)) { toggle(preset.id) }
                }
            }
            Button(action: chooseYourself) {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "square.grid.2x2").foregroundStyle(.dsMute).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Выбрать самому")).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                        Text(L("Весь каталог: %lld функций по категориям. Отмеченные наборы включатся, остальное — на ваш выбор.",
                               FeatureGlue.catalog.features.count))
                            .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    }
                    Spacer()
                    Text(L("Открыть каталог ›")).font(DS.Font.rowSub.weight(.semibold)).foregroundStyle(.dsAccText)
                }
                .padding(12)
                .contentShape(Rectangle())
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.dsLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            .buttonStyle(.plain)
        case .permissions:
            Text(missing.isEmpty ? L("Выбранному разрешения не нужны.") :
                    L("Только для выбранного. Остальные macOS спросит, когда вы включите функцию, которой они нужны."))
                .font(DS.Font.body)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 14) {
                if missing.contains(.accessibility) {
                    PermissionCard(title: PermissionKind.accessibility.title, purpose: purpose(.accessibility),
                                   state: accessibility, action: openAccessibility)
                }
                if missing.contains(.screenRecording) {
                    PermissionCard(title: PermissionKind.screenRecording.title, purpose: purpose(.screenRecording),
                                   state: screenRecording, action: openScreenRecording)
                }
                if missing.contains(.microphone) {
                    PermissionCard(title: PermissionKind.microphone.title, purpose: purpose(.microphone),
                                   state: microphone, actionTitle: L("Разрешить"), action: openMicrophone)
                }
            }
        }
    }

    /// «Для: Окна, Раскладка».
    private func purpose(_ permission: FeaturePermission) -> String {
        let names = FeatureGlue.catalog.features
            .filter { chosen.contains($0.id) && $0.permissions.contains(permission) }
            .map(\.title)
        return L("Для: %@", names.joined(separator: ", "))
    }

    private var navigation: some View {
        HStack(spacing: DS.Space.m) {
            if step == .presets {
                Text(OnboardingPlan.summary(features: chosen.count, missing: missing))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
                    .fixedSize(horizontal: false, vertical: true)
            } else if step == .language {
                Text(L("Язык меняется сразу — без перезапуска."))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
            } else {
                Button(L("Назад"), action: back).buttonStyle(.graphite(.ghost))
            }
            Spacer()
            Button(step == .permissions ? L("Открыть настройки") : L("Продолжить"), action: next)
                .buttonStyle(.graphite(.primary, size: .large))
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// Набор первого запуска: галочка, название, функции чипами, что спросит macOS.
private struct PresetCard: View {
    let preset: FeaturePreset
    let selected: Bool
    let toggle: () -> Void

    private var features: [FeatureDescriptor] { preset.featureIDs.compactMap { FeatureGlue.catalog.feature($0) } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 17))
                        .foregroundStyle(selected ? Color.dsAccLine : Color.dsOff)
                        .accessibilityHidden(true)
                    Text(preset.title).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1).fixedSize().layoutPriority(1)
                    Spacer(minLength: 4)
                    if preset.recommended { Pill(.success, L("Рекомендуем")) }
                }
                FlowLayout(spacing: 5, lineSpacing: 5) {
                    ForEach(features) { feature in
                        Text(feature.title)
                            .font(DS.Font.manrope(11.5, .bold, relativeTo: .caption))
                            .foregroundStyle(.dsText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.dsField, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.dsLine, lineWidth: 1))
                    }
                }
                Text(asks).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
            }
            .padding(selected ? 13 : 14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color.dsPanel, in: shape)
            .overlay(shape.strokeBorder(selected ? Color.dsAccLine : Color.dsLine, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title)
        .accessibilityValue(selected ? L("Выбран") : L("Не выбран"))
        .accessibilityAddTraits(.isButton)
    }

    private var asks: String {
        let permissions = FeatureGlue.catalog.permissions(of: preset.featureIDs)
        return permissions.isEmpty ? L("Без разрешений") : L("Спросит: %@", permissions.map(\.title).joined(separator: ", "))
    }
}
