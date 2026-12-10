"use strict";
// Трей — ядро MU Station (этап «Сервер»): на ПК без монитора это единственный вход. Значок создаёт main.js, группы
// собирает ui/tray-menu.js (связь с Mac, удалённые подключения, трансляция и «Зима» — только включённые). Сбой группы
// выпадает из меню один, остальные и «Выйти» остаются: последняя группа (core) — всегда, при её сбое — запасной «Выйти».

/**
 * sections: [() => items] сверху вниз, между непустыми — черта. core: () => items (экран, выход).
 * fallbackQuit: () => void — если core упал. onError(name, e) — в журнал.
 */
function buildTemplate(sections, core, { fallbackQuit, onError = () => {} } = {}) {
  const groups = [];
  sections.forEach((fn, i) => {
    let items = [];
    try { items = (typeof fn === "function" && fn()) || []; } catch (e) { onError(`группа ${i + 1}`, e); items = []; }
    items = items.filter(Boolean);
    while (items.length && items[0].type === "separator") items.shift();
    while (items.length && items.at(-1).type === "separator") items.pop();
    if (items.length) groups.push(items);
  });
  let last = [];
  try { last = (typeof core === "function" && core()) || []; } catch (e) { onError("выход", e); last = []; }
  if (!last.length && fallbackQuit) last = [{ label: require("./i18n").t("station.tray.quit"), click: fallbackQuit }];
  if (last.length) groups.push(last);
  return groups.flatMap((g, i) => (i ? [{ type: "separator" }, ...g] : g));
}

/** Картинка значка: путь к PNG (с @2x рядом — Electron берёт его сам на 200 %) или пусто. */
function trayImage(nativeImage, icon) {
  if (!icon || !nativeImage?.createFromPath) return nativeImage?.createEmpty?.();
  const img = nativeImage.createFromPath(icon);
  const size = img.getSize?.();
  return size && size.width > 16 ? img.resize({ width: 16, height: 16 }) : img;
}

/**
 * Значок в трее. options: { icon, tooltip, onClick, sections, core, fallbackQuit, log, notify(title, content) } — notify:
 * свои тосты MU Station (ui/toast.js); без него — балун Windows, как раньше.
 */
function createTray(electron, options) {
  const { Tray, Menu, nativeImage } = electron;
  const log = options.log || (() => {});
  const tray = new Tray(trayImage(nativeImage, options.icon));
  tray.setToolTip?.(options.tooltip || "MU Station");
  tray.on?.("click", () => { try { options.onClick?.(); } catch (e) { log(`tray: ${e && e.message}`); } });
  let lastError = null;
  const onError = (name, e) => {
    const line = `tray: ${name} не собралась: ${e && e.message}`;
    if (line !== lastError) { lastError = line; log(line); }
  };
  const template = () => buildTemplate(options.sections || [], options.core, { fallbackQuit: options.fallbackQuit, onError });
  const refresh = () => { try { tray.setContextMenu(Menu.buildFromTemplate(template())); } catch (e) { onError("меню", e); } };
  refresh();
  return {
    refresh, template,
    setIcon(icon) { try { tray.setImage?.(trayImage(nativeImage, icon)); } catch (_) {} },
    setToolTip(text) { try { tray.setToolTip?.(String(text).slice(0, 127)); } catch (_) {} },
    // Подсказка без звука и без модальных окон: свой тост MU Station, без него — балун.
    notify(title, content, extra) {
      if (typeof options.notify === "function") { try { options.notify(String(title), String(content), extra); } catch (e) { log(`tray: тост: ${e && e.message}`); } return; }
      try { tray.displayBalloon?.({ title: String(title), content: String(content), iconType: "info", noSound: true }); } catch (_) {}
    },
    destroy() { try { tray.destroy?.(); } catch (_) {} },
  };
}

module.exports = { createTray, buildTemplate };
