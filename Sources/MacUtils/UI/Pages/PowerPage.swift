import SwiftUI
import MUDesign
import MUPower

// MARK: - Свет дома

/// Настройки «Свет дома»: данные — от power-bot на Pi, показ — в панели значка ПК.
struct PowerPage: View {
    @ObservedObject private var service = PowerGlue.service
    @AppStorage(PowerPrefs.enabled) private var enabled = false

    var body: some View {
        SettingsPage(.homeLight, subtitle: SettingsSection.homeLight.subtitle,
                     isOn: Binding(get: { enabled }, set: { PowerGlue.service.setEnabled($0) })) {
            PowerSettingsView(service: service)
        }
    }
}
