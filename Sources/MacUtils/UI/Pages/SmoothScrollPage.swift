import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUSmoothScroll

// MARK: - Плавная прокрутка

struct SmoothScrollPage: View {
    @AppStorage(Pref.smoothScroll) private var enabled = true
    @AppStorage(Pref.smoothSpeed) private var speed = 1.0
    @AppStorage(Pref.smoothDuration) private var duration = 0.35
    @ObservedObject private var permissions = PermissionsModel.shared
    @ObservedObject private var service = SmoothScroll.shared

    var body: some View {
        SettingsPage(.smoothScroll,
                     subtitle: L("Колесо обычной мыши прокручивает плавно, как трекпад. Трекпад и Magic Mouse не затрагиваются."),
                     isOn: $enabled, toggleLabel: L("Плавная прокрутка")) {
            if enabled {
                ListCard { AccessibilityStatusRow(running: service.isRunning, readyText: L("Плавная прокрутка работает")) }
            }
            GroupLabel(L("Настройка"))
            ListCard {
                SliderRow(L("Скорость"), systemImage: "hare", value: $speed, in: 0.3...3) { String(format: "%.1f×", $0) }
                SliderRow(L("Плавность"), systemImage: "waveform.path", value: $duration, in: 0.1...0.9) { L("%@ с", String(format: "%.2f", $0)) }
            }
            .disabled(!enabled)
        }
    }
}
