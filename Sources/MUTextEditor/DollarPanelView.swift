import AppKit
import SwiftUI
import MUCore
import MUDesign

/// Панель «Знаки $» справа от текста (макеты a, d1, d2).
package struct DollarPanelView: View {
    @ObservedObject package var tab: EditorTab
    @ObservedObject package var model: DollarPanelModel
    @AppStorage(Pref.editorSkipFirst) private var skipOn = true
    @AppStorage(Pref.editorSkipCount) private var skipCount = 3
    @Environment(\.colorScheme) private var scheme

    package init(tab: EditorTab) {
        self.tab = tab
        model = tab.dollars
    }

    package var body: some View {
        let parts = model.split
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Text(L("Знаки $")).font(DS.Font.manrope(16, .heavy, relativeTo: .headline)).foregroundStyle(.dsText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Pill(.neutral, L("%lld из %lld", parts.active.count, model.entries.count))
                    .accessibilityLabel(L("Подсвечено %lld из %lld", parts.active.count, model.entries.count))
            }
            skipCard
            list(parts)
            footer(parts)
        }
        .padding(DS.Space.m)
        .frame(maxHeight: .infinity)
        .background(Color.dsSide)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Знаки $"))
    }

    // MARK: - Пропуск первых N

    private var skipCard: some View {
        ListCard(style: .field) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: DS.Space.s) {
                    Text(L("Пропускать первые")).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    Spacer(minLength: 0)
                    Toggle(L("Пропускать первые"), isOn: $skipOn).toggleStyle(.graphite)
                }
                HStack(spacing: DS.Space.s) {
                    Text(skipOn ? L("Без подсветки и правки") : L("Обрабатываются все"))
                        .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    Spacer(minLength: 0)
                    GraphiteStepper(value: Binding(get: { DollarSkip.clamp(skipCount) }, set: { skipCount = DollarSkip.clamp($0) }),
                                    range: 0...DollarSkip.maxCount, label: L("Сколько пропускать"))
                        .disabled(!skipOn)
                }
            }
            .padding(.vertical, DS.Space.s)
            .padding(.horizontal, 10)
        }
    }

    // MARK: - Список

    @ViewBuilder
    private func list(_ parts: (skipped: ArraySlice<DollarEntry>, active: ArraySlice<DollarEntry>)) -> some View {
        if model.entries.isEmpty {
            VStack {
                Spacer(minLength: 0)
                if model.scanning {
                    EmptyState.loading(L("Ищу знаки $…"))
                } else {
                    EmptyState(L("Знаков $ нет"), systemImage: "dollarsign", message: L("В тексте нет ни одного $"), compact: true)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let cleared = model.removedCount != nil
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !parts.skipped.isEmpty {
                            GroupLabel(L("Пропущено · %lld", parts.skipped.count)).padding(.horizontal, DS.Space.xs)
                            ForEach(parts.skipped, id: \.mark.dollar) { entry in row(entry, skipped: true) }
                            Spacer().frame(height: DS.Space.s)
                        }
                        if !parts.active.isEmpty {
                            GroupLabel(cleared && parts.active.allSatisfy { $0.value.isEmpty }
                                       ? L("Без значений · %lld", parts.active.count) : L("Подсвечено · %lld", parts.active.count))
                                .padding(.horizontal, DS.Space.xs)
                            ForEach(parts.active) { entry in row(entry, skipped: false) }
                        }
                        let service = model.service
                        if !service.isEmpty {
                            Spacer().frame(height: DS.Space.s)
                            GroupLabel(L("В служебных полях · %lld", service.count)).padding(.horizontal, DS.Space.xs)
                                .help(L("Знаки в \\info, {\\*\\…} и таблицах RTF: на странице их не видно, их не трогаем"))
                            ForEach(service, id: \.mark.dollar) { entry in row(entry, skipped: true) }
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity)
                .onChange(of: model.selected) { _, selected in
                    guard let selected else { return }
                    let id = parts.skipped.contains { $0.id == selected } ? Self.skippedID(selected) : selected
                    withAnimation(DS.Motion.quick) { proxy.scrollTo(id) }
                }
            }
        }
    }

    /// «стало 5 непарных скобок», «стало 2 непарные скобки», «стала 1 непарная скобка».
    package static func unbalancedPhrase(_ count: Int) -> String {
        L("стало %lld непарных скобок", count)
    }

    /// Где знак: номер строки исходника, а в «Документе» — страница («с.2»; не видно на странице — «—»).
    private func place(_ entry: DollarEntry) -> (text: String, spoken: String) {
        guard tab.mode == .document, let document = tab.documentController else {
            return ("\(entry.line)", L("Строка %lld", entry.line))
        }
        guard let page = document.page(ofSource: entry.mark.dollar) else { return ("—", L("Строка %lld", entry.line)) }
        return (L("с.%lld", page), L("Страница %lld", page))
    }


    /// Строки групп — с разными id: иначе ленивый список путает строку, перешедшую из группы в группу.
    package static func skippedID(_ dollar: Int) -> Int { -dollar - 1 }

    private func row(_ entry: DollarEntry, skipped: Bool) -> some View {
        let value = tab.dollarValue(entry)
        // Статус — только у подсвеченных: пропущенные и служебные знаки не заполняются.
        let status = skipped || entry.isHidden ? nil : model.status(of: entry, value: value)
        let place = place(entry)
        return DollarRow(entry: entry, skipped: skipped, selected: model.selected == entry.mark.dollar, place: place.text,
                         spoken: place.spoken, value: value, status: status) {
            model.selected = entry.mark.dollar
            tab.dollars.onUpdate?()
            tab.revealDollar(entry)
            // В «Документе» подсвеченный знак сразу правится в поповере над ним (V2).
            if tab.mode == .document, !skipped, !entry.isHidden, let document = tab.documentController {
                DocValuePopover.shared.show(entry, in: document)
            }
        } remove: {
            tab.removeValues([entry])
        }
        .id(skipped ? Self.skippedID(entry.mark.dollar) : entry.mark.dollar)
    }

    // MARK: - Убрать значения

    @ViewBuilder
    private func footer(_ parts: (skipped: ArraySlice<DollarEntry>, active: ArraySlice<DollarEntry>)) -> some View {
        if let removed = model.removedCount {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).foregroundStyle(DS.Tone.success.line)
                        .accessibilityHidden(true)
                    Text(L("Убрано: %lld", removed)).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
                    Spacer(minLength: 0)
                    Button(L("Отменить ⌘Z")) { tab.undo.undo() }
                        .buttonStyle(.graphite(.secondary, size: .compact))
                        .disabled(!tab.undo.canUndo)
                }
                Text(L("Знаки $ остались на местах")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                if let unbalanced = model.unbalancedAfterRemoval {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(DS.Tone.warning.line)
                            .accessibilityHidden(true)
                        Text(L("Внимание: в файле %@ — Word может не открыть файл", Self.unbalancedPhrase(unbalanced)))
                            .font(DS.Font.rowSub).foregroundStyle(.dsText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(L("Отменить")) { tab.undo.undo() }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                            .disabled(!tab.undo.canUndo)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.iconButton, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.iconButton, style: .continuous).strokeBorder(Color.dsAccLine, lineWidth: 1.5))
        } else {
            let count = model.removableCount
            VStack(alignment: .leading, spacing: 6) {
                Button(L("Убрать значения · %lld", count)) { tab.removeHighlightedValues() }
                    .buttonStyle(.graphite(.primary, fill: true))
                    .disabled(count == 0)
                    .help(L("Удалить значения у всех подсвеченных; сами $ остаются. Отмена — ⌘Z"))
                Text(L("У одного — × в строке списка")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

extension EditorTab {
    /// Значение знака, как его показывают панель и счётчик «Заполнено»: в «Коде» — как в исходнике, в «Документе» — как видно
    /// на странице (`visibleValue`: `\'ca…` → «Катя»; знак не виден на странице — как в исходнике).
    package func dollarValue(_ entry: DollarEntry) -> String {
        guard mode == .document, let document = documentController else { return entry.value }
        return document.visibleValue(of: entry.mark) ?? entry.value
    }

    /// «Заполнено N из M» для строки состояния; `nil` — панель «$» закрыта или подсвеченных знаков нет.
    package func dollarFill(panelVisible: Bool) -> (filled: Int, total: Int)? {
        guard panelVisible else { return nil }
        let fill = dollars.fill(value: dollarValue)
        return fill.total > 0 ? fill : nil
    }
}

/// Строка списка: номер строки, полоска оттенка, `$значение`, статус (✓ заполнено / пусто / правится…);
/// выбранная обведена и показывает × «убрать это значение».
private struct DollarRow: View {
    package let entry: DollarEntry
    package let skipped: Bool
    package let selected: Bool
    package let place: String
    /// Где знак для VoiceOver: «Строка 5», «Страница 2».
    package let spoken: String
    package let value: String
    /// `nil` — пропущенный или служебный знак (без статуса).
    package let status: DollarStatus?
    package let select: () -> Void
    package let remove: () -> Void
    @State private var hovered = false

    package var body: some View {
        let hue = skipped ? nil : Color(nsColor: EditorStyle.hue(entry.hue))
        let faint = Color(nsColor: EditorStyle.faint)
        HStack(spacing: DS.Space.s) {
            Text(place)
                .font(DS.Font.mono(11, relativeTo: .caption))
                .foregroundStyle(faint)
                .frame(minWidth: 22, alignment: .trailing)
                .fixedSize()
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(hue ?? faint.opacity(0.5))
                .frame(width: 4, height: 16)
            (Text("$").foregroundStyle(hue ?? faint) + Text(value).foregroundStyle(skipped ? faint : Color.dsText))
                .font(DS.Font.mono(12.5, relativeTo: .body))
                .lineLimit(1)
                .truncationMode(.middle)
            if value.isEmpty, status != .editing {
                Text(entry.mark.isEmpty ? L("пусто") : L("пробелы")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
            }
            Spacer(minLength: 0)
            switch status {
            case .filled:
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.dsAccText)
                    .help(L("Заполнено"))
            case .editing:
                Text(L("правится…")).font(DS.Font.manrope(11.5, .semibold, relativeTo: .caption)).foregroundStyle(DS.Tone.warning.text)
                    .fixedSize()
            case .empty, nil:
                EmptyView()
            }
            if (selected || hovered) && !entry.mark.isEmpty && !entry.isHidden {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.dsMute)
                }
                .buttonStyle(.plain)
                .help(L("Убрать значение"))
                .accessibilityLabel(L("Убрать значение %@", value))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(selected ? Color.dsPanel : (hovered ? Color.dsPanel.opacity(0.6) : .clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.dsAccLine, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovered = $0 }
        // С клавиатуры: Tab — к строке, Пробел/Return — перейти, ⌫ — убрать значение.
        .focusable()
        .onKeyPress(.space) { select(); return .handled }
        .onKeyPress(.return) { select(); return .handled }
        .onKeyPress(.delete) { remove(); return .handled }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([spoken, "$" + (value.isEmpty ? L("пусто") : value), skipped ? L("пропущено") : "", Self.statusLabel(status)]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: L("Убрать значение"), remove)
    }

    private static func statusLabel(_ status: DollarStatus?) -> String {
        switch status {
        case .filled: return L("заполнено")
        case .editing: return L("правится")
        case .empty, nil: return ""
        }
    }
}

/// Степпер Graphite: − число + в капсуле (в дизайн-системе своего нет).
package struct GraphiteStepper: View {
    package init(value: Binding<Int>, range: ClosedRange<Int>, label: String) {
        self._value = value
        self.range = range
        self.label = label
    }

    @Binding package var value: Int
    package let range: ClosedRange<Int>
    package let label: String
    @Environment(\.isEnabled) private var enabled

    package var body: some View {
        HStack(spacing: 0) {
            Button { value = max(range.lowerBound, value - 1) } label: {
                Image(systemName: "minus").frame(width: 22, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(value <= range.lowerBound)
            .accessibilityLabel(L("Меньше"))
            Text("\(value)").font(DS.Font.mono(13, relativeTo: .body)).foregroundStyle(.dsText).frame(minWidth: 18)
                .monospacedDigit()
            Button { value = min(range.upperBound, value + 1) } label: {
                Image(systemName: "plus").frame(width: 22, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(value >= range.upperBound)
            .accessibilityLabel(L("Больше"))
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.dsMute)
        .capsuleFill(Color.dsPanel, border: Color.dsLine)
        .opacity(enabled ? 1 : DS.State.disabledOpacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue("\(value)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + 1)
            case .decrement: value = max(range.lowerBound, value - 1)
            @unknown default: break
            }
        }
    }
}
