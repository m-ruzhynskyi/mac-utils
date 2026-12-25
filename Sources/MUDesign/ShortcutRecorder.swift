import AppKit
import SwiftUI
import MUCore

/// Запись сочетания: нажмите кнопку, затем нужные клавиши (нужен ⌘, ⌥ или ⌃). Esc — отмена.
package struct ShortcutRecorder: View {
    package init(hotKey: LayoutHotKey, suspend: @escaping (Bool) -> Void = { _ in },
                 validate: @escaping (LayoutHotKey) -> String? = { _ in nil }, onChange: @escaping (LayoutHotKey) -> Void) {
        self.hotKey = hotKey
        self.suspend = suspend
        self.validate = validate
        self.onChange = onChange
    }

    package let hotKey: LayoutHotKey
    /// Пока идёт запись, старое сочетание нужно отключить, чтобы оно не сработало.
    package var suspend: (Bool) -> Void = { _ in }
    /// Почему сочетание нельзя сохранить (например, оно уже занято другой функцией Mac Utils); nil — можно.
    package var validate: (LayoutHotKey) -> String? = { _ in nil }
    package let onChange: (LayoutHotKey) -> Void

    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?
    /// Не мешает записи: сочетание сохраняется, под полем только предупреждение (например, оно занято «Клавишами Windows»).
    /// Считается по сохранённому сочетанию, поэтому пропадает, когда его сбросили или записали другое.
    private var warning: String? { recording ? nil : WinKeysConflict.warning(for: hotKey) }

    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    package var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: DS.Space.s) {
                if let hint {
                    Text(hint).font(DS.Font.rowSub).foregroundStyle(DS.Tone.warning.text)
                }
                Button {
                    recording ? stop() : start()
                } label: {
                    // Как кейкап: запись — рамка `accLine` и подсказка вместо сочетания.
                    Group {
                        if recording {
                            Text(L("Нажмите сочетание…")).font(DS.Font.caption).foregroundStyle(.dsAccText)
                        } else {
                            Keycap.label(hotKey.title, compact: false).foregroundStyle(.dsText)
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, DS.Space.m)
                    .frame(minWidth: 120)
                    .background(hovered && enabled ? Color.dsField.opacity(0.7) : Color.dsField,
                                in: RoundedRectangle(cornerRadius: DS.Radius.keycap - 1, style: .continuous))
                    .padding(EdgeInsets(top: 1, leading: 1, bottom: 3, trailing: 1))
                    .background(recording ? Color.dsAccLine : Color.dsLine,
                                in: RoundedRectangle(cornerRadius: DS.Radius.keycap, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: DS.Radius.keycap, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
                .onHover { hovered = $0 }
                .opacity(enabled ? 1 : DS.State.disabledOpacity)
                .help(recording ? L("Esc — отмена") : L("Нажмите и введите новое сочетание"))
                .accessibilityLabel(recording ? L("Нажмите сочетание") : Keycap.spoken(hotKey.keys))
                .accessibilityHint(L("Нажмите и введите новое сочетание"))
            }
            if let warning {
                Text(warning).font(DS.Font.rowSub).foregroundStyle(DS.Tone.warning.text)
            }
        }
        .onDisappear { stop() }
        // Окно настроек при закрытии не освобождается, onDisappear не приходит: без этого запись осталась бы включённой,
        // сочетание — снятым до перезапуска, а следующее нажатие в окнах Mac Utils записалось бы вместо него.
        .onScreen { visible in if !visible { stop() } }
        // Окно на виду, но щёлкнули в другую программу: клавиши сюда уже не приходят, а сочетание оставалось бы снятым.
        .onWindowResignKey { stop() }
    }

    private func start() {
        recording = true
        hint = nil
        ShortcutRecording.begin()
        suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stop()
                return nil
            }
            guard let key = LayoutHotKey(event: event) else {
                hint = L("Нужен ⌘, ⌥ или ⌃")
                return nil
            }
            if let problem = validate(key) {
                hint = problem
                return nil
            }
            onChange(key)
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            ShortcutRecording.end()
            suspend(false)
        }
    }
}
