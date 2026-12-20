import Combine
import Foundation

/// Встроенный «Рабочий стол ПК»: MU Stream — отдельная программа под GPL-3.0 внутри Mac Utils.app
/// (`Contents/Helpers/MU Stream.app`). Mac Utils только запускает её процесс с `--control` и говорит строками JSON
/// (`StreamWire`); ни кода, ни памяти, ни кадров общих нет.
///
/// Значок MU Stream в Dock и ⌘Tab есть, пока идёт сеанс: процесс запускается вместе с подключением и завершается
/// командой `quit`, когда окно сеанса закрыто (`closed`). Канал оборвался (Mac Utils завершилась) — MU Stream выходит сама.
@MainActor
package final class StreamComponent: ObservableObject {
    /// Путь внутри Mac Utils.app.
    package static let helperPath = "Contents/Helpers/MU Stream.app"
    package static let executableName = "MUStream"

    @Published package private(set) var state = StreamWire.State.idle
    @Published package private(set) var stats: StreamWire.Stats?
    /// Процесс запущен (значок в Dock есть).
    @Published package private(set) var isRunning = false

    /// События для приложения: тосты (`notice`), «Отключиться» (`disconnectRequested`), конец сеанса.
    package var onEvent: ((StreamWire.Event) -> Void)?

    private let executable: URL?
    private let log: (String) -> Void
    private var process: Process?
    private var input: FileHandle?
    private var lines = StreamWire.Lines()

    /// `executable` nil — компонента нет (сборка без MU Stream): встроенный вариант недоступен.
    package init(executable: URL? = StreamComponent.bundled(), log: @escaping (String) -> Void = { _ in }) {
        self.executable = executable
        self.log = log
    }

    /// Исполняемый файл MU Stream в этой Mac Utils.app; nil — его нет.
    package nonisolated static func bundled(in bundle: URL = Bundle.main.bundleURL) -> URL? {
        let url = bundle.appending(path: helperPath).appending(path: "Contents/MacOS").appending(path: executableName)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    package var isAvailable: Bool { executable != nil }

    /// Папка лицензий MU Stream и её составных частей (GPL-3.0 требует показать их).
    package var licensesFolder: URL? {
        executable.map { $0.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Licenses") }
    }

    /// Подключиться (идёт сеанс — MU Stream сама завершит его и подключится заново в том же окне).
    @discardableResult
    package func connect(host: String, settings: StreamWire.Settings) -> Bool {
        guard ensureRunning() else { return false }
        return send(.connect(host: host, settings: settings))
    }

    package func show() { if isRunning { send(.show) } }

    package func disconnect() { if isRunning { send(.disconnect) } }

    /// Завершить процесс: значок пропадает из Dock. Сама MU Stream перед выходом закрывает сеанс.
    package func quit() {
        guard isRunning else { return }
        send(.quit)
        // Не вышла за 8 с (MU Stream ждёт сеть до 5 с) — завершить.
        let mine = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, let mine, mine === self.process, mine.isRunning else { return }
            self.log("MU Stream не вышла за 8 с — завершаю")
            mine.terminate()
        }
    }

    // MARK: Процесс

    private func ensureRunning() -> Bool {
        if isRunning { return true }
        guard let executable else { return false }
        let process = Process(), toChild = Pipe(), fromChild = Pipe()
        process.executableURL = executable
        process.arguments = ["--control"]
        process.standardInput = toChild
        process.standardOutput = fromChild
        process.standardError = FileHandle.nullDevice
        // Запись в закрытый канал (MU Stream упала) не должна посылать Mac Utils SIGPIPE.
        _ = fcntl(toChild.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(ended, status: status) } }
        }
        fromChild.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(data) } }
        }
        do {
            try process.run()
        } catch {
            log("MU Stream не запустилась: \(error.localizedDescription)")
            fromChild.fileHandleForReading.readabilityHandler = nil
            return false
        }
        self.process = process
        input = toChild.fileHandleForWriting
        lines = StreamWire.Lines()
        isRunning = true
        state = .idle
        stats = nil
        log("MU Stream запущена")
        return true
    }

    @discardableResult
    private func send(_ command: StreamWire.Command) -> Bool {
        guard let input else { return false }
        do {
            try input.write(contentsOf: command.line + Data([0x0A]))
            return true
        } catch {
            log("MU Stream не принимает команды: \(error.localizedDescription)")
            return false
        }
    }

    private func received(_ data: Data) {
        // Хвост вывода уже завершившегося процесса не возвращает состояние назад.
        guard isRunning else { return }
        for line in lines.append(data) {
            guard let event = StreamWire.Event(line: line) else { continue }
            switch event {
            case let .state(new):
                state = new
                if !new.isActive { stats = nil }
            case let .stats(new): stats = new
            case .closed:
                // Окно сеанса закрыто — значок больше не нужен.
                quit()
            case .hello, .notice, .disconnectRequested: break
            }
            onEvent?(event)
        }
    }

    private func exited(_ ended: Process, status: Int32) {
        guard ended === process else { return }
        process = nil
        try? input?.close()
        input = nil
        isRunning = false
        stats = nil
        if case .ended = state {} else { state = .ended(reason: "exited", message: nil) }
        log("MU Stream завершилась (код \(status))")
        onEvent?(.closed)
    }
}
