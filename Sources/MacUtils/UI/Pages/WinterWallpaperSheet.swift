import AppKit
import SwiftUI
import MUDesign
import MUWinter

/// «Зима › Обои…»: восемь своих зимних картин. Обои меняются только кнопкой «Поставить на все экраны».
struct WinterWallpaperSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var manager = WinterWallpaperManager.shared
    @State private var selected: WinterWallpaper = WinterWallpaperManager.shared.applied ?? .nightForest
    @State private var thumbs: [WinterWallpaper: CGImage] = [:]
    @State private var result: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                        ForEach(WinterWallpaper.allCases) { wp in tile(wp) }
                    }
                    Footnote(L("Картины рисуются под размер каждого экрана и хранятся в папке Mac Utils. Прежние обои запоминаются — их можно вернуть."))
                    if let result { Footnote(result) }
                }
                .padding(20)
            }
            Divider()
            HStack(spacing: 8) {
                Button(L("Вернуть прежние")) {
                    let n = manager.restore()
                    result = n > 0 ? L("Прежние обои вернулись") : L("Не удалось вернуть прежние обои")
                }
                .buttonStyle(.graphite(.secondary))
                .disabled(!manager.canRestore || manager.busy)
                Spacer()
                if manager.busy { ProgressView().controlSize(.small) }
                Button(L("Поставить на все экраны")) {
                    let wp = selected
                    Task {
                        let n = await manager.apply(wp)
                        result = n == 1 ? L("«%@» на экране", wp.title) : n > 0 ? L("«%@» на %lld экранах", wp.title, n) : L("Не удалось поменять обои")
                    }
                }
                .buttonStyle(.graphite(.primary))
                .disabled(manager.busy)
                Button(L("Готово")) { dismiss() }
                    .buttonStyle(.graphite(.secondary))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 600)
        .task { await loadThumbs() }
    }

    private func tile(_ wp: WinterWallpaper) -> some View {
        Button { selected = wp } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15))
                    if let img = thumbs[wp] {
                        Image(decorative: img, scale: 2).resizable().aspectRatio(16 / 10, contentMode: .fill)
                    }
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected == wp ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected == wp ? 3 : 1))
                HStack(spacing: 4) {
                    Text(wp.title).font(.callout)
                    if manager.applied == wp { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).font(.caption) }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(wp.title)
        .accessibilityAddTraits(selected == wp ? .isSelected : [])
    }

    private func loadThumbs() async {
        for wp in WinterWallpaper.allCases where thumbs[wp] == nil {
            let img = await Task.detached(priority: .userInitiated) { wp.render(width: 560, height: 350) }.value
            if let img { thumbs[wp] = img }
        }
    }
}
