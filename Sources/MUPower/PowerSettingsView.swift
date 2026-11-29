import SwiftUI
import MUDesign

/// Настройки «Свет дома»: подключение, уведомления, значок ПК.
package struct PowerSettingsView: View {
    @ObservedObject private var service: PowerService
    @State private var address = ""
    @State private var token = ""
    @State private var addressWrong = false
    @State private var checking = false
    @State private var result: String?
    @AppStorage(PowerPrefs.lost) private var lost = true
    @AppStorage(PowerPrefs.back) private var back = true
    @AppStorage(PowerPrefs.soon) private var soon = true
    @AppStorage(PowerPrefs.soonMinutes) private var soonMinutes = 30
    @AppStorage(PowerPrefs.returnSoon) private var returnSoon = false
    @AppStorage(PowerPrefs.schedule) private var schedule = true
    @AppStorage(PowerPrefs.morning) private var morning = false
    @AppStorage(PowerPrefs.silent) private var silent = true
    @AppStorage(PowerPrefs.quiet) private var quiet = true
    @AppStorage(PowerPrefs.upsBlock) private var upsBlock = true
    @AppStorage(PowerPrefs.bar) private var bar = PowerBarMode.notable.rawValue

    package init(service: PowerService) { self.service = service }

    package var body: some View {
        GroupLabel("Подключение")
        ListCard {
            Row("Адрес Pi", subtitle: addressWrong ? "Нужен адрес в Tailscale: 100.x.y.z, имя …ts.net или короткое имя"
                : "Адрес в Tailscale и порт power-bot (обычно \(PowerEndpoint.defaultPort))", systemImage: "network") {
                HStack(spacing: 8) {
                    TextField("100.x.y.z:\(PowerEndpoint.defaultPort)", text: $address).textFieldStyle(.graphite).frame(width: 190)
                        .onSubmit(saveAddress)
                    Button("Сохранить", action: saveAddress).buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            Row("Токен доступа", subtitle: service.hasToken ? "Задан · хранится в файле, доступном только вам; бот отдаёт по нему только чтение"
                : "Вставьте API_TOKEN из настроек бота", systemImage: "key") {
                HStack(spacing: 8) {
                    SecureField(service.hasToken ? "••••••••" : "Токен", text: $token).textFieldStyle(.graphite).frame(width: 190)
                        .onSubmit(saveToken)
                    Button("Сохранить", action: saveToken).buttonStyle(.graphite(.secondary, size: .compact)).disabled(token.isEmpty)
                }
            }
            Row("Проверка связи", subtitle: result ?? "Один запрос к Pi", systemImage: "clock") {
                Button(checking ? "Проверяю…" : "Проверить") {
                    checking = true
                    Task { result = await service.check(); checking = false }
                }
                .buttonStyle(.graphite(.primary, size: .compact)).disabled(checking)
            }
        }
        .onAppear { address = service.addressText }
        GroupLabel("Уведомления")
        ListCard {
            ToggleRow("Свет пропал", systemImage: "bolt.slash", isOn: $lost)
            ToggleRow("Свет появился", subtitle: "С длительностью отключения", systemImage: "lightbulb", isOn: $back)
            ToggleRow("Скоро отключение по графику", systemImage: "clock", isOn: $soon)
            if soon {
                Row("Предупредить заранее", systemImage: "timer") {
                    Segmented(selection: $soonMinutes, options: [(15, "15 мин"), (30, "30 мин"), (60, "60 мин")])
                }
            }
            ToggleRow("Скоро должны дать свет", subtitle: "За 15 мин до конца по графику", systemImage: "clock.arrow.circlepath", isOn: $returnSoon)
            ToggleRow("Изменения графика", subtitle: "Новый на завтра, правки, аварийные отключения", systemImage: "calendar", isOn: $schedule)
            ToggleRow("Утренняя сводка", subtitle: "График на сегодня после 07:00", systemImage: "sun.horizon", isOn: $morning)
            ToggleRow("Нет связи с Pi", subtitle: "Через 10 мин без данных", systemImage: "questionmark.circle", isOn: $silent)
            ToggleRow("Тихие часы", subtitle: "23:00–07:00: без всплывающих окон, значок меняется как обычно", systemImage: "bell.slash", isOn: $quiet)
        }
        GroupLabel("Значок ПК")
        ListCard {
            Row("Свет рядом со значком ПК", subtitle: "«нет 47 мин», «через 30 мин». Щелчок по значку открывает свет и подключение к ПК",
                systemImage: "menubar.rectangle") {
                Segmented(selection: $bar, options: [(PowerBarMode.notable.rawValue, "Когда есть что сказать"),
                                                     (PowerBarMode.always.rawValue, "Всегда"), (PowerBarMode.never.rawValue, "Не показывать")])
            }
            ToggleRow("Блок «ДБЖ» в панели", subtitle: "ДБЖ рабочего ПК; роутер — только «в сети / нет»", systemImage: "minus.plus.batteryblock",
                      isOn: $upsBlock)
        }
        Footnote("Mac Utils только читает данные power-bot: ничего не включает и не выключает, пароль Tapo на Mac не нужен. Время — как на этом Mac.")
    }

    private func saveAddress() {
        addressWrong = !service.setAddress(address)
        result = nil
    }

    private func saveToken() {
        guard !token.isEmpty else { return }
        do { try service.setToken(token); token = ""; result = nil } catch { result = "Токен не сохранён: в нём не должно быть пробелов" }
    }
}
