import AppKit
import Combine
import MUDock
import MUMusic

/// Музыка для панели Dock: тот же помощник, что у вкладки «Музыка», но только музыкальные плееры — без звука браузера,
/// мессенджеров и видео. Помощника держим, только пока виджет на панели; сам плеер отсюда не запускается.
@MainActor
final class DockMusicGlue: MusicSource {
    static let shared = DockMusicGlue()
    /// l10n: data — bundle id. Первый — главный.
    static let players = ["com.apple.Music", "com.spotify.client"]
    /// Какие из них открыты. Подменяется в тестах.
    private let running: () -> [String]
    private let show: (String) -> Void
    private var launches: AnyCancellable?
    private let makePlayer: () -> NowPlaying
    /// До первого показа виджета плеера нет: он читает с диска прошлую обложку.
    private lazy var player = makePlayer()
    private var isAttached = false
    private var isUsed = false
    private var changes: AnyCancellable?

    init(running: @escaping () -> [String] = DockMusicGlue.openPlayers, show: @escaping (String) -> Void = DockMusicGlue.showPlayer,
         player: @escaping () -> NowPlaying = { .shared }) {
        (self.running, self.show) = (running, show)
        makePlayer = player
    }

    static func openPlayers() -> [String] {
        players.filter { NSRunningApplication.runningApplications(withBundleIdentifier: $0).contains { !$0.isTerminated } }
    }

    /// Окно открытого плеера — вперёд, как щелчок по значку в Dock.
    static func showPlayer(_ bundle: String) {
        guard openPlayers().contains(bundle), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    var isRunning: Bool { !running().isEmpty }

    func watchPlayer(_ onChange: @escaping @MainActor () -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        launches = center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .filter { Self.players.contains(($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? "") }
            .receive(on: DispatchQueue.main).sink { _ in MainActor.assumeIsolated(onChange) }
    }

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

    var state: MusicState { Self.state(track: player.track, last: player.last, running: running()) }
    var artwork: NSImage? {
        switch state.kind {
        case .playing, .paused: player.artwork
        case .last: player.lastArtwork
        case .empty: nil
        }
    }

    /// Играет другая программа — для виджета тишина: и «продолжить» досталось бы ей.
    static func state(track: NowPlaying.Track?, last: NowPlaying.Track?, running: [String]) -> MusicState {
        guard let track else {
            return last.flatMap { running.contains($0.bundle) ? MusicState(kind: .last, title: $0.title) : nil } ?? MusicState()
        }
        guard running.contains(track.bundle) else { return MusicState() }
        return MusicState(kind: track.playing ? .playing : .paused, title: track.title, subtitle: track.artist.isEmpty ? track.app : track.artist,
                          duration: track.duration, elapsed: track.elapsed, receivedAt: track.receivedAt)
    }

    func press() {
        switch state.kind {
        case .playing, .paused: player.toggle()
        // Помощник не запустился: команду отправить некому, остаётся открыть программу.
        case .last: player.failed ? showOpen(player.last?.bundle) : player.resumeLast()
        case .empty: showOpen(nil)
        }
    }

    private func showOpen(_ bundle: String?) {
        if let bundle = bundle ?? running().first { show(bundle) }
    }

    // Пока карточка открыта, играть могла начать другая программа: команда досталась бы ей.
    func previous() { if state.hasTrack { player.previous() } }
    func next() { if state.hasTrack { player.next() } }
    func seek(to seconds: Double) { if state.hasTrack { player.seek(to: seconds) } }
}
