import AppKit
import Combine
import MUCore
import MUDesign
import MUPCStatus
import SwiftUI

/// Строка передачи файлов на плашке (pc-files §6.4): «Фото.zip → «Отчёты» · 2 из 3 · 38 МБ/с · ~1 мин». Пока она есть,
/// плашка видна без наведения. Заполняет передача файлов (модуль от неё не зависит).
@MainActor
package final class StreamFileLine: ObservableObject {
    package struct Line: Equatable {
        package var text: String
        /// 0…1; nil — неизвестно (ждём ПК).
        package var fraction: Double?
        package var cancellable: Bool
        package init(text: String, fraction: Double?, cancellable: Bool) { self.text = text; self.fraction = fraction; self.cancellable = cancellable }
    }
    package static let shared = StreamFileLine()
    @Published package var line: Line?
    package var onCancel: (() -> Void)?
    package init() {}
}

/// Плашка у верхнего края стрима (доска «Рабочий стол ПК»): точка, «Рабочий ПК · пресет 2560×1664 · пинг 18 мс»,
/// «На другой монитор», «Отключиться». К/с и задержки нет: Moonlight их наружу не отдаёт.
package struct StreamBar: View {
    @ObservedObject var monitor: PCStatusMonitor
    @ObservedObject var session: DesktopSession
    @ObservedObject var files = StreamFileLine.shared
    var moveAvailable: Bool
    var onMove: () -> Void
    var onDisconnect: () -> Void

    package init(monitor: PCStatusMonitor, session: DesktopSession, moveAvailable: Bool, onMove: @escaping () -> Void, onDisconnect: @escaping () -> Void) {
        self.monitor = monitor; self.session = session; self.moveAvailable = moveAvailable; self.onMove = onMove; self.onDisconnect = onDisconnect
    }

    package static func text(name: String, preset: MoonlightPreset?, pingMs: Int?) -> String {
        var parts = [name]
        if let preset { parts.append(L("пресет %@", "\(preset.width)×\(preset.height)")) }
        if let pingMs { parts.append(L("пинг %lld мс", pingMs)) }
        return parts.joined(separator: " · ")
    }

    /// Точка: основной ПК — по монитору; другой — зелёная, только если его строка на связи, иначе (и пока неизвестно) серая.
    package static func dotState(main: Bool, monitor: PCState, other: Bool?) -> PCState {
        if main { return monitor }
        return other == true ? .online : .checking
    }

    package var body: some View {
        HStack(spacing: 10) {
            // Стрим другого ПК (из его строки во вкладке «ПК»): его имя и состояние по строке; пинга монитор о нём не знает.
            let main = session.activeIsMain
            Circle().fill(Color(nsColor: PCStatusItem.dotColor(Self.dotState(main: main, monitor: monitor.state, other: session.otherReachable))))
                .frame(width: 8, height: 8).accessibilityHidden(true)
            Text(Self.text(name: (main ? monitor.target?.name : session.activeTarget?.name) ?? L("ПК"), preset: session.activePreset,
                           pingMs: main ? monitor.pingMs : nil))
                .font(DS.Font.manrope(13, .bold, relativeTo: .callout))
                .foregroundStyle(Color(white: 0.93))
                .monospacedDigit()
                .lineLimit(1)
            if let line = files.line {
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(line.text)
                        .font(DS.Font.manrope(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(Color(white: 0.93))
                        .monospacedDigit()
                        .lineLimit(1)
                    if let fraction = line.fraction {
                        ProgressView(value: min(1, max(0, fraction))).progressViewStyle(.linear).tint(Color(red: 0.43, green: 0.6, blue: 0))
                            .frame(width: 220)
                            .accessibilityHidden(true)
                    }
                }
                if line.cancellable {
                    Button(L("Отменить"), action: { files.onCancel?() }).buttonStyle(StreamBarButton(destructive: false))
                }
            }
            if moveAvailable {
                Button(L("На другой монитор"), action: onMove).buttonStyle(StreamBarButton(destructive: false))
            }
            Button(session.disconnecting ? L("Отключаюсь…") : L("Отключиться"), action: onDisconnect)
                .buttonStyle(StreamBarButton(destructive: true))
                .disabled(session.disconnecting)
        }
        .padding(.vertical, 7)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .background(Capsule().fill(Color(red: 0.08, green: 0.09, blue: 0.10)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        .padding(10)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Плашка стрима"))
    }
}

/// Тёмные кнопки плашки: «Отключиться» — красным текстом.
private struct StreamBarButton: ButtonStyle {
    var destructive: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Font.manrope(12, .bold, relativeTo: .caption))
            .foregroundStyle(destructive ? Color(red: 1, green: 0.48, blue: 0.42) : Color(white: 0.93))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: 0.12, green: 0.14, blue: 0.16)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.16, green: 0.18, blue: 0.22)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Когда показывать плашку: курсор у верхнего края окна стрима (полоса 6 pt); прячется, когда курсор ушёл
/// ниже плашки на 40 pt или из окна. Чистая функция.
package enum StreamOverlayRule {
    package static let edge: CGFloat = 6
    package static let slack: CGFloat = 40

    package static func shouldShow(cursor: CGPoint, window: CGRect, bar: CGRect?, visible: Bool) -> Bool {
        guard window.insetBy(dx: -1, dy: -1).contains(cursor) else {
            return visible && (bar?.insetBy(dx: -slack, dy: -slack).contains(cursor) ?? false)
        }
        if cursor.y >= window.maxY - edge { return true }
        guard visible, let bar else { return false }
        return cursor.y >= bar.minY - slack
    }
}

/// Панель плашки: следит за курсором, пока впереди Moonlight; не берёт фокус и не мешает стриму.
@MainActor
package final class StreamOverlay {
    private let monitor: PCStatusMonitor
    private let session: DesktopSession
    private let moonlight: MoonlightControlling
    private var panel: NSPanel?
    private var host: FirstMouseHostingView<StreamBar>?
    /// Сколько мониторов было при прошлом показе: подключили второй — появляется «На другой монитор».
    private var screenCount = 0
    private var timer: Timer?
    private var visible = false

    package var onDisconnect: (() -> Void)?

    package init(monitor: PCStatusMonitor, session: DesktopSession, moonlight: MoonlightControlling) {
        self.monitor = monitor; self.session = session; self.moonlight = moonlight
    }

    /// Следить, пока Moonlight открыт (раз в 0,15 с, только положение курсора — без событий клавиатуры).
    package func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    package func stop() {
        timer?.invalidate(); timer = nil
        hide()
    }

    private func tick() {
        guard moonlight.isRunning,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == MoonlightApp.bundleID,
              let window = moonlight.overlayFrame() else { return hide() }
        // Идёт передача файлов — плашка видна и без наведения (прогресс над стримом).
        let show = StreamFileLine.shared.line != nil
            || StreamOverlayRule.shouldShow(cursor: NSEvent.mouseLocation, window: window, bar: panel?.frame, visible: visible)
        show ? present(over: window) : hide()
    }

    private func present(over window: CGRect) {
        let panel = self.panel ?? makePanel()
        if NSScreen.screens.count != screenCount {
            screenCount = NSScreen.screens.count
            host?.rootView = bar()
        }
        let size = host?.fittingSize ?? panel.contentView?.fittingSize ?? panel.frame.size
        panel.setFrame(CGRect(x: window.midX - size.width / 2, y: window.maxY - size.height, width: size.width, height: size.height), display: true)
        if !visible {
            panel.orderFrontRegardlessOnScreen("Плашка стрима")
            visible = true
        }
    }

    private func hide() {
        guard visible else { return }
        panel?.orderOut(nil)
        visible = false
    }

    private func bar() -> StreamBar {
        StreamBar(monitor: monitor, session: session, moveAvailable: NSScreen.screens.count > 1,
                  onMove: { [weak self] in _ = self?.session.moveToNextScreen() },
                  onDisconnect: { [weak self] in self?.hide(); self?.onDisconnect?() })
    }

    private func makePanel() -> NSPanel {
        screenCount = NSScreen.screens.count
        let host = FirstMouseHostingView(rootView: bar())
        self.host = host
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.contentView = host
        self.panel = panel
        return panel
    }
}
