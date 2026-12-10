"use strict";
// Идёт ли зима сейчас — как `WinterPolicy` на Mac. Состояние: { state: "off" } | { state: "paused", reason } |
// { state: "running", performance, calm }. Причины паузы Windows: user, screenLocked, appInFront, sunshine, broadcast,
// fullscreen (полноэкранная программа, игра или презентация на всех мониторах зимы — SHQueryUserNotificationState).
// Сеанс Sunshine (стрим на Moonlight) — не пауза: человек смотрит свой ПК, зима видна и в Moonlight (без трансляции
// Share защита от захвата снимается — wantProtect в winter/index.js). Раньше сеанс прятал зиму совсем.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function () {
  const PAUSE_TITLES = {
    user: "Пауза",
    screenLocked: "Экран заблокирован",
    appInFront: "Пауза: программа из списка впереди",
    broadcast: "Пауза на время трансляции",
    fullscreen: "Пауза: игра или полноэкранная программа",
    rdp: "Пауза в сеансе RDP",
    rdpDisconnected: "Пауза: сеанс RDP отключён",
  };

  /** conditions: { onBattery, lowPowerMode, reduceMotion, screenLocked, frontmostExe, broadcasting, fullscreenApp, session }.
   *  session (только Windows, этап «Сервер» — server/rules.js): "normal" | "eco" (RDP: 30 к/с, без звука и зверей) |
   *  "pause" (RDP, так выбрано) | "hide" (сеанс отключён — смотреть некому). Нет поля — как "normal". */
  function winterState(settings, c) {
    if (!settings.enabled) return { state: "off" };
    if (settings.paused) return { state: "paused", reason: "user" };
    if (c.screenLocked) return { state: "paused", reason: "screenLocked" };
    if (c.session === "hide") return { state: "paused", reason: "rdpDisconnected" };
    if (c.session === "pause") return { state: "paused", reason: "rdp" };
    const front = c.frontmostExe ? String(c.frontmostExe).toLowerCase() : null;
    if (front && settings.pauseApps.some((a) => a.toLowerCase() === front)) return { state: "paused", reason: "appInFront" };
    if (c.broadcasting && settings.pauseDuringBroadcast) return { state: "paused", reason: "broadcast" };
    if (c.fullscreenApp && !settings.overFullscreen) return { state: "paused", reason: "fullscreen" };
    return { state: "running", performance: effectivePerformance(settings, c), calm: !!c.reduceMotion };
  }

  /** На батарее и в энергосбережении — всегда Эко (ТЗ 5); в RDP — Эко по правилу сеанса (каждый кадр RDP кодирует и шлёт). */
  const effectivePerformance = (settings, c) => (c.onBattery || c.lowPowerMode || c.session === "eco" ? "eco" : settings.performance);

  return { winterState, effectivePerformance, PAUSE_TITLES };
});
