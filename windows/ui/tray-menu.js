"use strict";
// Меню трея MU Station по группам (макет e): шапка — одно предложение состояния, «Открыть MU Station», группы функций с
// заголовками — только включённые, внизу «Функции…», «Параметры…», «Выйти из MU Station…». Сбой группы выпадает один
// (tray.js собирает секции по отдельности), «Выйти» есть всегда.

/** Заголовок группы — неактивный пункт (у меню Windows нет своих заголовков). */
const header = (title) => ({ label: title.toUpperCase(), enabled: false });

/**
 * m: { headline, open(), groups: [{ title, items: () => [...] }], update: { pending, install() } | null,
 *      features(), params(), quit() }
 * → { sections: [() => items], core: () => items } для tray.js (каждая секция — своя группа с чертой).
 */
function build(m) {
  const sections = [
    () => [{ label: `MU Station — ${m.headline()}`, enabled: false }, { label: "Открыть MU Station", click: m.open }],
    ...m.groups.map((g) => () => {
      const items = (g.items() || []).filter(Boolean);
      return items.length ? [header(typeof g.title === "function" ? g.title() : g.title), ...items] : [];
    }),
    () => {
      const u = m.update?.();
      return u?.pending ? [{ label: u.line || `Обновление ${u.pending} скачано`, enabled: false }, { label: "Обновить сейчас", click: u.install }] : [];
    },
  ];
  const core = () => [
    { label: "Функции…", click: m.features },
    { label: "Параметры…", click: m.params },
    { label: "Выйти из MU Station…", click: m.quit },
  ];
  return { sections, core };
}

module.exports = { build, header };
