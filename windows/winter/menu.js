"use strict";
// Пункт «Зима ›» в трее MU Station — как в макете. Чистая функция: состояние и настройки → шаблон Menu (тесты в Node).
// Подписи — на текущем языке (windows/i18n, ключи winter.*): меню собирается заново при каждом показе и смене языка.
const { WinterTitles: T, matchingAtmosphere } = require("./core/settings");
const { GUEST_KINDS } = require("./core/guests");
const { GLOW_KINDS } = require("./core/glow");
const { t } = require("../i18n");

/** Варианты настройки (id → подпись) на текущем языке: group — winter.<group>.<id>. */
const titles = (group, ids) => Object.keys(ids).map((k) => [k, t(`winter.${group}.${k}`)]);

/**
 * state — { state, reason } из winterState; s — настройки; act — обработчики:
 * { toggle(on), pause(on), atmosphere(name), set(patch), clearSnow(), openSettings(tab?), extras?: () => items[],
 *   decor?: { canTree, canSnowman, has, addTree(), addSnowman(), remove(), canCallGuest(kind), callGuest(kind), canCallGlow(kind), callGlow(kind) } }.
 * extras — пункты следующих этапов (декорации, гости, звери, звук, обои), вставляются после «Огни ›».
 */
function winterMenu(state, s, act) {
  const items = [{ label: t("winter.menu.enable"), type: "checkbox", checked: s.enabled, click: () => act.toggle(!s.enabled) }];
  if (s.enabled) {
    items.push({ label: t("winter.menu.pause"), type: "checkbox", checked: s.paused, click: () => act.pause(!s.paused) });
    if (state.state === "paused" && state.reason !== "user") items.push({ label: t(`winter.pause.${t.has(`winter.pause.${state.reason}`) ? state.reason : "user"}`), enabled: false });
    // Почему зимы не видно (помощник, мониторы, полный экран, стрим Sunshine, трансляция) — строкой, сразу в меню.
    for (const line of act.status || []) items.push({ label: line, enabled: false });
    items.push({ type: "separator" });
    const atm = matchingAtmosphere(s);
    items.push({ label: t("winter.menu.atmosphere"), submenu: titles("atmosphere", T.ATMOSPHERE).map(([k, label]) => ({ label, type: "radio", checked: atm === k, click: () => act.atmosphere(k) })) });
    // Саундскейп: звук включается только здесь или в настройках (пресеты его не включают); 0 — этот звук молчит.
    const vol = (key, label) => ({ label, type: "checkbox", checked: s[key] > 0, enabled: s.soundOn, click: () => act.set({ [key]: s[key] > 0 ? 0 : 3 }) });
    items.push({ label: t("winter.menu.soundscape"), submenu: [
      { label: t("winter.menu.sound"), type: "checkbox", checked: s.soundOn, click: () => act.set({ soundOn: !s.soundOn }) },
      { type: "separator" },
      vol("soundWind", t("winter.menu.wind")), vol("soundCrunch", t("winter.menu.crunch")), vol("soundFire", t("winter.menu.fire")),
    ] });
    items.push({ label: t("winter.menu.lights"), submenu: [
      { label: t("winter.menu.garland"), type: "checkbox", checked: s.garlandOn, click: () => act.set({ garlandOn: !s.garlandOn }) },
      { type: "separator" },
      ...titles("garlandMode", T.GARLAND_MODE).map(([k, label]) => ({ label, type: "radio", checked: s.garlandMode === k, enabled: s.garlandOn, click: () => act.set({ garlandMode: k }) })),
      { type: "separator" },
      ...titles("palette", T.PALETTE).map(([k, label]) => ({ label, type: "radio", checked: s.palette === k, enabled: s.garlandOn, click: () => act.set({ palette: k }) })),
    ] });
    items.push({ type: "separator" });
    const dc = act.decor;
    if (dc) {
      items.push({ label: t("winter.menu.addTree"), enabled: !!dc.canTree, toolTip: t("winter.menu.addTreeTip"), click: () => dc.addTree() });
      items.push({ label: t("winter.menu.snowman"), enabled: !!dc.canSnowman,
        toolTip: t("winter.menu.snowmanTip"), click: () => dc.addSnowman() });
      const glowFree = GLOW_KINDS.filter((k) => dc.canCallGlow && dc.canCallGlow(k));
      items.push({ label: t("winter.menu.glow"), submenu: [
        { label: t("winter.menu.glowRandom"), enabled: glowFree.length > 0, click: () => dc.callGlow(glowFree[Math.floor(Math.random() * glowFree.length)]) },
        { type: "separator" },
        ...GLOW_KINDS.map((k) => ({ label: t(`winter.glow.${k}`), enabled: !!(dc.canCallGlow && dc.canCallGlow(k)), click: () => dc.callGlow(k) })),
        { type: "separator" },
        { label: t("winter.menu.glowAuto"), type: "checkbox", checked: s.glowAuto, click: () => act.set({ glowAuto: !s.glowAuto }) },
      ] });
      items.push({ label: t("winter.menu.guests"), submenu: [
        ...GUEST_KINDS.map((k) => ({ label: t(`winter.guest.${k}`), enabled: !!(dc.canCallGuest && dc.canCallGuest(k)), click: () => dc.callGuest(k) })),
        { type: "separator" },
        { label: t("winter.menu.guestsAuto"), type: "checkbox", checked: s.guestsAuto, click: () => act.set({ guestsAuto: !s.guestsAuto }) },
      ] });
    }
    let extra = [];
    try { extra = (typeof act.extras === "function" && act.extras()) || []; } catch (_) { extra = []; }
    items.push(...extra);
    items.push({ label: t("winter.menu.clearSnow"), click: () => act.clearSnow() });
    if (dc) items.push({ label: t("winter.menu.removeDecor"), enabled: !!dc.has, click: () => dc.remove() });
    // Обои ставятся только кнопкой в окне настроек — пункт лишь открывает вкладку.
    items.push({ label: t("winter.menu.wallpapers"), click: () => act.openSettings("wallpaper") });
    items.push({ type: "separator" });
    items.push({ label: t("winter.menu.performance"), submenu: titles("performance", T.PERFORMANCE).map(([k, label]) => ({ label, type: "radio", checked: s.performance === k, click: () => act.set({ performance: k }) })) });
  } else items.push({ type: "separator" });
  items.push({ label: t("winter.menu.settings"), click: () => act.openSettings() });
  return [{ label: t("winter.title"), submenu: items }];
}

module.exports = { winterMenu };
