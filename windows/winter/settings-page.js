"use strict";
// Окно «Настройки зимы» (как в макете v6): вкладки Снег, Огни, Мониторы, Общее. Каждое изменение сразу уходит в main
// (winter:set) и применяется к оверлеям; окно перерисовывается по ответу. Строки — по схеме: следующие этапы
// (гости, сияющие звери, звук, обои) добавляют свои вкладки в TABS.
(function () {
  const W = globalThis.WinterCore;
  const T = W.WinterTitles;
  const api = window.winterSettings;
  const $ = (id) => document.getElementById(id);
  let view = null;
  let tab = new URLSearchParams(location.search).get("tab") || "Снег";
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
    wallBusy = true; wallNote = "Рисуем обои…"; render(view);
    try {
      const size = await api.wallpaperSize();
      const canvas = new OffscreenCanvas(size.w, size.h);
      WP.render(canvas.getContext("2d"), id, size.w, size.h);
      const blob = await canvas.convertToBlob({ type: "image/png" });
      const r = await api.setWallpaper(id, new Uint8Array(await blob.arrayBuffer()), size);
      wallNote = r && r.ok ? "Обои стоят на всех экранах. Прежние можно вернуть." : "Не получилось поставить обои.";
    } catch (_) { wallNote = "Не получилось поставить обои."; }
    wallBusy = false;
    const v = await api.get(); if (v) render(v);
  }
  async function restoreWallpaper() {
    wallBusy = true; render(view);
    const r = await api.restoreWallpaper().catch(() => null);
    wallNote = r && r.ok ? "Прежние обои вернулись." : "Прежние обои не нашлись (файл удалён или мониторы сменились).";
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
    const input = el("input", { type: "text", placeholder, "aria-label": `${title}: имя программы`, spellcheck: "false", autocomplete: "off" });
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
          el("button", { "aria-label": `Убрать ${name}`, onclick: () => set({ [key]: list.filter((x) => x !== name) }) }, "×"))))
          : el("div", { class: "empty" }, "Пусто"),
        el("div", { class: "add" }, input, el("button", { class: "btn", onclick: add }, "Добавить"))));
  };

  const TABS = {
    "Снег": () => {
      const s = view.settings, off = !s.snowOn;
      const atm = W.matchingAtmosphere(s);
      return [
        row("Атмосфера", atm ? null : "Свои настройки", el("div", { class: "seg", role: "group", "aria-labelledby": idOf("Атмосфера") },
          Object.entries(T.ATMOSPHERE).map(([k, label]) => el("button", { "aria-pressed": atm === k, onclick: async () => { const v = await api.atmosphere(k); if (v) render(v); } }, label)))),
        toggle("Снег идёт", null, "snowOn"),
        range("Плотность", "5 уровней", "density", off),
        range("Размер снежинок", null, "flakeSize", off),
        range("Скорость", null, "speed", off),
        pick("Ветер", null, "wind", T.WIND, off),
        range("Сила ветра", null, "windStrength", off),
        toggle("Глубина", "Три слоя снега с разным размытием", "depth", { disabled: off }),
        toggle("Сугробы на окнах", "Встряхните окно — снег осыплется", "driftsOnWindows"),
        toggle("Сугроб на панели задач", "Только когда панель внизу и не скрывается", "driftOnDock"),
        toggle("Сугробы внизу экрана", "Если панели задач внизу нет", "driftsOnGround"),
        row("Расчистить снег", "Сугробы осыплются, снег пойдёт заново", el("button", { class: "btn", onclick: () => api.command("clearSnow") }, "Расчистить")),
      ];
    },
    "Огни": () => {
      const off = !view.settings.garlandOn;
      return [
        toggle("Гирлянда", "По верхнему краю экрана", "garlandOn"),
        pick("Режим", null, "garlandMode", T.GARLAND_MODE, off),
        pick("Цвета", null, "palette", T.PALETTE, off),
        pick("Яркость", null, "garlandBrightness", T.BRIGHTNESS, off),
        toggle("Звёздочки и ёлочки", null, "starsAndTrees", { disabled: off }),
        toggle("Прятать над развёрнутыми окнами", "Чтобы не закрывать кнопки «свернуть» и «закрыть»", "hideGarlandOverMaximized", { disabled: off }),
      ];
    },
    "Гости": () => {
      const s = view.settings, kinds = s.guestKinds;
      const kind = (k, title, sub) => toggle(title, sub, null, {
        value: kinds.includes(k), onToggle: (on) => set({ guestKinds: on ? [...kinds.filter((x) => x !== k), k] : kinds.filter((x) => x !== k) }) });
      const can = view.canCallGuest || {};
      return [
        kind("penguin", "Пингвинёнок", "Ходит вперевалку, хлопает крылышками"),
        kind("bullfinches", "Снегири", "Пара: садятся на окна и сугробы"),
        kind("hare", "Заяц", "Беляк, прыгает по сугробу"),
        kind("fox", "Лиса", "Мышкует — ныряет в снег"),
        toggle("Заходят сами", "Уходят через 1–3 минуты. Одновременно не больше трёх", "guestsAuto"),
        row("Как часто", null, el("div", { class: "seg", role: "group", "aria-labelledby": idOf("Как часто") },
          W.GUEST_INTERVALS.map((m) => el("button", { "aria-pressed": s.guestInterval === m, disabled: !s.guestsAuto, onclick: () => set({ guestInterval: m }) }, m === 60 ? "час" : `${m} мин`))),
          !s.guestsAuto),
        row("Позвать сейчас", "Гость придёт на монитор, где курсор. Под курсор не заходят, на кнопки заголовка не садятся; клик по гостю — он отзовётся",
          el("div", { class: "seg", role: "group", "aria-labelledby": idOf("Позвать сейчас") },
            Object.entries(W.GUEST_TITLES).map(([k, title]) => el("button", { disabled: !can[k], onclick: () => api.command(`callGuest:${k}`) }, title)))),
      ];
    },
    "Сияющие": () => {
      const s = view.settings, kinds = s.glowKinds, can = view.canCallGlow || {};
      const kind = (k, title, sub) => toggle(title, sub, null, {
        value: kinds.includes(k), onToggle: (on) => set({ glowKinds: on ? [...kinds.filter((x) => x !== k), k] : kinds.filter((x) => x !== k) }) });
      return [
        kind("deer", "Олень", "Выходит из света, нюхает снег, уходит"),
        kind("fox", "Лиса", "Пробегает рысцой, оглядывается"),
        kind("owl", "Сова", "Прилетает на край окна, вертит головой"),
        toggle("Приходят сами", "Один зверь на монитор, на полминуты", "glowAuto"),
        row("Как часто", null, el("div", { class: "seg", role: "group", "aria-labelledby": idOf("Как часто") },
          W.GLOW_INTERVALS.map((m) => el("button", { "aria-pressed": s.glowInterval === m, disabled: !s.glowAuto, onclick: () => set({ glowInterval: m }) }, m === 60 ? "час" : `${m} мин`))),
          !s.glowAuto),
        range("Яркость", null, "glowBrightness"),
        toggle("Отсвет", "Свет зверя на снегу и окнах рядом", "glowLight"),
        row("Позвать сейчас", "Зверь придёт на монитор, где курсор",
          el("div", { class: "seg", role: "group", "aria-labelledby": idOf("Позвать сейчас") },
            Object.entries(W.GLOW_TITLES).map(([k, title]) => el("button", { disabled: !can[k], onclick: () => api.command(`callGlow:${k}`) }, title)))),
      ];
    },
    "Звук": () => {
      const off = !view.settings.soundOn;
      return [
        toggle("Звук", "Выключен, пока его не включить здесь или в меню; пресеты «Атмосферы» его не включают", "soundOn"),
        range("Ветер", null, "soundWind", off, 0),
        range("Хруст снега", "Иногда кто-то проходит по снегу", "soundCrunch", off, 0),
        range("Камин", "Тихий гул и потрескивание", "soundFire", off, 0),
        row("Когда молчит", "На паузе и при заблокированном экране, пока занят микрофон (созвон) и пока идёт трансляция со звуком", null),
      ];
    },
    "Обои": () => {
      const wv = view.wallpaper || {}, list = WP ? WP.list : [];
      const pick = wallPick || wv.current || (list[0] && list[0].id);
      const grid = el("div", { class: "walls", role: "radiogroup", "aria-label": "Обои" }, list.map((w) =>
        el("button", { class: "wall", role: "radio", "aria-checked": w.id === pick, title: w.title, onclick: () => { wallPick = w.id; render(view); } },
          el("img", { src: thumb(w.id), alt: "" }), el("span", {}, w.title, w.id === wv.current ? " · сейчас" : ""))));
      return [
        el("div", { class: "row" }, grid),
        row("Поставить на все экраны", wv.available === false ? "Помощник mu-winter.exe не найден" : "Сама зима обои не меняет — только эта кнопка",
          el("button", { class: "btn", disabled: wallBusy || wv.available === false || !pick, onclick: () => applyWallpaper(pick) }, "Поставить")),
        row("Вернуть прежние", wv.canRestore ? "Каждому монитору — его прежние обои" : "Нечего возвращать: наши обои не ставились",
          el("button", { class: "btn", disabled: wallBusy || !wv.canRestore, onclick: restoreWallpaper }, "Вернуть"), !wv.canRestore),
        wallNote ? el("div", { class: "row note", role: "status" }, wallNote) : null,
      ];
    },
    "Мониторы": () => {
      const s = view.settings;
      return [
        ...view.displays.map((d) => toggle(d.title, null, null, {
          value: !s.disabledDisplays.includes(d.key),
          onToggle: (on) => set({ disabledDisplays: on ? s.disabledDisplays.filter((k) => k !== d.key) : [...s.disabledDisplays, d.key] }),
        })),
        toggle("Над полноэкранными программами", "Иначе там зимы нет: игры, видео на весь экран, презентации", "overFullscreen"),
      ];
    },
    "Общее": () => [
      toggle("Показывать на снимках, записи и в трансляции", "Зрители увидят снег и огни", "showInCapture"),
      toggle("Пауза во время трансляции", "Снег замирает, пока идёт эфир MU Station", "pauseDuringBroadcast"),
      pick("Производительность", "На батарее всегда Эко", "performance", T.PERFORMANCE),
      exeList("Не копить снег над окнами", "Программы, на окнах которых сугробов не будет", "noDriftApps", "Например, Photoshop.exe"),
      exeList("Пауза, пока впереди", "Зима замирает, когда эта программа на переднем плане", "pauseApps", "Например, Moonlight.exe"),
      row("Сцена", "Убрать накопленный снег", el("button", { class: "btn", onclick: () => api.command("resetScene") }, "Сбросить")),
      row("Настройки", "Вернуть значения по умолчанию", el("button", { class: "btn", onclick: () => api.command("defaults") }, "По умолчанию")),
    ],
  };

  function status(v) {
    const st = v.state;
    if (st.state === "off") return "Пока выключена, MU Station работает как раньше.";
    if (st.state === "paused") return (W.PAUSE_TITLES && W.PAUSE_TITLES[st.reason]) || "Пауза";
    if (v.notes && v.notes.length) return v.notes.join(" · ");
    return "Идёт. Клики проходят сквозь снег.";
  }

  function render(v) {
    view = v;
    $("enabled").setAttribute("aria-checked", String(!!v.settings.enabled));
    $("status").textContent = status(v);
    const tabs = $("tabs");
    tabs.replaceChildren(...Object.keys(TABS).map((name) => el("button", { role: "tab", "aria-selected": name === tab, "aria-pressed": name === tab, tabindex: name === tab ? 0 : -1,
      onclick: () => { tab = name; render(view); } }, name)));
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
