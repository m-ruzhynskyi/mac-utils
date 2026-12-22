"use strict";
// Страница трансляции сообщает, чем кончился просмотр или эфир (window.mu.shareEvent). Здесь — только решение: какой тост
// показать и закрыть ли окно; сами окна — в main.js. Причина и кнопки остаются на странице.

const LOST = new Set(["lost", "not-live", "no-server", "failed", "refused"]);

/**
 * raw — { kind, name, hosting } от страницы; state — { broadcasting, seen (окно перед глазами), canClose (закрытие окна не
 * завершит приложение) }. → null (не наше) или { close, toast: { title, body, name, show } | null }; title, body — ключи словаря.
 */
function decide(raw, state) {
  const kind = raw && typeof raw === "object" ? raw.kind : null;
  const name = typeof raw?.name === "string" ? raw.name.replace(/[\u0000-\u001f]/g, " ").trim().slice(0, 60) : "";
  // Ведущий закончил сам: смотреть больше нечего. Своя трансляция идёт — окно остаётся.
  if (kind === "finished") {
    return { close: !state.broadcasting && raw.hosting !== true && !!state.canClose,
             toast: { title: "station.share.finished", body: name ? "station.share.finishedBody" : "", name, show: false } };
  }
  if (state.seen) return LOST.has(kind) || kind === "host-stopped" ? { close: false, toast: null } : null;
  // refused — новая попытка не поможет (ключ, версия, ID): не обещаем её.
  const body = kind === "refused" ? "station.share.refusedBody" : "station.share.lostBody";
  if (LOST.has(kind)) return { close: false, toast: { title: "station.share.lost", body: name ? body : "", name, show: true } };
  if (kind === "host-stopped") return { close: false, toast: { title: "station.share.stopped", body: "station.share.stoppedBody", name: "", show: true } };
  return null;
}

module.exports = { decide };
