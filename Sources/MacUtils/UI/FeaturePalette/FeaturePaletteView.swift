import SwiftUI
import MUCore
import MUDesign
import MUFeatureCatalog

/// Палитра «Поиск функций»: поле, «Включённые», «Можно включить» (у строки — «Включить»), подсказки клавиш.
struct FeaturePaletteView: View {
    @ObservedObject var model: FeaturePaletteModel
    var focusOnAppear = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.dsMute)
                    .accessibilityHidden(true)
                TextField(L("Функция или что нужно сделать"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(DS.Font.manrope(18, .semibold, relativeTo: .title3))
                    .foregroundStyle(.dsText)
                    .focused($fieldFocused)
                    .accessibilityLabel(L("Поиск функций"))
                Text("esc").font(DS.Font.rowSub).foregroundStyle(.dsMute)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.dsLine))
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, DS.Space.m)
            Rectangle().fill(Color.dsLine).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    list.padding(DS.Space.s)
                }
                .onChange(of: model.selection) { _, index in
                    if let index { proxy.scrollTo(index) }
                }
            }
            .frame(maxHeight: .infinity)
            Rectangle().fill(Color.dsLine).frame(height: 1)
            footer
        }
        .background(Color.dsBg)
        .onAppear { if focusOnAppear { DispatchQueue.main.async { fieldFocused = true } } }
        .onChange(of: model.focusRequest) { _, _ in DispatchQueue.main.async { fieldFocused = true } }
    }

    @ViewBuilder private var list: some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            hint(L("Наберите название или что нужно сделать: «запись», «окна», «pdf»."),
                 L("Ищутся и выключенные функции — их можно включить отсюда же."))
        } else if model.rows.isEmpty {
            hint(L("Ничего не нашлось"), L("Все функции — в Параметрах → «Функции»."))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                groupLabel(L("Включённые"))
                if model.result.sections.isEmpty {
                    Text(L("Ничего среди включённого")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                        .padding(.horizontal, DS.Space.s).padding(.bottom, DS.Space.xs)
                }
                ForEach(Array(model.rows.enumerated()), id: \.offset) { index, row in
                    if index == model.result.sections.count, !model.result.available.isEmpty {
                        groupLabel(L("Можно включить"), note: L("— выключенные функции"))
                    }
                    PaletteRow(row: row, selected: model.selection == index, expanded: isExpanded(row)) {
                        model.selection = index
                        model.activate(row)
                    } cancel: {
                        model.expanded = nil
                    }
                    .id(index)
                    .contentShape(Rectangle())
                    .onTapGesture { model.selection = index; model.activate(row) }
                }
            }
        }
    }

    private func isExpanded(_ row: FeaturePalette.Row) -> Bool {
        if case .feature(let id) = row { return model.expanded == id }
        return false
    }

    private func groupLabel(_ title: String, note: String? = nil) -> some View {
        HStack(spacing: 4) {
            Text(title.uppercased()).font(DS.Font.manrope(11, .bold, relativeTo: .caption)).tracking(0.6).foregroundStyle(.dsMute)
            if let note { Text(note).font(DS.Font.rowSub).foregroundStyle(.dsMute) }
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.top, DS.Space.s)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func hint(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
            Text(detail).font(DS.Font.rowSub).foregroundStyle(.dsMute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.m)
    }

    private var footer: some View {
        HStack(spacing: DS.Space.m) {
            keyHint("↑↓", L("выбрать"))
            keyHint("↩", L("открыть / включить"))
            keyHint("⌘↩", L("только описание"))
            Spacer()
            Text(L("Все функции — Параметры → «Функции»")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
        .background(Color.dsSide)
    }

    private func keyHint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(DS.Font.manrope(12, .bold, relativeTo: .caption)).foregroundStyle(.dsText)
            Text(title).font(DS.Font.rowSub).foregroundStyle(.dsMute)
        }
    }
}

/// Строка палитры: раздел включённой функции (сочетание справа) или выключенная функция («Включить» справа;
/// раскрытая — «macOS спросит: …» и «Включить и разрешить»).
private struct PaletteRow: View {
    let row: FeaturePalette.Row
    let selected: Bool
    let expanded: Bool
    let activate: () -> Void
    let cancel: () -> Void

    private var feature: FeatureDescriptor? {
        switch row {
        case .action: return nil
        case .section(let section): return FeatureGlue.catalog.features.first { $0.section == section }
        case .feature(let id): return FeatureGlue.catalog.feature(id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                RowTile(systemImage: symbol, kind: isOff ? .neutral : .accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(DS.Font.bodyStrong).foregroundStyle(isOff ? .dsMute : .dsText).lineLimit(1)
                    Text(subtitle).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
                }
                Spacer(minLength: DS.Space.s)
                trailing
            }
            if expanded, case .feature(let id) = row {
                permissions(id)
            }
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, 6)
        .background(selected ? Color.dsPanel : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.dsAccLine, lineWidth: 1) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var isOff: Bool { if case .feature = row { return true } else { return false } }

    private var title: String {
        switch row {
        case .action(let action): return action.title
        case .section(let section): return section.title
        case .feature: return feature?.title ?? ""
        }
    }

    private var symbol: String {
        switch row {
        case .action(let action): return action.symbol
        case .section(let section): return feature?.symbol ?? section.symbol
        case .feature: return feature?.symbol ?? "square.dashed"
        }
    }

    private var subtitle: String {
        if case .action(let action) = row { return action.subtitle }
        guard let feature else {
            if case .section(let section) = row { return SettingsGroup.allCases.first { $0.sections.contains(section) }?.title ?? "" }
            return ""
        }
        if isOff {
            let missing = FeatureGlue.missingPermissions(feature.id)
            let summary = feature.summary.hasSuffix(".") ? String(feature.summary.dropLast()) : feature.summary
            return missing.isEmpty ? summary : L("%@ · спросит %@", summary, missing.map(\.title).joined(separator: ", "))
        }
        return "\(feature.category.title) · \(feature.summary)"
    }

    @ViewBuilder private var trailing: some View {
        switch row {
        case .action(let action):
            if !action.keys.isEmpty { Keycap(action.keys, compact: true) }
        case .section:
            if let action = feature?.hotKeyActions.first {
                Keycap(resolving: { HotKeyRegistry.combo(for: action).keys }, compact: true)
            }
        case .feature:
            if !expanded {
                Button(L("Включить"), action: activate)
                    .buttonStyle(.graphite(selected ? .primary : .secondary, size: .compact))
            }
        }
    }

    private func permissions(_ id: String) -> some View {
        let missing = FeatureGlue.missingPermissions(id)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("macOS спросит один раз:")).font(DS.Font.bodyStrong).foregroundStyle(.dsText)
            ForEach(missing, id: \.self) { permission in
                Label(permission.title, systemImage: permission.symbol)
                    .font(DS.Font.rowSub).foregroundStyle(.dsText)
            }
            HStack {
                Button(L("Включить и разрешить"), action: activate).buttonStyle(.graphite(.primary, size: .compact))
                Button(L("Отмена"), action: cancel).buttonStyle(.graphite(.ghost, size: .compact))
            }
        }
        .padding(DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.dsField, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.leading, 40)
    }
}
