"use strict";
// Идёт ли зима сейчас — как `WinterPolicy` на Mac. Состояние: { state: "off" } | { state: "paused", reason } |
// { state: "running", performance, calm }. Причины паузы Windows: user, screenLocked, appInFront, sunshine, broadcast,
// fullscreen (полноэкранная программа, игра или презентация на всех мониторах зимы — SHQueryUserNotificationState).
// sunshine — идёт сеанс Sunshine (стрим на Moonlight): исключает ли его захват окна WDA_EXCLUDEFROMCAPTURE, Microsoft
// не документирует (ни Desktop Duplication, ни Windows.Graphics.Capture не названы), поэтому на время сеанса зимы нет.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function () {
  const PAUSE_TITLES = {
    user: "Пауза",
    screenLocked: "Экран заблокирован",
    appInFront: "Пауза: программа из списка впереди",
    sunshine: "Пауза: идёт стрим Sunshine (Moonlight)",
    broadcast: "Пауза на время трансляции",
    fullscreen: "Пауза: игра или полноэкранная программа",
  };

  /** conditions: { onBattery, lowPowerMode, reduceMotion, screenLocked, frontmostExe, sunshine, broadcasting, fullscreenApp } */
  function winterState(settings, c) {
    if (!settings.enabled) return { state: "off" };
    if (settings.paused) return { state: "paused", reason: "user" };
    if (c.screenLocked) return { state: "paused", reason: "screenLocked" };
    const front = c.frontmostExe ? String(c.frontmostExe).toLowerCase() : null;
    if (front && settings.pauseApps.some((a) => a.toLowerCase() === front)) return { state: "paused", reason: "appInFront" };
    if (c.sunshine) return { state: "paused", reason: "sunshine" };
    if (c.broadcasting && settings.pauseDuringBroadcast) return { state: "paused", reason: "broadcast" };
    if (c.fullscreenApp && !settings.overFullscreen) return { state: "paused", reason: "fullscreen" };
    return { state: "running", performance: effectivePerformance(settings, c), calm: !!c.reduceMotion };
  }

  /** На батарее и в энергосбережении — всегда Эко (ТЗ 5). */
  const effectivePerformance = (settings, c) => (c.onBattery || c.lowPowerMode ? "eco" : settings.performance);

  return { winterState, effectivePerformance, PAUSE_TITLES };
});
