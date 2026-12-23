import AppKit
import SwiftUI
import UserNotifications
import MUCore
import MUDesign

/// Чем кончился просмотр. Relay шлёт `ended` и на «Завершить», и когда ведущий не вернулся за 45 с; разница видна по
/// `reconnecting` перед ним. Остального relay не сообщает, поэтому и текст говорит только то, что известно точно.
package enum ShareViewerEnding: Equatable {
    /// Ведущий закончил сам — окно просмотра закрывается.
    case finished
    /// Связь пропала у ведущего, и он не вернулся.
    case hostLost
    /// Попытки кончились, а ID не в эфире: закончили или пропала связь — не различить.
    case notLive
    /// До сервера не достучались.
    case noServer
    /// Сервер ответил, но работать не может: исчерпан дневной лимит или сбой.
    case dailyLimit
    case serverDown
    case declined
    /// Прочее, что имеет смысл повторить (лимит, проверка ключа по времени): текст — из сообщения.
    case failed

    package static func onEnded(hostReconnecting: Bool) -> Self { hostReconnecting ? .hostLost : .finished }

    /// Подключиться не вышло (сразу или после всех попыток). `status` — HTTP-код отказа, nil или 0 — ответа не было.
    package static func onFailure(status: Int?) -> Self {
        switch status {
        case 404: return .notLive
        // 101 — сервер принял соединение, и оно оборвалось потом.
        case nil, 0, 101: return .noServer
        case ShareQuota.status: return .dailyLimit
        case .some(500...599): return .serverDown
        default: return .failed
        }
    }

    /// Ошибка relay, которую новая попытка может исправить; остальные (ID занят, нужна новая версия) — нет.
    package static func onError(code: String) -> Self? {
        ["rate-limited", "auth-timeout"].contains(code) ? .failed : nil
    }

    package var title: String {
        switch self {
        case .finished: return L("Трансляция закончилась")
        case .hostLost: return L("Связь оборвалась")
        case .notLive: return L("Сейчас экран не показывают")
        case .noServer: return L("Нет связи с сервером")
        case .dailyLimit, .serverDown: return L("Сервер трансляций недоступен")
        case .declined: return L("Вам не разрешили смотреть")
        case .failed: return L("Не удалось подключиться")
        }
    }

    package func detail(name: String) -> String? {
        switch self {
        case .finished: return L("%@ больше не показывает экран.", name)
        case .hostLost: return L("%@: связь пропала и не вернулась за 45 секунд.", name)
        case .notLive: return L("Трансляция закончена или на той стороне пропала связь.")
        case .noServer: return L("Проверьте интернет или VPN на этом компьютере.")
        case .dailyLimit: return ShareQuota.message()
        case .serverDown: return L("Он временно не работает. Попробуйте позже.")
        case .declined: return L("Запрос отклонён или остался без ответа.")
        case .failed: return nil
        }
    }

    package var retryTitle: String { self == .declined ? L("Попросить ещё раз") : L("Подключиться снова") }
}

/// Сообщение, когда окна просмотра не видно: уведомление macOS, если разрешение уже есть (сами его не просим), иначе —
/// уведомление Mac Utils.
@MainActor
package enum ShareNotice {
    package static func show(_ title: String, detail: String?, action: Toast.Action?) {
        Task {
            // Вне .app (тесты) центра уведомлений нет — обращение к нему роняет процесс.
            if Bundle.main.bundleURL.pathExtension == "app" {
                let center = UNUserNotificationCenter.current()
                if await center.notificationSettings().authorizationStatus == .authorized {
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = detail ?? ""
                    if (try? await center.add(UNNotificationRequest(identifier: "share-viewer", content: content, trigger: nil))) != nil { return }
                }
            }
            Toast.show(title, symbol: "dot.radiowaves.left.and.right", tint: .orange, action: action, detail: detail, duration: 8)
        }
    }
}

/// Трансляция остановилась не по воле ведущего: индикатор эфира уже пропал, причина — поверх экрана.
@MainActor
enum ShareStoppedPanel {
    private static var panel: NSPanel?

    static func show(_ note: ShareNote, restart: @escaping () -> Void) {
        hide()
        let host = FirstMouseHostingView(rootView: ShareStoppedCard(reason: note.text, restart: { hide(); restart() }, close: { hide() }))
        let size = host.fittingSize
        let panel = HUDPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        if let frame = (NSScreen.withMouse ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 60))
        }
        panel.orderFrontRegardlessOnScreen()
        self.panel = panel
    }

    static func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

package struct ShareStoppedCard: View {
    package let reason: String
    package let restart: () -> Void
    package let close: () -> Void

    package init(reason: String, restart: @escaping () -> Void, close: @escaping () -> Void) {
        self.reason = reason
        self.restart = restart
        self.close = close
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Трансляция остановилась")).font(DS.Font.dialogTitle).foregroundStyle(.dsText)
            VStack(alignment: .leading, spacing: 2) {
                Text(reason)
                Text(L("Зрители ваш экран больше не видят."))
            }
            .font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.s) {
                Button(L("Начать снова"), action: restart).buttonStyle(.graphite(.primary, size: .compact))
                    .help(L("Тот же экран и тот же ID; зрители подключаются заново"))
                Button(L("Закрыть"), action: close).buttonStyle(.graphite(.secondary, size: .compact))
            }
        }
        .frame(width: 380, alignment: .leading)
        .padding(DS.Space.l)
        .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
