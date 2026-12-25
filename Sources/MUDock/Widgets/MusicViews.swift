import AppKit
import MUDesign
import SwiftUI

/// Обложка; без неё — нота.
struct MusicArt: View {
    let image: NSImage?
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10 * side / 48, style: .continuous)
        ZStack {
            Color.dsField
            if let image {
                Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: 20 * side / 48, weight: .semibold)).foregroundStyle(.dsMute)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { if image == nil { shape.strokeBorder(Color.dsLine, lineWidth: 1) } }
        .accessibilityHidden(true)
    }
}

/// Плитка в один значок: внизу и сбоку одинаковая.
struct MusicTileView: View {
    @ObservedObject var model: MusicModel
    let side: CGFloat
    let hidesTips: Bool
    let click: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        let state = model.state, scale = side / 48
        Button(action: click) {
            MusicArt(image: state.kind == .empty ? nil : model.artwork, side: side)
                .overlay(alignment: .bottom) { if state.kind == .playing, state.hasTime { line(state).frame(height: 2 * scale).padding(.horizontal, 5 * scale).padding(.bottom, 2 * scale) } }
                .overlay(alignment: .bottomTrailing) {
                    if state.kind == .paused || state.kind == .last {
                        Image(systemName: state.kind == .paused ? "pause.fill" : "play.fill").font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 18 * scale, height: 18 * scale).background(.black.opacity(0.66), in: Circle())
                            .padding(.trailing, 3 * scale).padding(.bottom, 5 * scale)
                    }
                }
                .opacity(state.kind == .last ? 0.55 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Музыка"))
        .accessibilityValue([MusicText.title(state), MusicText.subtitle(state)].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint(MusicText.press(state))
        .widgetMenu(isHidden: hidesTips) {
            Button(L("Настроить…"), action: edit)
            Divider()
            Button(L("Убрать с панели"), action: remove)
        }
    }

    /// Линия шириной в 38 точек: чаще раза в 5 с двигать её незачем.
    private func line(_ state: MusicState) -> some View {
        TimelineView(.periodic(from: .now, by: model.mode == .on ? 5 : 3600)) { context in
            MusicLine(share: state.share(at: context.date), done: model.artwork == nil ? .dsAccLine : Color(red: 0.784, green: 0.941, blue: 0.353),
                      rest: model.artwork == nil ? .dsOff : .white.opacity(0.33))
        }
        .accessibilityHidden(true)
    }
}

struct MusicLine: View {
    let share: Double
    let done: Color
    let rest: Color

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(rest)
                Capsule().fill(done).frame(width: box.size.width * min(max(share, 0), 1))
            }
        }
    }
}

/// Карточка при наведении.
struct MusicCardView: View {
    @ObservedObject var model: MusicModel
    static let width: CGFloat = 196

    var body: some View {
        let state = model.state
        VStack(spacing: DS.Space.s) {
            HStack(spacing: 10) {
                MusicArt(image: state.kind == .empty ? nil : model.artwork, side: 48).opacity(state.kind == .last ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(MusicText.title(state)).font(DS.Font.manrope(12, .heavy, relativeTo: .callout)).foregroundStyle(.dsText)
                    Text(MusicText.subtitle(state)).font(DS.Font.manrope(10, .semibold, relativeTo: .caption)).foregroundStyle(.dsMute)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if state.hasTime { MusicTimeView(model: model) }
            HStack(spacing: 14) {
                if state.hasTrack { small("backward.fill", L("Предыдущий")) { model.source?.previous() } }
                Button { model.source?.press() } label: {
                    Image(systemName: state.kind == .playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.dsAccInk)
                        .frame(width: 32, height: 32).background(Color.dsAcc, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MusicText.press(state))
                if state.hasTrack { small("forward.fill", L("Следующий")) { model.source?.next() } }
            }
        }
        .frame(width: Self.width)
        .widgetCard()
    }

    private func small(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(.dsText).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// Перемотка: нажать или потянуть.
private struct MusicTimeView: View {
    @ObservedObject var model: MusicModel
    @State private var dragged: Double?

    var body: some View {
        let state = model.state
        TimelineView(.periodic(from: .now, by: state.kind == .playing ? 1 : 3600)) { context in
            let share = dragged ?? state.share(at: context.date), position = share * state.duration
            VStack(spacing: 3) {
                MusicLine(share: share, done: .dsAccLine, rest: .dsOff).frame(height: 4).padding(.vertical, 4).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { dragged = Self.share($0.location.x) }.onEnded {
                        model.source?.seek(to: Self.share($0.location.x) * state.duration)
                        dragged = nil
                    })
                HStack {
                    Text(MusicState.time(position))
                    Spacer()
                    Text("−" + MusicState.time(state.duration - position))
                }
                .font(DS.Font.manrope(9, .bold, relativeTo: .caption2)).monospacedDigit().foregroundStyle(.dsMute)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Позиция"))
            .accessibilityValue(L("%@ из %@", MusicState.time(position), MusicState.time(state.duration)))
            .accessibilityAdjustableAction { direction in
                model.source?.seek(to: min(state.duration, max(0, position + (direction == .increment ? 15 : -15))))
            }
        }
    }

    private static func share(_ x: CGFloat) -> Double { min(max(x / MusicCardView.width, 0), 1) }
}

enum MusicText {
    static func title(_ state: MusicState) -> String { state.kind == .empty ? L("Ничего не играет") : state.title }

    static func subtitle(_ state: MusicState) -> String {
        switch state.kind {
        case .playing, .paused: return state.subtitle
        case .last: return L("Играло последним")
        case .empty: return L("Открыть плеер")
        }
    }

    /// Что сделает клик.
    static func press(_ state: MusicState) -> String {
        switch state.kind {
        case .playing: return L("Пауза")
        case .paused: return L("Играть")
        case .last: return L("Продолжить")
        case .empty: return L("Открыть плеер")
        }
    }
}
