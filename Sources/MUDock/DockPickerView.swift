import AppKit
import MUDesign
import SwiftUI

/// Выбор окна: карточки с картинками, без «Записи экрана» — список заголовков.
package struct DockPickerView: View {
    @ObservedObject var model: DockPickerModel
    let layout: DockPickerLayout
    /// Подсказка — отдельное окно, из трансляции её не убрать.
    let hidesTips: Bool
    let choose: (CGWindowID) -> Void
    let allowImages: () -> Void
    @State private var hovered: CGWindowID?

    package init(model: DockPickerModel, layout: DockPickerLayout, hidesTips: Bool = false, choose: @escaping (CGWindowID) -> Void, allowImages: @escaping () -> Void) {
        self.model = model; self.layout = layout; self.hidesTips = hidesTips; self.choose = choose; self.allowImages = allowImages
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(L("%@ — окна на этом экране", model.appName)).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
                .padding(.horizontal, DS.Space.xs)
                .accessibilityAddTraits(.isHeader)
            if model.showsImages { grid } else { list }
        }
        .padding(DockPickerLayout.padding)
        .background(Color.dsPanel, in: shape)
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
        .fixedSize()
    }

    private var grid: some View {
        let columns = Array(repeating: GridItem(.fixed(layout.card.width), spacing: DockPickerLayout.spacing), count: layout.columns)
        let cards = LazyVGrid(columns: columns, spacing: DockPickerLayout.spacing) {
            ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in button(card, index) { tile(card, index) } }
        }
        return Group {
            if layout.rows > layout.visibleRows { ScrollView { cards } } else { cards }
        }
        .frame(width: layout.gridSize.width, height: layout.gridSize.height)
    }

    private var list: some View {
        let rows = VStack(spacing: DS.Space.xxs) {
            ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in button(card, index) { row(card, index) } }
        }
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            if model.cards.count > Self.maxRows { ScrollView { rows }.frame(height: CGFloat(Self.maxRows) * (Self.rowHeight + DS.Space.xxs)) } else { rows }
            Button(L("Показывать картинки окон…"), action: allowImages)
                .buttonStyle(.plain).font(DS.Font.rowSub).foregroundStyle(.dsAccText)
                .padding(.horizontal, DS.Space.xs)
        }
        .frame(width: 280)
    }

    private static let maxRows = 10
    private static let rowHeight: CGFloat = 32

    private func button(_ card: DockCard, _ index: Int, @ViewBuilder label: () -> some View) -> some View {
        Button { choose(card.id) } label: { label() }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { hovered = card.id } else if hovered == card.id { hovered = nil }
            }
            .tip(title(card, index), isHidden: hidesTips)
            .accessibilityLabel(card.isAway ? L("%@, свёрнуто", title(card, index)) : title(card, index))
            .accessibilityAddTraits(card.isActive ? .isSelected : [])
    }

    private func title(_ card: DockCard, _ index: Int) -> String { card.title.isEmpty ? L("Окно %lld", index + 1) : card.title }

    private func highlighted(_ card: DockCard) -> Bool { hovered.map { $0 == card.id } ?? card.isActive }

    private func tile(_ card: DockCard, _ index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        return VStack(spacing: 0) {
            ZStack {
                Color.dsBg
                if let image = model.images[card.id] {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(DS.Space.xs)
                } else {
                    Image(nsImage: model.icon).resizable().interpolation(.high).frame(width: 36, height: 36)
                }
            }
            .opacity(card.isAway ? 0.5 : 1)
            .overlay(alignment: .bottomTrailing) { if card.isAway { badge.padding(DS.Space.xs) } }
            Text(title(card, index)).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, DS.Space.s)
                .frame(height: DockPickerLayout.caption)
        }
        .frame(width: layout.card.width, height: layout.card.height)
        .background(Color.dsField)
        .clipShape(shape)
        .overlay(shape.strokeBorder(highlighted(card) ? Color.dsAccLine : Color.dsLine, lineWidth: highlighted(card) ? 2 : 1))
        .contentShape(shape)
    }

    private func row(_ card: DockCard, _ index: Int) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(nsImage: model.icon).resizable().interpolation(.high).frame(width: 18, height: 18)
            Text(title(card, index)).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if card.isAway { badge }
        }
        .padding(.horizontal, DS.Space.s)
        .frame(height: Self.rowHeight)
        .background(highlighted(card) ? Color.dsField : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .contentShape(Rectangle())
    }

    private var badge: some View {
        Text(L("свёрнуто")).font(DS.Font.rowSub).foregroundStyle(.dsText)
            .padding(.horizontal, DS.Space.xs).background(Color.dsPanel, in: Capsule())
    }
}
