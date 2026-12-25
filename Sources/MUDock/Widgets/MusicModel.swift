import AppKit
import Foundation

/// Что показывает «Музыка»: играет, пауза, тишина — с прошлым треком или без него.
package struct MusicState: Equatable, Sendable {
    package enum Kind: Sendable { case playing, paused, last, empty }
    package var kind = Kind.empty
    package var title = ""
    /// Исполнитель, а если его нет — программа.
    package var subtitle = ""
    /// 0 — неизвестно (эфир): линии и времени нет.
    package var duration: Double = 0
    package var elapsed: Double = 0
    package var receivedAt = Date.distantPast

    package init(kind: Kind = .empty, title: String = "", subtitle: String = "", duration: Double = 0, elapsed: Double = 0, receivedAt: Date = .distantPast) {
        (self.kind, self.title, self.subtitle, self.duration, self.elapsed, self.receivedAt) = (kind, title, subtitle, duration, elapsed, receivedAt)
    }

    package var hasTrack: Bool { kind == .playing || kind == .paused }
    package var hasTime: Bool { hasTrack && duration > 0 }

    package func position(at date: Date) -> Double {
        max(0, min(duration, elapsed + (kind == .playing ? date.timeIntervalSince(receivedAt) : 0)))
    }

    /// Тот же трек идёт как шёл: плеер сообщает о нём раз в секунду, перерисовывать нечего.
    package func continues(_ old: MusicState, at date: Date) -> Bool {
        var same = self
        (same.elapsed, same.receivedAt) = (old.elapsed, old.receivedAt)
        return same == old && abs(position(at: date) - old.position(at: date)) < 1.5
    }

    package func share(at date: Date) -> Double { hasTime ? position(at: date) / duration : 0 }

    package static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Откуда берётся музыка: подключает приложение, модуль Dock о плеере не знает.
@MainActor
package protocol MusicSource: AnyObject {
    /// Музыкальный плеер открыт. Закрыт — плитки на панели нет.
    var isRunning: Bool { get }
    /// Плеер открыли или закрыли.
    func watchPlayer(_ onChange: @escaping @MainActor () -> Void)
    var state: MusicState { get }
    var artwork: NSImage? { get }
    func watch(_ mode: MusicModel.Mode, onChange: @escaping @MainActor () -> Void)
    /// Пауза, продолжить, вернуть прошлое или показать окно плеера — смотря что сейчас. Закрытый плеер не запускает.
    func press()
    func previous()
    func next()
    func seek(to seconds: Double)
}

/// «Музыка» на панели: одна на все экраны.
@MainActor
package final class MusicModel: ObservableObject {
    /// `off` — виджета нет или Dock выключен: помощник остановлен сразу. `idle` — панель спряталась, вот-вот вернётся.
    package enum Mode: Sendable { case off, idle, on }

    @Published package private(set) var state = MusicState()
    @Published package private(set) var artwork: NSImage?
    /// Панель видна: линия трека движется, только пока на неё можно посмотреть.
    @Published package private(set) var mode = Mode.off
    package private(set) var isRunning = false
    package weak var source: MusicSource? {
        didSet {
            source?.watchPlayer { [weak self] in self?.readPlayer() }
            readPlayer()
        }
    }
    var changed: @MainActor () -> Void = {}
    /// Плеер открыли или закрыли: плитка появляется или уходит.
    var runningChanged: @MainActor () -> Void = {}

    package init() {}

    package func watch(_ next: Mode) {
        guard next != mode, let source else { return }
        mode = next
        source.watch(next) { [weak self] in self?.read() }
        if next == .on { read() }
    }

    private func readPlayer() {
        let next = source?.isRunning == true
        guard next != isRunning else { return }
        isRunning = next
        // Откроют снова — прошлый трек не мелькнёт.
        if !next { (state, artwork) = (MusicState(), nil) }
        runningChanged()
    }

    private func read() {
        guard let source else { return }
        let next = source.state
        if next != state, !next.continues(state, at: Date()) { state = next }
        if source.artwork !== artwork { artwork = source.artwork }
        changed()
    }
}
