import CoreGraphics

/// Порядок подъёма окна: вывести программу вперёд, отдать клавиатуру нужному окну, вовремя остановиться. Все обращения к
/// системе — подставные функции: отказы закрытых функций и гонка кликов проверяются тестами.
@MainActor
package struct DockRaise {
    /// Какое окно активно по мнению самой программы.
    package enum Focus: Equatable, Sendable {
        case target, other
        /// Программа не ответила или номер окна узнать нечем: событие слать нельзя — результат не проверить.
        case unknown
    }

    package struct Outcome: Equatable {
        /// Программа действительно впереди, а не «функция ответила успехом».
        package var isFront = false
        package var isCancelled = false
        package var way = ""
        package var focus = ""
    }

    /// Сделать окно главным в программе.
    package var main: () async -> Void
    /// Вывести вперёд закрытой функцией; false — функции нет или она отказала.
    package var bring: () -> Bool
    /// Обычная активация.
    package var activate: () -> Void
    package var isFront: () -> Bool
    package var focus: () async -> Focus
    package var isButtonDown: () -> Bool
    /// Событие «стань активным» самому окну; false — функции нет или она отказала.
    package var postKey: () -> Bool
    /// Можно ли слать событие этой программе (стриму — нет: нажатие может уйти на другой ПК).
    package var mayPost: Bool
    package var pause: (_ milliseconds: UInt64) async -> Void

    package init(main: @escaping () async -> Void, bring: @escaping () -> Bool, activate: @escaping () -> Void, isFront: @escaping () -> Bool,
                 focus: @escaping () async -> Focus, isButtonDown: @escaping () -> Bool, postKey: @escaping () -> Bool, mayPost: Bool,
                 pause: @escaping (_ milliseconds: UInt64) async -> Void) {
        self.main = main; self.bring = bring; self.activate = activate; self.isFront = isFront; self.focus = focus
        self.isButtonDown = isButtonDown; self.postKey = postKey; self.mayPost = mayPost; self.pause = pause
    }

    /// Новый клик отменяет задачу: после каждого ожидания проверяем, нужны ли мы ещё, — старый клик не отберёт фокус обратно.
    package func run() async -> Outcome {
        var outcome = Outcome()
        var cancelled: Outcome { var value = outcome; value.isCancelled = true; return value }
        guard !Task.isCancelled else { return cancelled }
        await main()
        guard !Task.isCancelled else { return cancelled }
        outcome.way = "one-window"
        outcome.isFront = bring() ? await waitFront() : false
        guard !Task.isCancelled else { return cancelled }
        if !outcome.isFront {
            // Закрытой функции нет, либо она ответила «успех», но ничего не сделала.
            outcome.way = "activate"
            activate()
            outcome.isFront = await waitFront()
            guard !Task.isCancelled else { return cancelled }
        }
        guard outcome.isFront else {
            outcome.focus = "fail: app not front"
            return outcome
        }
        // Программа, выходя вперёд, могла отдать фокус своему прежнему окну.
        await main()
        var focus = await waitFocus(2)
        guard !Task.isCancelled else { return cancelled }
        if focus == .target { outcome.focus = "main"; return outcome }
        for name in ["event", "event-again"] {
            guard focus == .other else { outcome.focus = "unknown"; return outcome }
            guard mayPost else { outcome.focus = "fail: events not allowed"; return outcome }
            // Кнопка мыши зажата — человек что-то тащит: событие «отпущено» оборвало бы перенос.
            guard !isButtonDown() else { outcome.focus = "fail: button down"; return outcome }
            guard postKey() else { outcome.focus = "fail: unavailable"; return outcome }
            await main()
            focus = await waitFocus(5)
            guard !Task.isCancelled else { return cancelled }
            if focus == .target { outcome.focus = name; return outcome }
        }
        outcome.focus = "fail"
        return outcome
    }

    private func waitFront() async -> Bool {
        for _ in 0..<25 {
            if isFront() { return true }
            await pause(10)
            if Task.isCancelled { return false }
        }
        return isFront()
    }

    /// Чужое окно — `tries` попыток; молчит — ждём дольше: только вышедшая вперёд программа отвечает не сразу.
    private func waitFocus(_ tries: Int) async -> Focus {
        var last = Focus.unknown
        for attempt in 1...max(tries, 5) {
            last = await focus()
            if last == .target || Task.isCancelled || (last == .other && attempt >= tries) { return last }
            await pause(30)
            if Task.isCancelled { return last }
        }
        return last
    }
}
