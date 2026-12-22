import Foundation
import MUPCStatus

/// Чем открывать «Рабочий стол ПК».
package enum DesktopOpener: String, CaseIterable, Sendable {
    /// Программа Moonlight (как было до встроенного стрима).
    case moonlight
    /// MU Stream внутри Mac Utils — отдельная программа под GPL-3.0, Mac Utils управляет ею строками JSON.
    case builtin
}

/// Настройки встроенного стрима, которых нет у Moonlight.
package struct BuiltinOptions: Equatable, Sendable {
    package enum Codec: String, CaseIterable, Sendable { case auto, hevc, h264 }
    package var codec: Codec
    package var yuv444: Bool
    /// «Не менять масштаб Mac» на весь экран; nil — здесь ещё не выбирали, MU Stream оставляет своё.
    package var keepScale: Bool?
    package init(codec: Codec = .auto, yuv444: Bool = false, keepScale: Bool? = nil) {
        self.codec = codec; self.yuv444 = yuv444; self.keepScale = keepScale
    }
}

/// Встроенный стрим. Настоящий — `MUMoonlightStream.StreamComponent` (связка в приложении), в тестах — подделка.
/// Здесь только то, что нужно сессии: модуль не знает ни о процессе, ни о формате команд.
package protocol BuiltinStreaming: AnyObject {
    /// MU Stream есть в этой сборке Mac Utils.
    @MainActor var isAvailable: Bool { get }
    /// Идёт сеанс (от подключения до конца).
    @MainActor var isActive: Bool { get }
    /// Процесс MU Stream запущен (сеанс мог уже закончиться, а окно — остаться).
    @MainActor var isRunning: Bool { get }
    /// Подключение ждёт, пока MU Stream закроет прежний сеанс (до нескольких секунд).
    @MainActor var isQueued: Bool { get }
    /// Папка с лицензиями MU Stream и её частей (GPL-3.0 требует их показать); nil — компонента нет.
    @MainActor var licensesFolder: URL? { get }
    /// Подключиться; идёт сеанс — переподключиться в том же окне. false — компонент не запустился.
    @MainActor func connect(host: String, preset: MoonlightPreset, options: BuiltinOptions) -> Bool
    /// Вывести окно сеанса вперёд.
    @MainActor func show()
    /// Закрыть сеанс (программа на ПК остаётся открытой, как после выхода из Moonlight).
    @MainActor func disconnect()
    /// Win+L в сеанс — запасная блокировка без MU Link. false — сеанса нет.
    @MainActor func sendWinL() -> Bool
    /// Исходный код встроенного компонента (GPL-3.0): тег его версии в открытом репозитории.
    @MainActor var sourceURL: URL? { get }
}
