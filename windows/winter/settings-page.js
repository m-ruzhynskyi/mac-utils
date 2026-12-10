"use strict";
// Окно «Настройки зимы» (как в макете v6): вкладки Снег, Огни, Мониторы, Общее. Каждое изменение сразу уходит в main
// (winter:set) и применяется к оверлеям; окно перерисовывается по ответу. Строки — по схеме: следующие этапы
// (гости, сияющие звери, звук, обои) добавляют свои вкладки в TABS.
(function () {
  const W = globalThis.WinterCore;
  const T = W.WinterTitles;
  const api = window.winterSettings;
  // Строки — из словаря windows/i18n (winter.*), его отдаёт preload; без него (тесты страницы) видны ключи.
  const I = window.i18n || { lang: "ru", t: (k) => k };
  const t = I.t;
  // Статичные строки разметки: data-i18n — текст, data-i18n-aria-label — подпись для экранного диктора.
  document.documentElement.lang = I.lang;
  for (const n of document.querySelectorAll("[data-i18n]")) n.textContent = t(n.dataset.i18n);
  for (const n of document.querySelectorAll("[data-i18n-aria-label]")) n.setAttribute("aria-label", t(n.dataset.i18nAriaLabel));
  const titles = (group, ids) => Object.fromEntries(Object.keys(ids).map((k) => [k, t(`winter.${group}.${k}`)]));
  const $ = (id) => document.getElementById(id);
  let view = null;
  // Вкладки — по id (wallpaper, snow…): так их открывает и меню трея, на любом языке.
  let tab = new URLSearchParams(location.search).get("tab") || "snow";
  // Обои: превью рисуются один раз; выбранные и строка состояния живут, пока открыто окно.
  const WP = globalThis.WinterWallpapers;
  const thumbs = new Map();
  let wallPick = null, wallNote = "", wallBusy = false;
  const thumb = (id) => {
    if (!thumbs.has(id)) {
      const c = document.createElement("canvas"); c.width = 320; c.height = 180;
      try { WP.render(c.getContext("2d"), id, 320, 180); } catch (_) {}
      thumbs.set(id, c.toDataURL("image/png"));
    }
    return thumbs.get(id);
  };
  /** Нарисовать выбранные обои под самый большой монитор и отдать в main — он ставит их на все экраны. */
  async function applyWallpaper(id) {
    wallBusy = true; wallNote = t("winter.page.wallpaperDrawing"); render(view);
    try {
      const size = await api.wallpaperSize();
      const canvas = new OffscreenCanvas(size.w, size.h);
      WP.render(canvas.getContext("2d"), id, size.w, size.h);
      const blob = await canvas.convertToBlob({ type: "image/png" });
      const r = await api.setWallpaper(id, new Uint8Array(await blob.arrayBuffer()), size);
      wallNote = r && r.ok ? t("winter.page.wallpaperDone") : t("winter.page.wallpaperFailed");
    } catch (_) { wallNote = t("winter.page.wallpaperFailed"); }
    wallBusy = false;
    const v = await api.get(); if (v) render(v);
  }
  async function restoreWallpaper() {
    wallBusy = true; render(view);
    const r = await api.restoreWallpaper().catch(() => null);
    wallNote = r && r.ok ? t("winter.page.wallpaperRestored") : t("winter.page.wallpaperRestoreFailed");
    wallBusy = false;
    const v = await api.get(); if (v) render(v);
  }

  const el = (tag, attrs = {}, ...kids) => {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs)) {
      if (k === "class") n.className = v;
      else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
      else if (k.startsWith("aria-") && typeof v === "boolean") n.setAttribute(k, String(v));
      else if (v === true) n.setAttribute(k, "");
      else if (v !== false && v != null) n.setAttribute(k, String(v));
    }
    for (const kid of kids.flat()) if (kid != null) n.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
    return n;
  };
  const set = async (patch) => { const v = await api.set(patch); if (v) render(v); };

  const row = (title, sub, control, dim) => el("div", { class: "row" + (dim ? " dim" : "") },
    el("div", { class: "grow" }, el("div", { class: "t", id: idOf(title) }, title), sub ? el("div", { class: "s" }, sub) : null), control);
  const idOf = (t) => "t-" + Array.from(t).reduce((h, c) => (h * 31 + c.charCodeAt(0)) >>> 0, 7).toString(36);

  const toggle = (title, sub, key, opts = {}) => {
    const on = opts.value !== undefined ? opts.value : !!view.settings[key];
    return row(title, sub, el("button", { class: "sw", role: "switch", "aria-checked": on, "aria-labelledby": idOf(title), disabled: opts.disabled,
      onclick: () => (opts.onToggle ? opts.onToggle(!on) : set({ [key]: !on })) }), opts.disabled);
  };
  const range = (title, sub, key, disabled, min = 1) => {
    const input = el("input", { type: "range", min, max: 5, step: 1, value: view.settings[key], "aria-labelledby": idOf(title), disabled });
    input.addEventListener("change", () => set({ [key]: Number(input.value) }));
    return row(title, sub, input, disabled);
  };
  const pick = (title, sub, key, options, disabled) => row(title, sub,
    el("div", { class: "seg", role: "group", "aria-labelledby": idOf(title) },
      Object.entries(options).map(([k, label]) => el("button", { "aria-pressed": view.settings[key] === k, disabled, onclick: () => set({ [key]: k }) }, label))), disabled);

  /** Список exe (не копить снег над окнами, пауза, пока впереди): чипы с «×» и поле «Добавить». */
  const exeList = (title, sub, key, placeholder) => {
    const list = view.settings[key];
    const input = el("input", { type: "text", placeholder, "aria-label": t("winter.page.programName", { title }), spellcheck: "false", autocomplete: "off" });
    const add = () => {
      let name = input.value.trim().replace(/^.*[\\/]/, "");
      if (!name) return;
      if (!/\.exe$/i.test(name)) name += ".exe";
      if (list.some((x) => x.toLowerCase() === name.toLowerCase())) { input.value = ""; return; }
      set({ [key]: [...list, name] });
    };
    input.addEventListener("keydown", (e) => { if (e.key === "Enter") add(); });
    return el("div", { class: "row" },
      el("div", { class: "grow" }, el("div", { class: "t" }, title), el("div", { class: "s" }, sub)),
      el("div", { class: "list" },
        list.length ? el("div", { class: "chips" }, list.map((name) => el("span", { class: "chip" }, name,
          el("button", { "aria-label": t("winter.page.remove", { name }), onclick: () => set({ [key]: list.filter((x) => x !== name) }) }, "×"))))
          : el("div", { class: "empty" }, t("winter.page.empty")),
        el("div", { class: "add" }, input, el("button", { class: "btn", onclick: add }, t("winter.page.add")))));
  };

  const TABS = {
    snow: () => {
      const s = view.settings, off = !s.snowOn;
      const atm = W.matchingAtmosphere(s);
      const P = (k) => t(`winter.page.${k}`);
      return [
        row(P("atmosphere"), atm ? null : P("custom"), el("div", { class: "seg", role: "group", "aria-labelledby": idOf(P("atmosphere")) },
          Object.entries(titles("atmosphere", T.ATMOSPHERE)).map(([k, label]) => el("button", { "aria-pressed": atm === k, onclick: async () => { const v = await api.atmosphere(k); if (v) render(v); } }, label)))),
        toggle(P("snowOn"), null, "snowOn"),
        range(P("density"), P("densitySub"), "density", off),
        range(P("flakeSize"), null, "flakeSize", off),
        range(P("speed"), null, "speed", off),
        pick(P("wind"), null, "wind", titles("wind", T.WIND), off),
        range(P("windStrength"), null, "windStrength", off),
        toggle(P("depth"), P("depthSub"), "depth", { disabled: off }),
        toggle(P("driftsOnWindows"), P("driftsOnWindowsSub"), "driftsOnWindows"),
        toggle(P("driftOnDock"), P("driftOnDockSub"), "driftOnDock"),
        toggle(P("driftsOnGround"), P("driftsOnGroundSub"), "driftsOnGround"),
        row(P("clearSnow"), P("clearSnowSub"), el("button", { class: "btn", onclick: () => api.command("clearSnow") }, P("clearSnowButton"))),
      ];
    },
    lights: () => {
      const off = !view.settings.garlandOn, P = (k) => t(`winter.page.${k}`);
      return [
        toggle(P("garland"), P("garlandSub"), "garlandOn"),
        pick(P("mode"), null, "garlandMode", titles("garlandMode", T.GARLAND_MODE), off),
        pick(P("colors"), null, "palette", titles("palette", T.PALETTE), off),
        pick(P("brightness"), null, "garlandBrightness", titles("brightness", T.BRIGHTNESS), off),
        toggle(P("starsAndTrees"), null, "starsAndTrees", { disabled: off }),
        toggle(P("hideOverMaximized"), P("hideOverMaximizedSub"), "hideGarlandOverMaximized", { disabled: off }),
      ];
    },
    guests: () => {
      const s = view.settings, kinds = s.guestKinds, P = (k) => t(`winter.page.${k}`);
      const kind = (k, title, sub) => toggle(title, sub, null, {
        value: kinds.includes(k), onToggle: (on) => set({ guestKinds: on ? [...kinds.filter((x) => x !== k), k] : kinds.filter((x) => x !== k) }) });
      const can = view.canCallGuest || {};
      return [
        kind("penguin", t("winter.guest.penguin"), P("penguinSub")),
        kind("bullfinches", t("winter.guest.bullfinches"), P("bullfinchesSub")),
        kind("hare", t("winter.guest.hare"), P("hareSub")),
        kind("fox", t("winter.guest.fox"), P("foxSub")),
        toggle(P("guestsAuto"), P("guestsAutoSub"), "guestsAuto"),
        row(P("howOften"), null, el("div", { class: "seg", role: "group", "aria-labelledby": idOf(P("howOften")) },
          W.GUEST_INTERVALS.map((m) => el("button", { "aria-pressed": s.guestInterval === m, disabled: !s.guestsAuto, onclick: () => set({ guestInterval: m }) }, m === 60 ? P("hour") : t("winter.page.minutes", { n: m })))),
          !s.guestsAuto),
        row(P("callNow"), P("callGuestSub"),
          el("div", { class: "seg", role: "group", "aria-labelledby": idOf(P("callNow")) },
            Object.entries(titles("guest", W.GUEST_TITLES)).map(([k, title]) => el("button", { disabled: !can[k], onclick: () => api.command(`callGuest:${k}`) }, title)))),
      ];
    },
    glow: () => {
      const s = view.settings, kinds = s.glowKinds, can = view.canCallGlow || {}, P = (k) => t(`winter.page.${k}`);
      const kind = (k, title, sub) => toggle(title, sub, null, {
        value: kinds.includes(k), onToggle: (on) => set({ glowKinds: on ? [...kinds.filter((x) => x !== k), k] : kinds.filter((x) => x !== k) }) });
      return [
        kind("deer", t("winter.glow.deer"), P("deerSub")),
        kind("fox", t("winter.glow.fox"), P("glowFoxSub")),
        kind("owl", t("winter.glow.owl"), P("owlSub")),
        toggle(P("glowAuto"), P("glowAutoSub"), "glowAuto"),
        row(P("howOften"), null, el("div", { class: "seg", role: "group", "aria-labelledby": idOf(P("howOften")) },
          W.GLOW_INTERVALS.map((m) => el("button", { "aria-pressed": s.glowInterval === m, disabled: !s.glowAuto, onclick: () => set({ glowInterval: m }) }, m === 60 ? P("hour") : t("winter.page.minutes", { n: m })))),
          !s.glowAuto),
        range(P("brightness"), null, "glowBrightness"),
        toggle(P("glowLight"), P("glowLightSub"), "glowLight"),
        row(P("callNow"), P("callGlowSub"),
          el("div", { class: "seg", role: "group", "aria-labelledby": idOf(P("callNow")) },
            Object.entries(titles("glow", W.GLOW_TITLES)).map(([k, title]) => el("button", { disabled: !can[k], onclick: () => api.command(`callGlow:${k}`) }, title)))),
      ];
    },
    sound: () => {
      const off = !view.settings.soundOn, P = (k) => t(`winter.page.${k}`);
      return [
        toggle(P("sound"), P("soundSub"), "soundOn"),
        range(P("wind"), null, "soundWind", off, 0),
        range(P("crunch"), P("crunchSub"), "soundCrunch", off, 0),
        range(P("fire"), P("fireSub"), "soundFire", off, 0),
        row(P("silent"), P("silentSub"), null),
      ];
    },
    wallpaper: () => {
      const wv = view.wallpaper || {}, list = WP ? WP.list : [], P = (k) => t(`winter.page.${k}`);
      const pick = wallPick || wv.current || (list[0] && list[0].id);
      const name = (w) => { const k = `winter.wallpaper.${w.id}`, v = t(k); return v === k ? w.title : v; };
      const grid = el("div", { class: "walls", role: "radiogroup", "aria-label": P("wallpapers") }, list.map((w) =>
        el("button", { class: "wall", role: "radio", "aria-checked": w.id === pick, title: name(w), onclick: () => { wallPick = w.id; render(view); } },
          el("img", { src: thumb(w.id), alt: "" }), el("span", {}, name(w), w.id === wv.current ? P("wallpaperCurrent") : ""))));
      return [
        el("div", { class: "row" }, grid),
        row(P("wallpaperApply"), wv.available === false ? P("wallpaperHelperMissing") : P("wallpaperApplySub"),
          el("button", { class: "btn", disabled: wallBusy || wv.available === false || !pick, onclick: () => applyWallpaper(pick) }, P("wallpaperApplyButton"))),
        row(P("wallpaperRestore"), wv.canRestore ? P("wallpaperRestoreSub") : P("wallpaperRestoreNone"),
          el("button", { class: "btn", disabled: wallBusy || !wv.canRestore, onclick: restoreWallpaper }, P("wallpaperRestoreButton")), !wv.canRestore),
        wallNote ? el("div", { class: "row note", role: "status" }, wallNote) : null,
      ];
    },
    displays: () => {
      const s = view.settings, P = (k) => t(`winter.page.${k}`);
      return [
        ...view.displays.map((d) => toggle(d.title, null, null, {
          value: !s.disabledDisplays.includes(d.key),
          onToggle: (on) => set({ disabledDisplays: on ? s.disabledDisplays.filter((k) => k !== d.key) : [...s.disabledDisplays, d.key] }),
        })),
        toggle(P("overFullscreen"), P("overFullscreenSub"), "overFullscreen"),
      ];
    },
    general: () => {
      const P = (k) => t(`winter.page.${k}`);
      return [
        toggle(P("showInCapture"), P("showInCaptureSub"), "showInCapture"),
        toggle(P("pauseDuringBroadcast"), P("pauseDuringBroadcastSub"), "pauseDuringBroadcast"),
        pick(P("performance"), P("performanceSub"), "performance", titles("performance", T.PERFORMANCE)),
        exeList(P("noDriftApps"), P("noDriftAppsSub"), "noDriftApps", P("noDriftAppsPlaceholder")),
        exeList(P("pauseApps"), P("pauseAppsSub"), "pauseApps", P("pauseAppsPlaceholder")),
        row(P("scene"), P("sceneSub"), el("button", { class: "btn", onclick: () => api.command("resetScene") }, P("sceneButton"))),
        row(P("settings"), P("settingsSub"), el("button", { class: "btn", onclick: () => api.command("defaults") }, P("defaultsButton"))),
      ];
    },
  };

  function status(v) {
    const st = v.state;
    if (st.state === "off") return t("winter.page.statusOff");
    if (st.state === "paused") return t(`winter.pause.${W.PAUSE_TITLES && W.PAUSE_TITLES[st.reason] ? st.reason : "user"}`);
    if (v.notes && v.notes.length) return v.notes.join(" · ");
    return t("winter.page.statusRunning");
  }

  function render(v) {
    view = v;
    $("enabled").setAttribute("aria-checked", String(!!v.settings.enabled));
    $("status").textContent = status(v);
    const tabs = $("tabs");
    tabs.replaceChildren(...Object.keys(TABS).map((name) => el("button", { role: "tab", "aria-selected": name === tab, "aria-pressed": name === tab, tabindex: name === tab ? 0 : -1,
      onclick: () => { tab = name; render(view); } }, t(`winter.tab.${name}`))));
    const focused = document.activeElement && document.activeElement.closest(".card") ? document.activeElement.getAttribute("aria-labelledby") || document.activeElement.textContent : null;
    $("card").replaceChildren(...TABS[tab]().filter(Boolean));
    if (focused) { // фокус остаётся на том же переключателе после перерисовки
      const again = [...$("card").querySelectorAll("button,input")].find((n) => (n.getAttribute("aria-labelledby") || n.textContent) === focused);
      again?.focus();
    }
  }

  $("enabled").addEventListener("click", () => set({ enabled: !view.settings.enabled, paused: false }));
  $("tabs").addEventListener("keydown", (e) => {
    if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
    const names = Object.keys(TABS), i = names.indexOf(tab);
    tab = names[(i + (e.key === "ArrowRight" ? 1 : names.length - 1)) % names.length];
    render(view);
    $("tabs").querySelector('[aria-selected="true"]')?.focus();
  });
  api.onChanged((v) => render(v));
  api.onTab((name) => { if (TABS[name]) { tab = name; if (view) render(view); } });
  api.get().then((v) => v && render(v));
})();
