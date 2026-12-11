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
        GroupLabel(L("Подключение"))
        ListCard {
            Row(L("Адрес Pi"), subtitle: addressWrong ? L("Нужен адрес в Tailscale: 100.x.y.z, имя …ts.net или короткое имя")
                : L("Адрес в Tailscale и порт power-bot (обычно %@)", "\(PowerEndpoint.defaultPort)"), systemImage: "network") {
                HStack(spacing: 8) {
                    TextField("100.x.y.z:\(PowerEndpoint.defaultPort)", text: $address).textFieldStyle(.graphite).frame(width: 190)
                        .onSubmit(saveAddress)
                    Button(L("Сохранить"), action: saveAddress).buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
            Row(L("Токен доступа"), subtitle: service.hasToken ? L("Задан · хранится в файле, доступном только вам; бот отдаёт по нему только чтение")
                : L("Вставьте API_TOKEN из настроек бота"), systemImage: "key") {
                HStack(spacing: 8) {
                    SecureField(service.hasToken ? "••••••••" : L("Токен"), text: $token).textFieldStyle(.graphite).frame(width: 190)
                        .onSubmit(saveToken)
                    Button(L("Сохранить"), action: saveToken).buttonStyle(.graphite(.secondary, size: .compact)).disabled(token.isEmpty)
                }
            }
            Row(L("Проверка связи"), subtitle: result ?? L("Один запрос к Pi"), systemImage: "clock") {
                Button(checking ? L("Проверяю…") : L("Проверить")) {
                    checking = true
                    Task { result = await service.check(); checking = false }
                }
                .buttonStyle(.graphite(.primary, size: .compact)).disabled(checking)
            }
        }
        .onAppear { address = service.addressText }
        GroupLabel(L("Уведомления"))
        ListCard {
            ToggleRow(L("Свет пропал"), systemImage: "bolt.slash", isOn: $lost)
            ToggleRow(L("Свет появился"), subtitle: L("С длительностью отключения"), systemImage: "lightbulb", isOn: $back)
            ToggleRow(L("Скоро отключение по графику"), systemImage: "clock", isOn: $soon)
            if soon {
                Row(L("Предупредить заранее"), systemImage: "timer") {
                    Segmented(selection: $soonMinutes, options: [(15, L("%lld мин", 15)), (30, L("%lld мин", 30)), (60, L("%lld мин", 60))])
                }
            }
            ToggleRow(L("Скоро должны дать свет"), subtitle: L("За 15 мин до конца по графику"), systemImage: "clock.arrow.circlepath", isOn: $returnSoon)
            ToggleRow(L("Изменения графика"), subtitle: L("Новый на завтра, правки, аварийные отключения"), systemImage: "calendar", isOn: $schedule)
            ToggleRow(L("Утренняя сводка"), subtitle: L("График на сегодня после 07:00"), systemImage: "sun.horizon", isOn: $morning)
            ToggleRow(L("Нет связи с Pi"), subtitle: L("Через 10 мин без данных"), systemImage: "questionmark.circle", isOn: $silent)
            ToggleRow(L("Тихие часы"), subtitle: L("23:00–07:00: без всплывающих окон, значок меняется как обычно"), systemImage: "bell.slash", isOn: $quiet)
        }
        GroupLabel(L("Значок ПК"))
        ListCard {
            Row(L("Свет рядом со значком ПК"), subtitle: L("«нет 47 мин», «через 30 мин». Щелчок по значку открывает свет и подключение к ПК"),
                systemImage: "menubar.rectangle") {
                Segmented(selection: $bar, options: [(PowerBarMode.notable.rawValue, L("Когда есть что сказать")),
                                                     (PowerBarMode.always.rawValue, L("Всегда")), (PowerBarMode.never.rawValue, L("Не показывать"))])
            }
            ToggleRow(L("Блок «ДБЖ» в панели"), subtitle: L("ДБЖ рабочего ПК; роутер — только «в сети / нет»"), systemImage: "minus.plus.batteryblock",
                      isOn: $upsBlock)
        }
        Footnote(L("Mac Utils только читает данные power-bot: ничего не включает и не выключает, пароль Tapo на Mac не нужен. Время — как на этом Mac."))
    }

    private func saveAddress() {
        addressWrong = !service.setAddress(address)
        result = nil
    }

    private func saveToken() {
        guard !token.isEmpty else { return }
        do { try service.setToken(token); token = ""; result = nil } catch { result = L("Токен не сохранён: в нём не должно быть пробелов") }
    }
}
