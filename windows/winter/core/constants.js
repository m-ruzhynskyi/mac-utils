"use strict";
// Числа поведения «Зимы» — те же, что `WinterConstants` на Mac (docs/winter-constants.json). Тест
// tests/winter/core.test.cjs сверяет их с копией общего файла в tests/winter/fixtures/winter-constants.json.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function () {
  const WinterConstants = Object.freeze({
    // Сугробы, pt (на Windows — DIP): окно, панель задач (на Mac — Док), земля.
    windowMaxHeight: 12, dockMaxHeight: 8, groundMaxHeight: 40,
    driftStep: 2, windowOverhang: 5, dockOverhang: 6,
    windowFullSeconds: 900, dockFullSeconds: 900, groundFullSeconds: 1500,
    densityGrowth: [0.4, 0.7, 1.0, 1.4, 2.0],
    minWindowWidth: 60, minVisibleSegment: 16, menuBarGap: 4,
    // Осыпание
    jerkSpeed: 1800, jerkKeep: 0.14, dragSpeed: 500, dragLossPerSecond: 0.35, clearSeconds: 1.2, maxShedParticles: 400,
    // Встряска окна (контракт v3): развороты по осям; доли осыпания; что остаётся; горки от упавших комьев
    shakeMinLeg: 6, shakeReversalWindow: 0.45, shakeBurstShares: [1.0, 0.4, 0.3], shakeKeepFirst: 0.14, shakeKeepNext: 0.6,
    landCap: [3, 5, 9], landedSeconds: 1.4,
    // Снег в воздухе
    flakesPerMegapoint: [150, 300, 480, 700, 1000], maxFlakes: 1500, layerShare: [0.55, 0.35, 0.10],
    speedScale: [0.6, 0.8, 1.0, 1.25, 1.55], sizeScale: [0.7, 0.85, 1.0, 1.2, 1.45],
    windBase: 7, windGust: 62, windStrength: [0.35, 0.65, 1.0, 1.4, 1.8],
    calmWind: 3, calmSpeed: 0.35, calmSway: 0.4,
    // Гирлянда
    garlandSpan: 120, garlandSag: 15, garlandBulbScale: 1.35, garlandBulbT: [0.2, 0.5, 0.78], breathPeriod: 3.2, brightness: [0.55, 0.8, 1.0],
    // Снеговики и ёлки (этап 3): ком, катание, ярусы, падение, таяние, след, мышь
    decorScale: 1.35, ballStartRadius: 6, ballMaxRadius: 23, rollGrowth: 2.07, rollSnap: 10, ballSink: 0.18, tierOverlap: 0.45,
    tierShrink: 0.85, stackReach: 14, maxTiers: 3, maxSnowmen: 10, maxTrees: 3, treeHalfWidth: 39, treeHeight: 126,
    dropTolerance: 6, decorGravity: 900, decorMeltSeconds: 0.9, trailSeconds: 45, maxTrailPoints: 400, minHitSize: 24, altStripMin: 40,
    // Гости (этап 4): сколько сразу, сколько гостят, как близко к курсору, кнопки заголовка, сколько сидит птица
    maxGuests: 3, guestStayMin: 60, guestStayMax: 180, guestCursorGap: 60, titleButtonsZone: 110, perchSeconds: 6.3,
    // Сияющие звери (этап 5): искр на экран, во вспышке появления; сколько гаснет след-искра и сколько следов держим
    glowMaxSparks: 260, glowBurst: 60, glowPrintSeconds: 2.4, glowMaxPrints: 40,
    // Кадры и опрос окон
    frameRates: [30, 60, 120], idlePollHz: 4, movingPollHz: 60, movingHoldSeconds: 0.5,
  });
  return { WinterConstants };
});
