"use strict";
// Настройки «Зимы»: те же поля и значения по умолчанию, что `WinterSettings` на Mac (пауза, пока впереди Moonlight). Отличия Windows: программы
// в исключениях — имена exe («Moonlight.exe»), мониторы — по id дисплея Electron, «Док» — панель задач.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterConstants: C } = require("./constants");

  const WIND = { gusts: "Порывами", left: "Влево", right: "Вправо" };
  const GARLAND_MODE = { breath: "Дыхание", steady: "Статично", chase: "Бегущий огонь", twinkle: "Мерцание" };
  const PALETTE = { warm: "Тёплые", multi: "Разноцветные", cold: "Холодные" };
  const PALETTE_COLORS = {
    warm: [0xffc14d, 0xff8a4d, 0xffe08a],
    multi: [0xffc14d, 0xff5e5e, 0x6ec1ff, 0xffe08a, 0x9be07a],
    cold: [0x9cd8ff, 0xe8f6ff, 0x7fb2ff],
  };
  const BRIGHTNESS = { dim: "Приглушённо", normal: "Обычно", bright: "Ярко" };
  const BRIGHTNESS_VALUE = { dim: C.brightness[0], normal: C.brightness[1], bright: C.brightness[2] };
  const PERFORMANCE = { eco: "Эко", balance: "Баланс", max: "Максимум" };
  const FRAME_RATE = { eco: C.frameRates[0], balance: C.frameRates[1], max: C.frameRates[2] };
  const ATMOSPHERE = { quietEvening: "Тихий вечер", blizzard: "Метель", morningAfter: "Утро после снегопада", garlandOnly: "Только гирлянда" };

  /** При «Уменьшить движение» у гирлянды остаются статика и медленное дыхание (ТЗ 1.3). */
  const calmGarlandMode = (m) => (m === "breath" ? "breath" : "steady");
  const flakeShare = (perf) => (perf === "eco" ? 0.6 : 1);

  function defaultWinterSettings() {
    return {
      enabled: false, paused: false,
      // Снег
      snowOn: true, density: 3, flakeSize: 3, speed: 3, wind: "gusts", windStrength: 3, depth: true,
      driftsOnWindows: true, driftOnDock: true, driftsOnGround: true,
      // Огни
      garlandOn: true, garlandMode: "breath", palette: "warm", garlandBrightness: "normal", starsAndTrees: true,
      // Только Windows: гирлянда по верху экрана прячется над развёрнутым окном (кнопки «свернуть/закрыть»).
      hideGarlandOverMaximized: true,
      // Мониторы
      disabledDisplays: [], overFullscreen: false,
      // Общее
      showInCapture: false, noDriftApps: [], pauseApps: ["Moonlight.exe"], performance: "balance", pauseDuringBroadcast: true,
      // Гости (этап 4): кто приходит (лиса — по желанию), заходят ли сами и раз в сколько минут
      guestKinds: ["penguin", "bullfinches", "hare"], guestsAuto: true, guestInterval: 20,
      // Сияющие звери (этап 5): кто, приходят ли сами и раз в сколько минут, яркость 1…5, отсвет на снег и окна
      glowKinds: ["deer", "fox", "owl"], glowAuto: true, glowInterval: 30, glowBrightness: 5, glowLight: true,
      // Звук (этап 6): выключен, пока его не включили явно; громкость ветра, хруста снега и камина 0…5 (0 — молчит)
      soundOn: false, soundWind: 3, soundCrunch: 2, soundFire: 3,
    };
  }

  const KEYS = Object.keys(defaultWinterSettings());
  /** Раз в сколько минут гости заходят сами (как на Mac: 20 по умолчанию, 10, 60). */
  const GUEST_INTERVALS = [20, 10, 60];
  const GUEST_KIND_IDS = ["penguin", "bullfinches", "hare", "fox"];
  /** Сияющие звери: раз в сколько минут (30 по умолчанию, 10, 60), кто. */
  const GLOW_INTERVALS = [30, 10, 60];
  const GLOW_KIND_IDS = ["deer", "fox", "owl"];
  /** Яркость зверя 0.4…1 по ползунку 1…5. */
  const glowAlpha = (s) => 0.4 + 0.15 * (Math.min(5, Math.max(1, s.glowBrightness)) - 1);
  const ENUMS = { wind: WIND, garlandMode: GARLAND_MODE, palette: PALETTE, garlandBrightness: BRIGHTNESS, performance: PERFORMANCE };
  const LEVELS = ["density", "flakeSize", "speed", "windStrength"];
  /** Громкости звука: 0…5, 0 — этот звук молчит. */
  const SOUND_LEVELS = ["soundWind", "soundCrunch", "soundFire"];

  /** Из любого JSON (старый файл, ручная правка): неизвестное отбрасывается, недостающее — по умолчанию, числа в 1…5. */
  function normalizeWinterSettings(raw) {
    const d = defaultWinterSettings();
    const src = raw && typeof raw === "object" ? raw : {};
    const s = {};
    for (const k of KEYS) {
      const v = src[k], def = d[k];
      if (typeof def === "boolean") s[k] = typeof v === "boolean" ? v : def;
      else if (typeof def === "number") s[k] = Number.isFinite(v) ? Math.min(5, Math.max(1, Math.round(v))) : def;
      else if (Array.isArray(def)) s[k] = Array.isArray(v) ? v.filter((x) => typeof x === "string" && x.length > 0 && x.length < 260) : def.slice();
      else s[k] = typeof v === "string" && ENUMS[k] && Object.prototype.hasOwnProperty.call(ENUMS[k], v) ? v : def;
    }
    for (const k of LEVELS) s[k] = Math.min(5, Math.max(1, s[k]));
    for (const k of SOUND_LEVELS) s[k] = Number.isFinite(src[k]) ? Math.min(5, Math.max(0, Math.round(src[k]))) : d[k];
    s.guestInterval = GUEST_INTERVALS.includes(src.guestInterval) ? src.guestInterval : d.guestInterval;
    s.guestKinds = Array.isArray(src.guestKinds) ? [...new Set(src.guestKinds.filter((k) => GUEST_KIND_IDS.includes(k)))] : d.guestKinds.slice();
    s.glowInterval = GLOW_INTERVALS.includes(src.glowInterval) ? src.glowInterval : d.glowInterval;
    s.glowKinds = Array.isArray(src.glowKinds) ? [...new Set(src.glowKinds.filter((k) => GLOW_KIND_IDS.includes(k)))] : d.glowKinds.slice();
    return s;
  }

  /** Уровни звука пресетов «Атмосферы»; сам звук пресет не включает (ТЗ 1.7). */
  const SOUND_PRESETS = {
    quietEvening: { soundWind: 1, soundCrunch: 2, soundFire: 4 },
    blizzard: { soundWind: 5, soundCrunch: 1, soundFire: 2 },
    morningAfter: { soundWind: 1, soundCrunch: 4, soundFire: 1 },
    garlandOnly: { soundWind: 0, soundCrunch: 0, soundFire: 3 },
  };

  function applyAtmosphere(name, s) {
    const o = { ...s };
    switch (name) {
      case "quietEvening": Object.assign(o, { snowOn: true, density: 2, speed: 2, wind: "gusts", windStrength: 2, garlandOn: true, garlandMode: "breath", palette: "warm" }, SOUND_PRESETS.quietEvening); break;
      case "blizzard": Object.assign(o, { snowOn: true, density: 5, speed: 4, wind: "gusts", windStrength: 5, garlandOn: true, garlandMode: "twinkle", palette: "cold" }, SOUND_PRESETS.blizzard); break;
      case "morningAfter": Object.assign(o, { snowOn: true, density: 1, speed: 2, wind: "gusts", windStrength: 1, garlandOn: true, garlandMode: "steady", palette: "warm" }, SOUND_PRESETS.morningAfter); break;
      case "garlandOnly": Object.assign(o, { snowOn: false, garlandOn: true }, SOUND_PRESETS.garlandOnly); break;
      default: break;
    }
    return o;
  }

  const sameSettings = (a, b) => KEYS.every((k) => JSON.stringify(a[k]) === JSON.stringify(b[k]));
  /** Какой пресет совпадает с настройками (галочка в меню), null — свои. */
  const matchingAtmosphere = (s) => Object.keys(ATMOSPHERE).find((n) => sameSettings(applyAtmosphere(n, s), s)) || null;

  return {
    WinterTitles: { WIND, GARLAND_MODE, PALETTE, BRIGHTNESS, PERFORMANCE, ATMOSPHERE },
    GUEST_INTERVALS, GLOW_INTERVALS, glowAlpha, SOUND_PRESETS,
    PALETTE_COLORS, BRIGHTNESS_VALUE, FRAME_RATE, calmGarlandMode, flakeShare,
    defaultWinterSettings, normalizeWinterSettings, applyAtmosphere, matchingAtmosphere, sameSettings,
  };
});
