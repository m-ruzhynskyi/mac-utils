import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUFeatureCatalog

/// Действие и каталог «Функции»: ссылки `macutils://` и «Команды» статичны, спрятать их нельзя. Действие выключенной
/// функции не выполняется молча, а показывает маленькое окно Mac Utils (не системное): «… выключена. Включить и выполнить».
/// Сочетания выключенных функций не регистрируются, панель их не показывает — сюда приходят только ссылки и «Команды».
extension AppAction {
    /// Функция каталога, которой принадлежит действие; `nil` — общее (настройки, панель).
    var featureID: String? {
        switch self {
        case .settings, .tools, .featureSearch, .openFinder: return nil
        case .editor, .dollarsRemove, .dollarsFind, .convertEncoding, .convertLineEndings: return "textEditor"
        case .screenshot, .recognizeText, .screenshotsFolder: return "screenshot"
        case .qr, .qrScreen: return "qr"
        case .annotate: return "annotate"
        case .snap, .pinWindow: return "windows"
        case .focus: return "focus"
        case .shelf: return "shelf"
        case .appVolume: return "volume"
        case .layoutFix: return "layout"
        case .fixText: return "ai"
        case .meeting: return "meetings"
        case .breakNow, .warmPreview, .warmToggle, .keepAwake: return "wellbeing"
        case .sortDownloads, .openDownloads: return "downloads"
        case .shareStart, .shareStop, .shareToggle, .shareBar, .watch, .viewerMonitor: return "share"
        case .player, .playerOpen, .playerTogglePlay, .playerContinue: return "videoPlayer"
        case .remoteConnections, .adminPassword: return "remote"
        case .pcDesktop, .openOnPC, .connectPC: return "pc"
        case .hiddenScreenToggle, .hiddenScreenWindow: return "hiddenScreen"
        case .dockMiniWindow, .dockWatchArea, .dockRemoveArea: return "dock"
        case .copilotToggle, .copilotAnswer, .copilotScreen, .copilotPanel: return "copilot"
        }
    }

    /// Только останавливает: у выключенной функции и так ничего не идёт — окно не нужно.
    var onlyStops: Bool {
        switch self {
        case .shareStop, .meeting(.stop), .keepAwake(.off): return true
        default: return false
        }
    }

    enum Gate: Equatable {
        case run
        /// Функция выключена — спросить «Включить и выполнить».
        case offerEnable(String)
        /// Функция выключена, а действие только останавливает — ничего не делать.
        case ignore
    }

    func gate(isOn: (String) -> Bool) -> Gate {
        guard let id = featureID, !isOn(id) else { return .run }
        return onlyStops ? .ignore : .offerEnable(id)
    }

    /// Включена ли функция (тесты чужих функций подменяют на «всё включено», чтобы проверять своё, а не каталог).
    @MainActor static var featureIsOn: (String) -> Bool = { FeatureGlue.isOn($0) }

    /// Показ окна «Включить и выполнить» (тесты подменяют). `then` — что сделать после включения: то же, чем пришли
    /// (`run` или `runFromLink`, тогда вопрос ссылки задаётся уже после включения, а не вместо него).
    @MainActor static var offerEnable: (AppAction, String, @escaping @MainActor () -> Void) -> Void = { action, id, then in
        FeatureGateWindow.shared.present(action, featureID: id, then: then)
    }

    /// Выключенная функция: предложить включить (или ничего, если действие только останавливает). `true` — дальше не идти.
    @MainActor func deferredToEnable(then: @escaping @MainActor () -> Void) -> Bool {
        switch gate(isOn: Self.featureIsOn) {
        case .run: return false
        case .offerEnable(let id): Self.offerEnable(self, id, then); return true
        case .ignore: return true
        }
    }
}

/// Окно «Функция выключена — включить и выполнить». Одно на приложение, новое заменяет прежнее.
@MainActor
final class FeatureGateWindow {
    static let shared = FeatureGateWindow()
    private var panel: NSPanel?

    func present(_ action: AppAction, featureID: String, then: @escaping @MainActor () -> Void) {
        guard let feature = FeatureGlue.catalog.feature(featureID), ScreenOutput.mayShow("Включить и выполнить") else { return }
        close()
        let view = FeatureGateView(feature: feature, missing: FeatureGlue.missingPermissions(featureID),
                                   enable: { [weak self] in
                                       self?.close()
                                       FeatureGlue.enable(featureID)
                                       // Функции синхронизируются по уведомлению настроек на следующем проходе — затем действие.
                                       DispatchQueue.main.async { then() }
                                   },
                                   dismiss: { [weak self] in self?.close() })
        let host = NSHostingController(rootView: view)
        let panel = NSPanel(contentViewController: host)
        // Не забирает фокус: окно могла вызвать автоматизация «Команд», когда человек занят другим.
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.becomesKeyOnlyIfNeeded = false
        panel.title = "Mac Utils"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.center()
        self.panel = panel
        panel.orderFrontRegardlessOnScreen("Включить и выполнить")
        panel.makeKey()
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

/// Содержимое окна «Включить и выполнить» (без окна — для снимков).
struct FeatureGateView: View {
    let feature: FeatureDescriptor
    var missing: [FeaturePermission] = []
    var enable: () -> Void = {}
    var dismiss: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .top, spacing: DS.Space.m) {
                Image(systemName: feature.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.dsAccInk)
                    .frame(width: 44, height: 44)
                    .background(Color.dsAcc, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Функция «%@» выключена", feature.title))
                        .font(DS.Font.manrope(17, .bold, relativeTo: .headline))
                        .foregroundStyle(.dsText)
                        .accessibilityAddTraits(.isHeader)
                    Text(feature.summary)
                        .font(DS.Font.body)
                        .foregroundStyle(.dsMute)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !missing.isEmpty {
                Text(L("macOS спросит: %@", missing.map(\.title).joined(separator: ", ")))
                    .font(DS.Font.rowSub)
                    .foregroundStyle(.dsMute)
            }
            HStack {
                Spacer()
                Button(L("Не сейчас"), action: dismiss)
                    .buttonStyle(.graphite(.ghost))
                    .keyboardShortcut(.cancelAction)
                Button(missing.isEmpty ? L("Включить и выполнить") : L("Включить, разрешить и выполнить"), action: enable)
                    .buttonStyle(.graphite(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.l)
        .frame(width: 440)
        .background(Color.dsBg)
    }
}
