import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUWellbeing
import MUScreenShare
import MUTextEditor

// MARK: - Перерывы и тёплый экран

struct WellbeingPage: View {
    @AppStorage(Pref.breakReminder) private var breaks = false
    @AppStorage(Pref.breakInterval) private var interval = 45
    @AppStorage(Pref.breakDuration) private var duration = 20
    @AppStorage(Pref.warmScreen) private var warm = false
    @AppStorage(Pref.warmStrength) private var strength = 0.5
    @AppStorage(Pref.warmExternalStrength) private var externalStrength = 0.5
    @AppStorage(Pref.warmFrom) private var from = 21
    @AppStorage(Pref.warmTo) private var to = 7
    @AppStorage(Pref.warmMode) private var warmMode = "schedule"
    @AppStorage(Pref.warmManualOn) private var manualOn = false
    @ObservedObject private var reminder = BreakReminder.shared
    @ObservedObject private var screen = WarmScreen.shared

    private var warmStatus: String {
        !warm ? L("Выключен") : screen.currentLevel > 0 ? L("Сейчас включён: %lld %%", Int(screen.currentLevel * 100))
            : warmMode == "manual" ? L("Сейчас выключен") : L("Включится в %@", String(format: "%02d:00", from))
    }

    var body: some View {
        SettingsPage(.wellbeing) {
            GroupLabel(L("Не засыпать"))
            ListCard { KeepAwakeTicker() }
            Footnote(KeepAwakeRow.note + " " + L("Выключено при каждом запуске приложения; быстро: значок в строке меню (правая кнопка) или macutils://keep-awake."))
            GroupLabel(L("Напоминание о перерыве"))
            ListCard {
                ToggleRow(L("Напоминать о перерыве"),
                          subtitle: L("Каждые N минут работы — мягкий экран «встаньте, посмотрите вдаль». Если вы сами отошли от компьютера на 5 минут, отсчёт начнётся заново."),
                          systemImage: "eyes", isOn: $breaks)
                Row(L("Каждые"), systemImage: "timer") {
                    Picker(L("Каждые"), selection: $interval) {
                        ForEach([20, 30, 45, 60, 90], id: \.self) { Text(L("%lld мин", $0)).tag($0) }
                    }
                    .graphitePicker()
                }
                .disabled(!breaks)
                Row(L("Длительность"), systemImage: "hourglass") {
                    Picker(L("Длительность"), selection: $duration) {
                        ForEach([20, 30, 60, 120, 300], id: \.self) { Text($0 < 60 ? L("%lld с", $0) : L("%lld мин", $0 / 60)).tag($0) }
                    }
                    .graphitePicker()
                }
                .disabled(!breaks)
                Row(breaks ? L("Работаете без перерыва: %lld мин", reminder.workedMinutes) : L("Выключен"), systemImage: "figure.walk") {
                    Button(L("Показать сейчас")) { reminder.show() }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            GroupLabel(L("Тёплый экран вечером"))
            ListCard {
                ToggleRow(L("Тёплый экран"),
                          subtitle: L("Свой Night Shift: вечером экран плавно желтеет и синий свет приглушается. Для встроенного экрана и внешних мониторов — своя сила."),
                          systemImage: "sun.horizon", isOn: $warm)
                Row(L("Когда"), systemImage: "clock") {
                    Segmented(selection: $warmMode, options: [("schedule", L("По расписанию")), ("manual", L("Вручную"))])
                }
                .disabled(!warm)
                if warmMode == "manual" {
                    ToggleRow(L("Включён сейчас"), subtitle: L("Быстро: кнопка ☀︎ в шапке панели 🔧 или ссылка macutils://warm-toggle."),
                              systemImage: "sun.max", isOn: $manualOn)
                        .disabled(!warm)
                }
                if warmMode == "schedule" {
                    Row(L("С"), systemImage: "moon") {
                        Picker(L("С"), selection: $from) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                            .graphitePicker()
                    }
                    .disabled(!warm)
                    Row(L("До"), systemImage: "sunrise") {
                        Picker(L("До"), selection: $to) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                            .graphitePicker()
                    }
                    .disabled(!warm)
                }
                Row(L("Встроенный экран"), systemImage: "laptopcomputer") {
                    Slider(value: $strength, in: 0.1...1) { _ in screen.apply() }.frame(width: 180)
                }
                .disabled(!warm)
                Row(L("Внешние мониторы"), systemImage: "display") {
                    Slider(value: $externalStrength, in: 0.1...1) { _ in screen.apply() }.frame(width: 180)
                }
                .disabled(!warm)
                Row(warmStatus, systemImage: "thermometer.sun") {
                    Button(L("Показать, как будет")) { screen.preview() }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            Footnote(L("Вход и выход — плавно, в течение часа. Системный Night Shift лучше выключить, чтобы они не складывались."))
        }
        .onChange(of: from) { _, _ in screen.apply() }
        .onChange(of: warmMode) { _, _ in screen.apply() }
        .onChange(of: manualOn) { _, _ in screen.apply() }
        .onChange(of: to) { _, _ in screen.apply() }
    }
}
