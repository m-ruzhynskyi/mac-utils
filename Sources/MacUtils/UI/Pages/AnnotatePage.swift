import AppKit
import SwiftUI
import MUCore
import MUDesign
import MUAnnotate
import MUTextEditor

// MARK: - Рисование

struct AnnotatePage: View {
    @AppStorage(Pref.annotate) private var enabled = true

    var body: some View {
        SettingsPage(.annotate, isOn: $enabled, toggleLabel: L("Рисование поверх экрана")) {
            GroupLabel(L("Как пользоваться"))
            ListCard {
                HintRow(action: .annotate, text: L("Начать или закончить рисование."))
                HintRow(keys: ["1", "2", "3", "4"], text: L("Перо, стрелка, рамка, маркер."))
                HintRow(keys: ["⌘", "Z"], text: L("Отменить последний штрих."))
                HintRow(keys: ["⌫"], text: L("Стереть всё."))
                HintRow(keys: ["Esc"], text: L("Закончить."))
                Row(L("Попробовать"), subtitle: L("На панели сверху — цвета и режим «исчезающие штрихи» (через 3 секунды)."),
                    systemImage: "pencil.tip.crop.circle") {
                    Button(L("Попробовать")) { ScreenAnnotator.shared.start() }.buttonStyle(.graphite(.primary, size: .compact))
                }
            }
            .disabled(!enabled)
        }
    }
}
