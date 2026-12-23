import AppKit
import MUCore
import MUDesign

/// Очистка системной корзины через Finder: сначала вопрос человеку, потом разрешение macOS, потом сама очистка.
/// Все обращения наружу подменяются: тесты настоящую корзину не очищают.
@MainActor
package final class DockTrashEmptier {
    package enum Question: Equatable, Sendable {
        /// Очистить безвозвратно?
        case confirm
        /// Нет разрешения управлять Finder: открыть настройки?
        case denied
    }

    package enum Permission: Equatable, Sendable { case granted, denied, unavailable }

    package struct Access {
        /// Показать вопрос; true — человек согласился. Второе — окно вопроса, пока оно открыто.
        package var ask: @MainActor (Question, @MainActor (NSWindow?) -> Void) -> Bool
        /// Можно ли управлять Finder; macOS вправе показать запрос.
        package var permission: @MainActor () async -> Permission
        /// Очистить; false — Finder отказал.
        package var empty: @MainActor () async -> Bool
        package var openSettings: @MainActor () -> Void
        package var failed: @MainActor () -> Void

        package init(ask: @escaping @MainActor (Question, @MainActor (NSWindow?) -> Void) -> Bool, permission: @escaping @MainActor () async -> Permission,
                     empty: @escaping @MainActor () async -> Bool, openSettings: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) {
            self.ask = ask; self.permission = permission; self.empty = empty; self.openSettings = openSettings; self.failed = failed
        }
    }

    private let access: Access
    private var isBusy = false
    /// Окно вопроса: из трансляции его убирают вместе с панелями.
    private(set) var window: NSWindow?

    package init(access: Access? = nil) { self.access = access ?? .system }

    /// `isLive` — идёт трансляция: вопрос увидели бы зрители, поэтому не спрашиваем и ничего не делаем.
    package func run(state: () -> DockTrashState, isLive: () -> Bool) async {
        guard !isBusy, !isLive(), state() == .full else { return }
        isBusy = true
        defer { isBusy = false }
        guard ask(.confirm) else { return }
        switch await access.permission() {
        case .granted:
            if await !access.empty() { access.failed() }
        case .denied:
            if !isLive(), ask(.denied) { access.openSettings() }
        case .unavailable:
            access.failed()
        }
    }

    private func ask(_ question: Question) -> Bool {
        defer { window = nil }
        return access.ask(question) { window = $0 }
    }
}

extension DockTrashEmptier.Access {
    private nonisolated static let finder = "com.apple.finder"

    package static let system = DockTrashEmptier.Access(
        ask: { question, opened in
            guard ScreenOutput.mayShow("Dock: очистка корзины") else { return false }
            let alert = DockTrashEmptier.alert(question)
            opened(alert.window)
            ScreenOutput.activateApp()
            return alert.runModal() == .alertFirstButtonReturn
        },
        permission: {
            guard !AppEnvironment.isRunningTests else { return .unavailable }
            // Запрос ждёт ответа человека — не на главном потоке.
            return await Task.detached {
                let target = NSAppleEventDescriptor(bundleIdentifier: finder)
                guard let address = target.aeDesc else { return .unavailable }
                return DockTrashEmptier.permission(AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, true))
            }.value
        },
        empty: {
            guard !AppEnvironment.isRunningTests else { return false }
            // Большая корзина очищается минутами: ждём в стороне от главного потока.
            return await Task.detached {
                // Finder: команда `empty` (класс «fndr», код «empt»).
                let event = NSAppleEventDescriptor(eventClass: 0x666E_6472, eventID: 0x656D_7074, targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: finder),
                                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                let code: Int
                do {
                    let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 600)
                    code = Int(reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0)
                } catch { code = (error as NSError).code }
                Log.window.info("Dock: очистка корзины, код \(code)")
                return DockTrashEmptier.isAccepted(code)
            }.value
        },
        openSettings: { Permissions.open(.automation) },
        failed: { Toast.show(L("Не удалось очистить корзину"), symbol: "exclamationmark.triangle.fill", tint: .orange) })
}

extension DockTrashEmptier {
    package nonisolated static func permission(_ status: OSStatus) -> Permission {
        switch Int(status) {
        case Int(noErr): .granted
        case errAEEventNotPermitted, errAEEventWouldRequireUserConsent: .denied
        default: .unavailable
        }
    }

    /// Не ошибки: Finder ещё чистит (ответ не дождались) или человек остановил его сам.
    package nonisolated static func isAccepted(_ code: Int) -> Bool { [Int(noErr), errAETimeout, Int(userCanceledErr)].contains(code) }

    static func alert(_ question: Question) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch question {
        case .confirm:
            alert.messageText = L("Очистить Корзину безвозвратно?")
            alert.informativeText = L("Всё, что в ней лежит, в том числе на внешних дисках, будет удалено навсегда. Отменить это нельзя.")
            alert.addButton(withTitle: L("Очистить Корзину")).hasDestructiveAction = true
        case .denied:
            alert.messageText = L("Нет разрешения управлять Finder")
            alert.informativeText = L("Корзину очищает Finder. Разрешите Mac Utils управлять им: Системные настройки → Конфиденциальность и безопасность → Автоматизация. Потом повторите очистку.")
            alert.addButton(withTitle: L("Открыть настройки"))
        }
        alert.addButton(withTitle: L("Отмена"))
        return alert
    }
}
