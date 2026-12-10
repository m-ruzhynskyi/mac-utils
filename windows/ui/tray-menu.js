"use strict";
// Меню трея MU Station по группам (макет e): шапка — одно предложение состояния, «Открыть MU Station», группы функций с
// заголовками — только включённые, внизу «Функции…», «Параметры…», «Выйти из MU Station…». Сбой группы выпадает один
// (tray.js собирает секции по отдельности), «Выйти» есть всегда.

const i18n = require("../i18n");

/** Заголовок группы — неактивный пункт (у меню Windows нет своих заголовков). */
const header = (title) => ({ label: title.toLocaleUpperCase(), enabled: false });

/**
 * m: { headline, open(), groups: [{ title, items: () => [...] }], update: { pending, line, install() } | null,
 *      features(), params(), quit(), t? (переводчик, по умолчанию — текущий язык i18n) }
 * → { sections: [() => items], core: () => items } для tray.js (каждая секция — своя группа с чертой).
 */
function build(m) {
  const t = (k, p) => (m.t || i18n.t)(k, p);
  const sections = [
    () => [{ label: `MU Station — ${m.headline()}`, enabled: false }, { label: t("station.tray.open"), click: m.open }],
    ...m.groups.map((g) => () => {
      const items = (g.items() || []).filter(Boolean);
      return items.length ? [header(typeof g.title === "function" ? g.title() : g.title), ...items] : [];
    }),
    () => {
      const u = m.update?.();
      return u?.pending ? [{ label: u.line || t("station.tray.updateReady", { v: u.pending }), enabled: false }, { label: t("station.common.updateNow"), click: u.install }] : [];
    },
  ];
  const core = () => [
    { label: t("station.tray.features"), click: m.features },
    { label: t("station.tray.params"), click: m.params },
    { label: t("station.tray.quit"), click: m.quit },
  ];
  return { sections, core };
}

module.exports = { build, header };
