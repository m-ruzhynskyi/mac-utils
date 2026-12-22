import AppKit
import Combine
import MUCore
import MUDesign
import SwiftUI
import UniformTypeIdentifiers

/// Окно прогресса (доска «Файлы на ПК перетаскиванием»): «На ПК: 2 файла · 18,4 МБ», скорость, «ещё N с», полоса,
/// «Отменить». Больше 2 ГБ — «Отправить» / «Отмена» до начала.
package struct PCFileProgressCard: View {
    @ObservedObject var transfer: PCFileTransfer

    package init(transfer: PCFileTransfer) { self.transfer = transfer }

    private var symbol: String {
        switch transfer.phase {
        case .failed: return "exclamationmark.triangle.fill"
        case .done: return "checkmark.circle.fill"
        case .waiting: return "bolt.horizontal.circle"
        default: return "arrow.down.to.line"
        }
    }

    private var tone: DS.Tone {
        switch transfer.phase {
        case .failed, .waiting: return .warning
        default: return .success
        }
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: DS.Space.m) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: tone.inkColor))
                    .frame(width: 30, height: 30)
                    .background(Color(nsColor: tone.fillColor), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(transfer.title).font(DS.Font.manrope(13, .bold, relativeTo: .callout)).foregroundStyle(.dsText)
                        .monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let detail = transfer.detail {
                        Text(detail).font(DS.Font.caption).foregroundStyle(.dsMute).monospacedDigit()
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                buttons
            }
            if let fraction = transfer.fraction {
                ProgressBar(value: fraction).frame(height: 6)
                    .accessibilityLabel(L("Отправлено"))
                    .accessibilityValue("\(Int((fraction * 100).rounded())) %")
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(width: 460)
        .background(Color.dsPanel, in: shape)
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
        .padding(6)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var buttons: some View {
        switch transfer.phase {
        case .confirm:
            Button(L("Отмена")) { transfer.cancel() }.buttonStyle(.graphite(.secondary, size: .compact))
            Button(L("Отправить")) { transfer.confirm() }.buttonStyle(.graphite(.primary, size: .compact))
        case .preparing, .sending, .waiting:
            Button(L("Отменить")) { transfer.cancel() }.buttonStyle(.graphite(.secondary, size: .compact))
        case .done, .failed:
            Button(L("Закрыть")) { transfer.dismiss() }.buttonStyle(.graphite(.secondary, size: .compact))
        case .idle:
            EmptyView()
        }
    }
}

/// Зона «Перетащите файлы сюда» во вкладке «ПК» (доска «Строка меню»).
package struct PCFileDropZone: View {
    @ObservedObject var transfer: PCFileTransfer
    let available: Bool
    let folder: String
    /// Имя ПК, куда уйдут файлы; nil — просто «на ПК».
    let pcName: String?
    @State private var targeted = false

    package init(transfer: PCFileTransfer, available: Bool, folder: String = PCFilePlaces.pcFolder, pcName: String? = nil) {
        self.transfer = transfer; self.available = available; self.folder = folder; self.pcName = pcName
    }

    /// Подпись под «Перетащите файлы сюда»: куда уйдут — с именем ПК, если оно известно.
    package static func destination(folder: String, pcName: String?) -> String {
        guard let pcName, !pcName.isEmpty else { return L("уйдут на ПК в «%@»", folder) }
        return L("уйдут на «%@» в «%@»", pcName, folder)
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        VStack(spacing: 3) {
            Text(available ? L("Перетащите файлы сюда") : L("Файлы на ПК — когда он на связи"))
                .font(DS.Font.manrope(14, .heavy, relativeTo: .callout))
                .foregroundStyle(available ? Color.dsAccText : Color.dsMute)
            Text(available ? Self.destination(folder: folder, pcName: pcName) : L("Нужна связь с %@ на ПК", PCAppName.current))
                .font(DS.Font.caption).foregroundStyle(.dsMute)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(targeted ? Color.dsAcc.opacity(0.25) : (available ? Color.dsAcc.opacity(0.08) : Color.clear), in: shape)
        .overlay(shape.strokeBorder(available ? Color.dsAccLine : Color.dsLine, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            guard available else { return false }
            PCFileDrop.urls(from: providers) { transfer.start($0) }
            return true
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(available ? L("Перетащите файлы, чтобы отправить их на ПК") : "")
    }
}

/// Где файлы окажутся.
package enum PCFilePlaces {
    /// Папка на ПК (по ТЗ): «Рабочий стол\С Mac»; «Рабочий стол» — по языку интерфейса, как его называет Windows.
    package static var pcFolder: String { L("Рабочий стол\\%@", folderName) }
    /// Имя папки, которую создаёт программа на ПК — данные, не переводится (PCFileFolderName.swift).
    package static var folderName: String { PCFileFolderName.value }
}

/// URL из перетаскивания (все сразу, на главной очереди).
package enum PCFileDrop {
    package static func urls(from providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let box = UncheckedSendable(NSMutableArray())
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { box.value.add(url); group.leave() } } else { group.leave() }
            }
        }
        group.notify(queue: .main) {
            let urls = box.value.compactMap { $0 as? URL }
            MainActor.assumeIsolated { if !urls.isEmpty { done(urls) } }
        }
    }
}

/// Панель прогресса сверху экрана (как уведомления Mac Utils): видна, пока идёт передача; итог — 4 с.
@MainActor
package final class PCFileProgressPanel {
    private let transfer: PCFileTransfer
    private var panel: NSPanel?
    private var observer: Any?
    private var hideTask: Task<Void, Never>?

    package init(transfer: PCFileTransfer) { self.transfer = transfer }

    package func start() {
        observer = transfer.$phase.receive(on: RunLoop.main).sink { [weak self] phase in
            MainActor.assumeIsolated { self?.sync(phase) }
        }
    }

    private func sync(_ phase: PCFileTransfer.Phase) {
        hideTask?.cancel()
        switch phase {
        case .idle:
            panel?.orderOut(nil)
        case .done:
            show()
            hideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                self?.transfer.dismiss()
            }
        default:
            show()
        }
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        if let screen = NSScreen.withMouse ?? NSScreen.main, let host = panel.contentView {
            let size = host.fittingSize
            panel.setFrame(NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 40,
                                  width: size.width, height: size.height), display: true)
        }
        if !panel.isVisible { panel.orderFrontRegardlessOnScreen("PCFileProgressPanel") }
    }

    private func makePanel() -> NSPanel {
        let host = FirstMouseHostingView(rootView: PCFileProgressCard(transfer: transfer))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

/// Ключи настроек функции.
package enum PCFilesPrefs {
    /// «Файлы перетаскиванием» (по умолчанию включено; без связанного ПК целей перетаскивания всё равно нет).
    package static let enabled = "pcFiles.enabled"
    package static func isEnabled(in d: UserDefaults = .standard) -> Bool { d.object(forKey: enabled) as? Bool ?? true }
}

/// Раздел «ПК › Файлы» на странице «Windows-ПК»: Mac → ПК (полка, вкладка «ПК»), ПК → Mac (папка приёма),
/// «Беречь стрим». Путь папки — в настройках; «Изменить…» открывает выбор папки только по нажатию.
package struct PCFilesSettingsView: View {
    @AppStorage(PCFilesPrefs.enabled) private var enabled = true
    @AppStorage(PCFilesPrefs.receive) private var receive = true
    @AppStorage(PCFilesPrefs.guardStream) private var guardStream = true
    @AppStorage(PCFilesPrefs.receiveFolder) private var folderPath = ""

    package init() {}

    private var folder: URL? { folderPath.hasPrefix("/") ? URL(fileURLWithPath: folderPath, isDirectory: true) : PCFilesPrefs.receiveFolderURL() }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            ListCard {
                ToggleRow(L("Отправлять файлы на ПК"),
                          subtitle: L("Полка «На ПК» и вкладка «ПК» — в «%@» на ПК; брошенное в окно MU Stream — в папку под курсором", PCFilePlaces.pcFolder),
                          systemImage: "arrow.up.doc", isOn: $enabled)
                ToggleRow(L("Принимать файлы с ПК"),
                          subtitle: L("«Отправить на Mac» в Проводнике — только от связанного ПК. Пропадёт связь — докачаем с места обрыва"),
                          systemImage: "arrow.down.doc", isOn: $receive)
                if receive {
                    Row(L("Папка"), systemImage: "folder") {
                        HStack(spacing: DS.Space.s) {
                            Text(folder.map { PCFilesPrefs.folderTitle($0) } ?? "—")
                                .font(DS.Font.manrope(13, .regular, relativeTo: .callout)).foregroundStyle(.dsText)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.vertical, 7).padding(.horizontal, DS.Space.m)
                                .background(Color.dsField, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
                            Button(L("Изменить…"), action: chooseFolder)
                        }
                    }
                }
                ToggleRow(L("Беречь стрим"), subtitle: L("Пока открыт стрим, файлы идут медленнее, если картинке становится тесно"),
                          systemImage: "play.rectangle", isOn: $guardStream)
            }
            if receive {
                Label(L("Файлы с ПК помечаются как загруженные: macOS проверит программы перед первым запуском. Сортировщик «Загрузок» папку приёма не трогает."),
                      systemImage: "checkmark.shield")
                    .font(DS.Font.manrope(12, .regular, relativeTo: .caption)).foregroundStyle(.dsMute)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Выбрать")
        panel.directoryURL = folder?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folderPath = url.path
    }
}
