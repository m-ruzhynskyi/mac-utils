import AppKit
import Combine
import MUCore
import MUDesign
import MUL10n
import SwiftUI

@MainActor
package final class DockBackgroundModel: ObservableObject {
    @Published package var rows: [DockBackgroundRow]
    /// Первые дни: сколько уже смотрим и сколько надо; nil — предложения уже возможны или не нужны.
    @Published package var watching: (days: Int, of: Int)?
    /// Показан вопрос «Закрыть N?» про эти программы.
    @Published package var asks: [pid_t] = []

    package init(rows: [DockBackgroundRow] = [], watching: (days: Int, of: Int)? = nil) { self.rows = rows; self.watching = watching }
}

package struct DockBackgroundActions {
    let icon: (DockApp) -> NSImage
    let close: ([pid_t]) -> Void
    let keep: (DockApp) -> Void
    /// Перейти к программе, которая не закрылась.
    let show: (DockApp) -> Void
    let loginItems: () -> Void

    package init(icon: @escaping (DockApp) -> NSImage, close: @escaping ([pid_t]) -> Void = { _ in }, keep: @escaping (DockApp) -> Void = { _ in },
                 show: @escaping (DockApp) -> Void = { _ in }, loginItems: @escaping () -> Void = {}) {
        self.icon = icon; self.close = close; self.keep = keep; self.show = show; self.loginItems = loginItems
    }
}

enum DockBackgroundText {
    static func status(_ status: DockBackgroundRow.Status) -> String {
        switch status {
        case .closing: return L("Закрывается…")
        case .stuck: return L("Не закрылась: возможно, ждёт вашего ответа")
        case .returned: return L("Снова запустилась")
        case .kept: return L("Не предлагать")
        case .busy(let percent): return L("Занята: процессор %lld %%", percent)
        case .opened(daysAgo: 0): return L("Открывали сегодня")
        case .opened(daysAgo: 1): return L("Открывали вчера")
        case .opened(let days): return L("Не открывали %lld дней", days)
        case .unseen(days: 0): return L("Пока не открывали")
        case .unseen(let days): return L("Наблюдаем %lld дней, не открывали", days)
        }
    }

    static func details(_ row: DockBackgroundRow) -> String {
        guard let memory = row.memory, ![.closing, .stuck, .returned].contains(row.status) else { return status(row.status) }
        return status(row.status) + " · " + MUL10n.bytes(Int64(clamping: memory), memory: true)
    }
}

/// Список «Фоновые программы».
package struct DockBackgroundView: View {
    @ObservedObject var model: DockBackgroundModel
    let actions: DockBackgroundActions
    /// Выше — прокрутка.
    let maxHeight: CGFloat
    package static let width: CGFloat = 510
    /// Строка в одну и в две строки подписи.
    private static let rowHeight: CGFloat = 48, tallRowHeight: CGFloat = 66

    package init(model: DockBackgroundModel, actions: DockBackgroundActions, maxHeight: CGFloat = 480) {
        self.model = model; self.actions = actions; self.maxHeight = maxHeight
    }

    private var asked: [DockBackgroundRow] { model.rows.filter { model.asks.contains($0.id) } }
    private var suggested: [DockBackgroundRow] { model.rows.filter(\.isSuggested) }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if asked.isEmpty { list } else { question }
        }
        .padding(DS.Space.l)
        .frame(width: Self.width, alignment: .leading)
        .background(Color.dsPanel, in: shape)
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
        .fixedSize()
    }

    @ViewBuilder
    private var list: some View {
        let others = model.rows.filter { !$0.isSuggested }
        HStack(alignment: .firstTextBaseline) {
            Text(L("Фоновые программы")).font(DS.Font.rowTitle).foregroundStyle(.dsText).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(L("Без окон: %lld", model.rows.count)).font(DS.Font.rowSub).foregroundStyle(.dsMute)
        }
        if let watching = model.watching {
            note(L("Наблюдаем дней: %lld из %lld. Предложения появятся позже.", watching.days, watching.of))
        } else if suggested.isEmpty { note(L("Закрывать нечего.")) }
        let rows = VStack(alignment: .leading, spacing: 0) {
            if !suggested.isEmpty {
                group(L("Давно не открывали"))
                ForEach(suggested) { row($0, isLast: $0.id == suggested.last?.id) }
                if !others.isEmpty { group(L("Остальные")).padding(.top, DS.Space.s) }
            }
            ForEach(others) { row($0, isLast: $0.id == others.last?.id) }
        }
        if CGFloat(others.count) * Self.rowHeight + CGFloat(suggested.count) * Self.tallRowHeight > maxHeight { ScrollView { rows }.frame(height: maxHeight) } else { rows }
        Divider().overlay(Color.dsLine)
        HStack {
            note(L("Нажатия на значок в строке меню не видны: их не учитываем."))
            Spacer(minLength: DS.Space.s)
            if suggested.count > 1 {
                Button(L("Закрыть %lld…", suggested.count)) { model.asks = suggested.map(\.id) }.buttonStyle(.graphite(.primary, size: .compact))
            }
        }
    }

    @ViewBuilder
    private var question: some View {
        Text(L("Закрыть программы: %lld?", asked.count)).font(DS.Font.rowTitle).foregroundStyle(.dsText).accessibilityAddTraits(.isHeader)
        Text(asked.map(\.app.name).joined(separator: ", ")).font(DS.Font.body).foregroundStyle(.dsText).fixedSize(horizontal: false, vertical: true)
        note(L("О несохранённом программы спросят сами."))
        HStack {
            Spacer()
            Button(L("Отмена")) { model.asks = [] }.buttonStyle(.graphite(.secondary, size: .compact))
            Button(L("Закрыть")) {
                let ids = asked.map(\.id)
                model.asks = []
                actions.close(ids)
            }
            .buttonStyle(.graphite(.primary, size: .compact))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
    }

    private func group(_ title: String) -> some View {
        Text(title).font(DS.Font.caption).foregroundStyle(.dsMute).padding(.vertical, DS.Space.xs).accessibilityAddTraits(.isHeader)
    }

    private func row(_ row: DockBackgroundRow, isLast: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Image(nsImage: actions.icon(row.app)).resizable().interpolation(.high).frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.app.name).font(DS.Font.bodyStrong).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
                    Text(DockBackgroundText.details(row)).font(DS.Font.rowSub).foregroundStyle(row.status == .stuck ? Color(nsColor: DS.Palette.warn) : .dsMute)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: DS.Space.xs)
                buttons(row)
            }
            .padding(.vertical, 6)
            if !isLast { Divider().overlay(Color.dsLine) }
        }
    }

    @ViewBuilder
    private func buttons(_ row: DockBackgroundRow) -> some View {
        switch row.status {
        case .closing: ProgressView().controlSize(.small).accessibilityHidden(true)
        case .stuck:
            Button(L("Перейти")) { actions.show(row.app) }.buttonStyle(.graphite(.secondary, size: .compact))
                .accessibilityLabel(L("Перейти: %@", row.app.name))
        default:
            if row.isSuggested {
                Button(L("Не предлагать")) { actions.keep(row.app) }.buttonStyle(.graphite(.ghost, size: .compact))
                    .accessibilityLabel(L("Не предлагать: %@", row.app.name))
            }
            if row.status == .returned {
                Button(L("Объекты входа…"), action: actions.loginItems).buttonStyle(.graphite(.ghost, size: .compact))
            }
            Button(L("Закрыть")) { actions.close([row.id]) }.buttonStyle(.graphite(.secondary, size: .compact))
                .accessibilityLabel(L("Закрыть: %@", row.app.name))
        }
    }
}

/// Окошко со списком у плитки. Фокус не забирает; закрывается кликом мимо и вторым кликом по плитке.
@MainActor
final class DockBackgroundCard {
    private let panel = DockPickerPanel()
    private var wasOrdered = false
    private var monitors: [Any] = []
    private var layouts: AnyCancellable?
    private var place: (anchor: CGPoint, placement: DockPlacement, visible: CGRect) = (.zero, .bottom, .zero)
    private(set) var display: CGDirectDisplayID?
    private(set) var model: DockBackgroundModel?
    var veil = DockVeil()
    var windowNumber: Int { panel.windowNumber }
    var alpha: CGFloat { panel.alphaValue }

    /// `isOnTile` — курсор на плитке: её клик закрывает список сам, иначе тут же открыл бы снова.
    func open(_ model: DockBackgroundModel, actions: DockBackgroundActions, on display: CGDirectDisplayID, anchor: CGPoint, placement: DockPlacement,
              visible: CGRect, isOnTile: @escaping @MainActor () -> Bool) {
        close()
        self.display = display
        self.model = model
        place = (anchor, placement, visible)
        panel.contentView = FirstMouseHostingView(rootView: DockBackgroundView(model: model, actions: actions, maxHeight: max(160, visible.height * 0.6)))
        layout()
        // Уведомление приходит до изменения, размер меряем после.
        layouts = model.objectWillChange.sink { [weak self] _ in Task { @MainActor in self?.layout() } }
        let isNew = !wasOrdered
        wasOrdered = true
        if isNew, veil.isLive() { panel.alphaValue = 0 }
        panel.orderFrontRegardlessOnScreen("Dock: фоновые программы")
        if isNew, panel.alphaValue == 0 { veil.hideFromViewers { [weak panel] in panel?.alphaValue = 1 } }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
                    NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                        let window = event.window
                        MainActor.assumeIsolated { if self?.isOutside(window, isOnTile: isOnTile()) == true { self?.close() } }
                        return event
                    }].compactMap { $0 }
    }

    func isOutside(_ window: NSWindow?, isOnTile: Bool) -> Bool { window !== panel && !(window is DockPanel && isOnTile) }

    func close() {
        guard display != nil else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        layouts = nil
        panel.orderOut(nil)
        panel.contentView = nil
        display = nil
        model = nil
    }

    private func layout() {
        guard display != nil, let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        panel.setFrame(CGRect(origin: DockPickerLayout.origin(size: size, anchor: place.anchor, placement: place.placement, visible: place.visible), size: size), display: true)
        panel.invalidateShadow()
    }
}
