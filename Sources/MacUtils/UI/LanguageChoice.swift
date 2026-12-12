import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUL10n

/// Выбор языка (макет `.audit/lang-1210/mockup.html`): название и фраза-пример на самом языке, отмечен язык системы.
/// Карточки — шаг «Язык» вводных шагов; строки — окно для обновившихся.
struct LanguageCards: View {
    enum Style { case cards, rows }

    var style: Style
    var selection: AppLanguage
    var system: AppLanguage?
    var select: (AppLanguage) -> Void

    var body: some View {
        switch style {
        case .cards:
            HStack(alignment: .top, spacing: 14) {
                ForEach(AppLanguage.allCases) { language in option(language) }
            }
        case .rows:
            VStack(spacing: 8) {
                ForEach(AppLanguage.allCases) { language in option(language) }
            }
        }
    }

    private func option(_ language: AppLanguage) -> some View {
        let on = language == selection
        let shape = RoundedRectangle(cornerRadius: style == .cards ? 14 : 12, style: .continuous)
        return Button { select(language) } label: {
            Group {
                if style == .cards { card(language, on: on) } else { row(language, on: on) }
            }
            .background(Color.dsPanel, in: shape)
            .overlay(shape.strokeBorder(on ? Color.dsAccLine : Color.dsLine, lineWidth: on ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(language.nativeName)
        .accessibilityValue(on ? L("Выбран") : L("Не выбран"))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func card(_ language: AppLanguage, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Radio(on: on)
                Text(language.nativeName)
                    .font(DS.Font.manrope(19, .heavy, relativeTo: .title3))
                    .foregroundStyle(.dsText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(language.code.uppercased())
                    .font(DS.Font.manrope(11, .heavy, relativeTo: .caption))
                    .foregroundStyle(.dsMute)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
                    .accessibilityHidden(true)
            }
            Text(language.sample)
                .font(DS.Font.rowSub)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if language == system { Pill(.success, L("Как в системе")) }
        }
        .padding(on ? 15 : 16)
        .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
    }

    private func row(_ language: AppLanguage, on: Bool) -> some View {
        HStack(spacing: 12) {
            Radio(on: on)
            Text(language.nativeName)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(.dsText)
                .frame(minWidth: 110, alignment: .leading)
            Text(language.sample)
                .font(DS.Font.rowSub)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if language == system { Pill(.success, L("Как в системе")) }
        }
        .padding(.horizontal, on ? 13 : 14)
        .padding(.vertical, on ? 11 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Кружок выбора: выбранный — лайм с тёмной точкой.
private struct Radio: View {
    var on: Bool

    var body: some View {
        ZStack {
            Circle().fill(on ? Color.dsAcc : .clear)
            Circle().strokeBorder(on ? Color.dsAccLine : Color.dsOff, lineWidth: 2)
            if on { Circle().fill(Color.dsAccInk).frame(width: 8, height: 8) }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

/// Параметры → Общие → «Язык интерфейса» (макет `.audit/lang-1210/mockup.html`, экран c): меню, Параметры и окна —
/// сразу; тексты macOS — после перезапуска, плашка с кнопкой.
struct LanguageSettingsSection: View {
    @ObservedObject var model: LanguageModel

    var body: some View {
        ListCard {
            Row(L("Язык интерфейса"), subtitle: L("Меню, Параметры и окна Mac Utils — сразу"), systemImage: "globe") {
                Segmented(selection: Binding(get: { model.current }, set: { model.choose($0, fromSettings: true) }),
                          options: AppLanguage.allCases.map { ($0, $0.nativeName) })
            }
        }
        if model.restartSuggested {
            Banner(.info, title: L("Тексты macOS (разрешения, «Команды», выбор файла) поменяются после перезапуска.")) {
                Button(L("Позже")) { model.restartSuggested = false }.buttonStyle(.graphite(.ghost, size: .compact))
                Button(L("Перезапустить")) { LanguageGlue.restart() }.buttonStyle(.graphite(.primary, size: .compact))
            }
        }
        Footnote(L("Язык можно выбрать и в «Системных настройках → Язык и регион → Программы»."))
    }
}

/// Окно для обновившихся, которые ещё не выбирали язык: один раз, до «Что нового». До «Продолжить» всё по-русски.
struct LanguageChoiceView: View {
    /// Основной язык системы, если он из наших (подпись «Как в системе»).
    var system: AppLanguage?
    @State var selection: AppLanguage
    var keep: () -> Void
    var proceed: (AppLanguage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MAC UTILS")
                .font(DS.Font.manrope(12, .bold, relativeTo: .caption))
                .tracking(DS.Font.tracking(0.1, size: 12))
                .foregroundStyle(.dsAccText)
            Text(L("Mac Utils теперь на трёх языках"))
                .font(DS.Font.manrope(22, .heavy, relativeTo: .title))
                .tracking(DS.Font.tracking(-0.02, size: 22))
                .foregroundStyle(.dsText)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            Text(L("Выберите язык интерфейса. Пока не нажмёте «Продолжить», всё остаётся как было."))
                .font(DS.Font.rowSub)
                .foregroundStyle(.dsMute)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            LanguageCards(style: .rows, selection: selection, system: system) { selection = $0 }
                .padding(.top, 18)
            HStack(spacing: DS.Space.m) {
                Spacer()
                Button(L("Оставить русский"), action: keep).buttonStyle(.graphite(.ghost))
                Button(L("Продолжить")) { proceed(selection) }
                    .buttonStyle(.graphite(.primary, size: .large))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 30)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 620, alignment: .topLeading)
        .background(Color.dsBg)
    }
}

@MainActor
final class LanguageChoiceWindowController: NSObject, NSWindowDelegate {
    static let shared = LanguageChoiceWindowController()

    private var window: NSWindow?
    private var then: (@MainActor () -> Void)?

    /// Показать один раз; `then` — после выбора или закрытия окна (закрыли — русский, окно больше не появится).
    func show(preselect: AppLanguage, then: @escaping @MainActor () -> Void) {
        guard window == nil else { return }
        self.then = then
        let view = LanguageChoiceView(system: Locale.preferredLanguages.first.flatMap(AppLanguage.init(code:)),
                                      selection: preselect,
                                      keep: { [weak self] in self?.finish(.ru, close: true) },
                                      proceed: { [weak self] in self?.finish($0, close: true) })
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: controller.view.fittingSize),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L("Язык интерфейса")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.contentViewController = controller
        window.setContentSize(controller.view.fittingSize)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        ScreenOutput.activateApp()
        window.makeKeyAndOrderFrontOnScreen()
    }

    func windowWillClose(_ notification: Notification) {
        finish(.ru, close: false)
    }

    private func finish(_ language: AppLanguage, close: Bool) {
        guard let then else { return }
        self.then = nil
        LanguageModel.shared.choose(language)
        let window = self.window
        self.window = nil
        if close { window?.close() }
        then()
    }
}
