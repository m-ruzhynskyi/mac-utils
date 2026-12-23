import AppKit
import Combine
import MUDock
import MUMusic

/// Музыка для панели Dock: тот же плеер, что во вкладке «Музыка». Помощника держим, только пока виджет на панели.
@MainActor
final class DockMusicGlue: MusicSource {
    static let shared = DockMusicGlue()
    private let makePlayer: () -> NowPlaying
    /// До первого показа виджета плеера нет: он читает с диска прошлую обложку.
    private lazy var player = makePlayer()
    private var isAttached = false
    private var isUsed = false
    private var changes: AnyCancellable?

    init(player: @escaping () -> NowPlaying = { .shared }) { makePlayer = player }

    func watch(_ mode: MusicModel.Mode, onChange: @escaping @MainActor () -> Void) {
        guard mode != .off || isUsed else { return }
        isUsed = mode != .off
        if (mode == .on) != isAttached {
            isAttached = mode == .on
            isAttached ? player.attach() : player.detach()
        }
        // Без минуты ожидания: виджет убрали или Dock выключили.
        if mode == .off { player.stopIfUnused() }
        // Издатель сообщает до изменения, поэтому читаем на следующем проходе.
        changes = mode == .on ? player.objectWillChange.receive(on: DispatchQueue.main).sink { MainActor.assumeIsolated(onChange) } : nil
    }

    var state: MusicState { Self.state(track: player.track, last: player.last) }
    var artwork: NSImage? { player.track == nil ? player.lastArtwork : player.artwork }

    static func state(track: NowPlaying.Track?, last: NowPlaying.Track?) -> MusicState {
        guard let track else { return last.map { MusicState(kind: .last, title: $0.title) } ?? MusicState() }
        return MusicState(kind: track.playing ? .playing : .paused, title: track.title, subtitle: track.artist.isEmpty ? track.app : track.artist,
                          duration: track.duration, elapsed: track.elapsed, receivedAt: track.receivedAt)
    }

    func press() {
        switch state.kind {
        case .playing, .paused: player.toggle()
        // Помощник не запустился: команду отправить некому, остаётся открыть программу.
        case .last: player.failed ? player.openLastApp() : player.resumeLast()
        case .empty: player.openPreferredPlayer()
        }
    }

    func previous() { player.previous() }
    func next() { player.next() }
    func seek(to seconds: Double) { player.seek(to: seconds) }
}
