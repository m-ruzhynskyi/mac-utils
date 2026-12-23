import AppKit
import MUCore

/// Что меню значка умеет делать с самой программой.
package enum DockAppAction: Equatable, Sendable { case hide, quit, forceQuit }

/// Команды программе из меню значка. Подменяются: тесты настоящие программы не закрывают и не прячут.
@MainActor
package struct DockAppControl {
    /// Чей это процесс сейчас: номер мог достаться другой программе, пока меню было открыто.
    package var bundleID: (pid_t) -> String?
    package var send: (DockAppAction, pid_t) -> Void
    package var quitSelf: () -> Void
    package var own: pid_t

    package init(own: pid_t = ProcessInfo.processInfo.processIdentifier, bundleID: @escaping (pid_t) -> String?,
                 send: @escaping (DockAppAction, pid_t) -> Void, quitSelf: @escaping () -> Void) {
        self.own = own; self.bundleID = bundleID; self.send = send; self.quitSelf = quitSelf
    }

    private nonisolated static let finder = "com.apple.finder"

    package static let system = DockAppControl(
        bundleID: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
        send: { action, pid in
            guard !AppEnvironment.isRunningTests, let app = NSRunningApplication(processIdentifier: pid) else { return }
            switch action {
            case .hide: app.hide()
            // Обычная просьба: о несохранённом программа спросит сама.
            case .quit: app.terminate()
            case .forceQuit: app.forceTerminate()
            }
        },
        quitSelf: { if !AppEnvironment.isRunningTests { AppTermination.terminate() } })

    /// Пункты для значка. Finder не завершаем; себя не прячем: вместе с окнами ушли бы панели и плашки Mac Utils.
    /// Незапущенная программа и та, чьи окна на «Скрытом экране», пунктов не получают — `pid` у них нет.
    package func actions(for item: DockItem) -> [DockAppAction] {
        guard let pid = item.pid, !item.isConcealed else { return [] }
        if pid == own { return [.quit] }
        return item.bundleID == Self.finder ? [.hide] : [.hide, .quit, .forceQuit]
    }

    package func perform(_ action: DockAppAction, _ item: DockItem) {
        guard let pid = item.pid, actions(for: item).contains(action) else { return }
        if pid == own { return quitSelf() }
        guard bundleID(pid) == item.bundleID else { return }
        send(action, pid)
    }
}
