"use strict";
// Пункт «Зима ›» в трее Share — как в макете. Чистая функция: состояние и настройки → шаблон Menu (тесты в Node).
const { WinterTitles: T, matchingAtmosphere } = require("./core/settings");
const { PAUSE_TITLES } = require("./core/policy");
const { GUEST_KINDS, GUEST_TITLES } = require("./core/guests");
const { GLOW_KINDS, GLOW_TITLES } = require("./core/glow");

/**
 * state — { state, reason } из winterState; s — настройки; act — обработчики:
 * { toggle(on), pause(on), atmosphere(name), set(patch), clearSnow(), openSettings(tab?), extras?: () => items[],
 *   decor?: { canTree, canSnowman, has, addTree(), addSnowman(), remove(), canCallGuest(kind), callGuest(kind), canCallGlow(kind), callGlow(kind) } }.
 * extras — пункты следующих этапов (декорации, гости, звери, звук, обои), вставляются после «Огни ›».
 */
function winterMenu(state, s, act) {
  const items = [{ label: "Включить зиму", type: "checkbox", checked: s.enabled, click: () => act.toggle(!s.enabled) }];
  if (s.enabled) {
    items.push({ label: "Пауза", type: "checkbox", checked: s.paused, click: () => act.pause(!s.paused) });
    if (state.state === "paused" && state.reason !== "user") items.push({ label: PAUSE_TITLES[state.reason] || "Пауза", enabled: false });
    // Почему зимы не видно (помощник, мониторы, полный экран, стрим Sunshine, трансляция) — строкой, сразу в меню.
    for (const line of act.status || []) items.push({ label: line, enabled: false });
    items.push({ type: "separator" });
    const atm = matchingAtmosphere(s);
    items.push({ label: "Атмосфера", submenu: Object.entries(T.ATMOSPHERE).map(([k, label]) => ({ label, type: "radio", checked: atm === k, click: () => act.atmosphere(k) })) });
    // Саундскейп: звук включается только здесь или в настройках (пресеты его не включают); 0 — этот звук молчит.
    const vol = (key, label) => ({ label, type: "checkbox", checked: s[key] > 0, enabled: s.soundOn, click: () => act.set({ [key]: s[key] > 0 ? 0 : 3 }) });
    items.push({ label: "Саундскейп", submenu: [
      { label: "Звук", type: "checkbox", checked: s.soundOn, click: () => act.set({ soundOn: !s.soundOn }) },
      { type: "separator" },
      vol("soundWind", "Ветер"), vol("soundCrunch", "Хруст снега"), vol("soundFire", "Камин"),
    ] });
    items.push({ label: "Огни", submenu: [
      { label: "Гирлянда", type: "checkbox", checked: s.garlandOn, click: () => act.set({ garlandOn: !s.garlandOn }) },
      { type: "separator" },
      ...Object.entries(T.GARLAND_MODE).map(([k, label]) => ({ label, type: "radio", checked: s.garlandMode === k, enabled: s.garlandOn, click: () => act.set({ garlandMode: k }) })),
      { type: "separator" },
      ...Object.entries(T.PALETTE).map(([k, label]) => ({ label, type: "radio", checked: s.palette === k, enabled: s.garlandOn, click: () => act.set({ palette: k }) })),
    ] });
    items.push({ type: "separator" });
    const dc = act.decor;
    if (dc) {
      items.push({ label: "Добавить ёлку", enabled: !!dc.canTree, toolTip: "Не больше трёх; перетаскивается мышью", click: () => dc.addTree() });
      items.push({ label: "Слепить снеговика", enabled: !!dc.canSnowman,
        toolTip: "Или Alt-клик по сугробу внизу экрана. Катайте ком — растёт; ком на ком — снеговик; двойной клик — разрушить", click: () => dc.addSnowman() });
      const glowFree = GLOW_KINDS.filter((k) => dc.canCallGlow && dc.canCallGlow(k));
      items.push({ label: "Сияющие звери", submenu: [
        { label: "Позвать случайного", enabled: glowFree.length > 0, click: () => dc.callGlow(glowFree[Math.floor(Math.random() * glowFree.length)]) },
        { type: "separator" },
        ...GLOW_KINDS.map((k) => ({ label: GLOW_TITLES[k], enabled: !!(dc.canCallGlow && dc.canCallGlow(k)), click: () => dc.callGlow(k) })),
        { type: "separator" },
        { label: "Приходят сами", type: "checkbox", checked: s.glowAuto, click: () => act.set({ glowAuto: !s.glowAuto }) },
      ] });
      items.push({ label: "Позвать гостей", submenu: [
        ...GUEST_KINDS.map((k) => ({ label: GUEST_TITLES[k], enabled: !!(dc.canCallGuest && dc.canCallGuest(k)), click: () => dc.callGuest(k) })),
        { type: "separator" },
        { label: "Заходят сами", type: "checkbox", checked: s.guestsAuto, click: () => act.set({ guestsAuto: !s.guestsAuto }) },
      ] });
    }
    let extra = [];
    try { extra = (typeof act.extras === "function" && act.extras()) || []; } catch (_) { extra = []; }
    items.push(...extra);
    items.push({ label: "Расчистить снег", click: () => act.clearSnow() });
    if (dc) items.push({ label: "Убрать декорации", enabled: !!dc.has, click: () => dc.remove() });
    // Обои ставятся только кнопкой в окне настроек — пункт лишь открывает вкладку.
    items.push({ label: "Обои…", click: () => act.openSettings("Обои") });
    items.push({ type: "separator" });
    items.push({ label: "Производительность", submenu: Object.entries(T.PERFORMANCE).map(([k, label]) => ({ label, type: "radio", checked: s.performance === k, click: () => act.set({ performance: k }) })) });
  } else items.push({ type: "separator" });
  items.push({ label: "Настройки зимы…", click: () => act.openSettings() });
  return [{ label: "Зима", submenu: items }];
}

module.exports = { winterMenu };
