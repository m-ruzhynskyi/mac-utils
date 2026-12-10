"use strict";
// Трей — ядро Share (этап «Сервер»): на ПК без монитора это единственный вход. Значок создаёт main.js, модули
// («Удалённые подключения», MU Link, сервер, «Зима», экран) добавляют свои группы. Сбой группы выпадает из меню один,
// остальные и «Выйти» остаются: последняя группа (core) — всегда, при её сбое — запасной «Выйти».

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
  if (!last.length && fallbackQuit) last = [{ label: "Выйти из Mac Utils Share", click: fallbackQuit }];
  if (last.length) groups.push(last);
  return groups.flatMap((g, i) => (i ? [{ type: "separator" }, ...g] : g));
}

/** Значок в трее. options: { icon, tooltip, onClick, sections, core, fallbackQuit, log } */
function createTray(electron, options) {
  const { Tray, Menu, nativeImage } = electron;
  const log = options.log || (() => {});
  const image = options.icon && nativeImage?.createFromPath ? nativeImage.createFromPath(options.icon).resize({ width: 16, height: 16 }) : nativeImage?.createEmpty?.();
  const tray = new Tray(image);
  tray.setToolTip?.(options.tooltip || "Mac Utils Share");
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
    // Подсказка без звука и без модальных окон.
    notify(title, content) { try { tray.displayBalloon?.({ title: String(title), content: String(content), iconType: "info", noSound: true }); } catch (_) {} },
    destroy() { try { tray.destroy?.(); } catch (_) {} },
  };
}

module.exports = { createTray, buildTemplate };
