import Foundation

/// Числа поведения «Зимы». Те же значения лежат в `docs/winter-constants.json` — их читает Windows-версия,
/// а `WinterSpecTests` проверяет, что файл и этот код не разъехались.
package enum WinterConstants {
    // MARK: Сугробы
    /// Предел высоты сугроба, pt: окно, Док, земля (ТЗ 1.2: ~12 / ~40).
    package static let windowMaxHeight = 12.0
    package static let dockMaxHeight = 8.0
    package static let groundMaxHeight = 40.0
    /// Шаг карты высот, pt.
    package static let driftStep = 2.0
    /// Шапка свисает за край окна на столько, pt.
    package static let windowOverhang = 5.0
    package static let dockOverhang = 6.0
    /// За сколько секунд сугроб дорастает до предела при плотности 3 (рост — по времени, не по снежинкам).
    package static let windowFullSeconds = 900.0
    package static let dockFullSeconds = 900.0
    package static let groundFullSeconds = 1500.0
    /// Множитель скорости роста для плотности 1…5.
    package static let densityGrowth: [Double] = [0.4, 0.7, 1.0, 1.4, 2.0]
    /// Окно уже этого — сугроба нет; видимый кусок кромки короче — тоже нет.
    package static let minWindowWidth = 60.0
    package static let minVisibleSegment = 16.0
    /// Верх окна ближе этого к низу строки меню — сугроба нет («окно у самой строки меню»).
    package static let menuBarGap = 4.0

    // MARK: Осыпание
    /// Рывок: окно сдвинулось быстрее (pt/с) — шапка срывается; остаётся доля `jerkKeep`.
    package static let jerkSpeed = 1800.0
    package static let jerkKeep = 0.14
    /// Ровное перетаскивание быстрее этого (pt/с) понемногу сдувает снег: доля в секунду.
    package static let dragSpeed = 500.0
    package static let dragLossPerSecond = 0.35
    /// «Расчистить снег»: длительность анимации, с.
    package static let clearSeconds = 1.2
    /// Предел осыпающихся частиц на экран.
    package static let maxShedParticles = 400

    // MARK: Встряска окна (этап 2)
    /// Плечо встряски: окно прошло хотя бы столько pt в одну сторону, прежде чем повернуть назад.
    package static let shakeMinLeg = 6.0
    /// Развороты считаются одной встряской, если между ними не больше, с.
    package static let shakeReversalWindow = 0.45
    /// Встряска = второй разворот подряд; следующие развороты стряхивают остатки. Доли осыпания по разворотам.
    package static let shakeBurstShares: [Double] = [1.0, 0.4, 0.3]
    /// Сколько остаётся после первого и после следующих стряхиваний.
    package static let shakeKeepFirst = 0.14
    package static let shakeKeepNext = 0.6
    /// Ком упал на сугроб: прибавка высоты не больше (pt) — окно, Док, земля; ком лежит, прежде чем осесть, с.
    package static let landCap: [Double] = [3, 5, 9]
    package static let landedSeconds = 1.4

    // MARK: Снеговики и ёлки (этап 3)
    /// Масштаб фигур относительно макета 640 pt (как огоньки гирлянды).
    package static let decorScale = 1.35
    /// Ком: начальный и наибольший радиус, pt; рост при катании: r² += rollGrowth × путь (pt).
    package static let ballStartRadius = 6.0
    package static let ballMaxRadius = 23.0
    package static let rollGrowth = 2.07
    /// Ком катится, пока его низ не дальше радиус + rollSnap от снега под ним; выше — его просто несут.
    package static let rollSnap = 10.0
    /// Нижний ярус утоплен в снег на долю радиуса; ярус заходит в нижний на долю своего радиуса.
    package static let ballSink = 0.18
    package static let tierOverlap = 0.45
    /// Ком на ком: новый ярус не больше tierShrink от верхнего; дотянуться можно с запасом stackReach pt над макушкой.
    package static let tierShrink = 0.85
    package static let stackReach = 14.0
    package static let maxTiers = 3
    package static let maxSnowmen = 10
    package static let maxTrees = 3
    /// Ёлка: полуширина и высота при масштабе 1, pt (макет × 1.15).
    package static let treeHalfWidth = 39.0
    package static let treeHeight = 126.0
    /// Опора считается «под» точкой, если её верх не выше точки больше чем на dropTolerance pt.
    package static let dropTolerance = 6.0
    /// Падение декорации, pt/с²; таяние при уборке, с.
    package static let decorGravity = 900.0
    package static let decorMeltSeconds = 0.9
    /// След кома: сколько живёт, с, и сколько точек хранится.
    package static let trailSeconds = 45.0
    package static let maxTrailPoints = 400
    /// Панель мыши под декорацией не меньше этого, pt; полоса ⌥-клика над землёй не ниже altStripMin pt.
    package static let minHitSize = 24.0
    package static let altStripMin = 40.0

    // MARK: Гости (этап 4)
    /// Одновременно не больше гостей на экране (пара снегирей — двое).
    package static let maxGuests = 3
    /// Гость уходит через столько секунд (1–3 минуты).
    package static let guestStayMin = 60.0
    package static let guestStayMax = 180.0
    /// Ближе этого к курсору гость не подходит; птица с насеста улетает, pt.
    package static let guestCursorGap = 60.0
    /// У переднего окна птица не садится на левые столько pt кромки — там кнопки заголовка.
    package static let titleButtonsZone = 110.0
    /// Птица сидит на насесте, с (действия — как `birdAt` в макете).
    package static let perchSeconds = 6.3
    /// Номера мыши гостей начинаются отсюда (декорации — меньше).
    package static let guestHitBase = 100_000

    // Сияющие звери (этап 5)
    /// Не больше искр на экран (ТЗ 7).
    package static let glowMaxSparks = 260
    /// Искр во вспышке появления.
    package static let glowBurst = 60
    /// Сколько гаснет след-искра, с; и сколько следов держим.
    package static let glowPrintSeconds = 2.4
    package static let glowMaxPrints = 40

    // MARK: Снег в воздухе
    /// Снежинок на миллион pt² площади экрана для плотности 1…5.
    package static let flakesPerMegapoint: [Double] = [150, 300, 480, 700, 1000]
    /// Не больше снежинок суммарно на всех экранах (ТЗ 5).
    package static let maxFlakes = 1500
    /// Доли слоёв: дальний, средний, ближний (как в макете 11/20, 7/20, 2/20).
    package static let layerShare: [Double] = [0.55, 0.35, 0.10]
    /// Множитель скорости падения для «Скорость» 1…5 и размера для «Размер» 1…5.
    package static let speedScale: [Double] = [0.6, 0.8, 1.0, 1.25, 1.55]
    package static let sizeScale: [Double] = [0.7, 0.85, 1.0, 1.2, 1.45]
    /// Ветер: база и размах порыва, pt/с, при силе 3; сила 1…5 — множитель.
    package static let windBase = 7.0
    package static let windGust = 62.0
    package static let windStrength: [Double] = [0.35, 0.65, 1.0, 1.4, 1.8]
    /// «Уменьшить движение»: ветер, доля скорости, доля раскачки.
    package static let calmWind = 3.0
    package static let calmSpeed = 0.35
    package static let calmSway = 0.4

    // MARK: Гирлянда
    /// Пролёт дуги, pt (число дуг = ширина / пролёт, не меньше 4) и провис, pt.
    package static let garlandSpan = 120.0
    package static let garlandSag = 15.0
    /// Огоньки крупнее, чем в макете 640 pt: на настоящем экране лампочка ~14 pt.
    package static let garlandBulbScale = 1.35
    /// Положение лампочек на дуге (параметр кривой Безье).
    package static let garlandBulbT: [Double] = [0.2, 0.5, 0.78]
    /// Период дыхания, с (в спокойном режиме — вдвое медленнее).
    package static let breathPeriod = 3.2
    /// Яркость: приглушённо, обычно, ярко.
    package static let brightness: [Double] = [0.55, 0.8, 1.0]

    // MARK: Кадры
    /// Кадров в секунду: Эко, Баланс, Максимум.
    package static let frameRates: [Int] = [30, 60, 120]
    /// Опрос окон: в покое и пока окно движется, раз в секунду.
    package static let idlePollHz = 4.0
    package static let movingPollHz = 60.0
    /// Сколько секунд после последнего движения опрос остаётся частым.
    package static let movingHoldSeconds = 0.5
}
