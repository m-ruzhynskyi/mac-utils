"use strict";
// «Саша показывает экран»: уведомление о людях из истории трансляций. Сервер отвечает «кто в эфире» только на запрос,
// подписанный ключом, а ключ живёт в странице ретранслятора и наружу не выдаётся. Поэтому спрашивает страница: из окна
// трансляции, а когда оно закрыто — та же страница в скрытом окне (`?background`). Здесь — кто начал, о ком не
// сообщать и нужно ли скрытое окно. Тот же расчёт на Mac — ShareStartWatch.

const fs = require("fs");

const ID = /^\d{10}$/;
// Сколько человека не должно быть в эфире, чтобы это была новая трансляция: больше двух опросов (один мог попасть на обрыв у
// ведущего). Страница узнаёт это число из моста (`peopleGapMs`) и при 270 с спрашивает раз в 2 минуты, а не раз в минуту:
// каждый опрос тратит дневной лимит сервера. Число повторено в preload.js и share-people-preload.js (в песочнице модулей нет).
const GAP_MS = 270_000;
const RETRY_MS = 5 * 60_000; // скрытая страница не загрузилась (нет сети)

/** Кто начал с прошлого опроса. Первый опрос — точка отсчёта: о тех, кто показывал экран и раньше, не сообщаем. */
function createWatch() {
  let seen = null;
  return (live, now = Date.now()) => {
    const before = seen;
    seen = new Map([...(before || []), ...live.map((id) => [id, now])].filter(([, at]) => now - at < GAP_MS));
    return before ? live.filter((id) => !before.has(id) || now - before.get(id) >= GAP_MS) : [];
  };
}

function cleanPeople(list) {
  return (Array.isArray(list) ? list : []).filter((p) => p && typeof p.id === "string" && ID.test(p.id)).slice(0, 500)
    .map((p) => ({ id: p.id, name: (typeof p.name === "string" ? p.name.replace(/[\u0000-\u001f]/g, " ").trim().slice(0, 60) : "") || p.id }));
}
const cleanIDs = (list) => (Array.isArray(list) ? list : []).filter((id) => typeof id === "string" && ID.test(id));

/**
 * deps: { file, log, announce({ id, name }), openWindow(), send(message) → странице окна трансляции, enabled(), hasWindow(),
 *   createBackground(onFail) → { close() } }
 */
function createSharePeople(deps) {
  let people = [], muted = new Set(), started = createWatch(), background = null, wanted = null, retry = null;
  try { const saved = JSON.parse(fs.readFileSync(deps.file, "utf8")); people = cleanPeople(saved.people); muted = new Set(cleanIDs(saved.muted)); } catch (_) {}
  function save() { try { fs.writeFileSync(deps.file, JSON.stringify({ people, muted: [...muted] })); } catch (e) { deps.log?.(`people: ${e && e.message}`); } }

  /** Нужна ли скрытая страница: есть о ком спрашивать, функция включена, а окна трансляции нет. */
  function sync() {
    const need = deps.enabled() && !deps.hasWindow() && people.some((p) => !muted.has(p.id));
    if (!need) { clearTimeout(retry); retry = null; background?.close(); background = null; return; }
    if (background || retry) return;
    background = deps.createBackground(() => {
      background?.close(); background = null; clearTimeout(retry);
      retry = setTimeout(() => { retry = null; sync(); }, RETRY_MS);
      retry.unref?.();
    });
  }

  return {
    sync,
    /** Страница загрузилась или история изменилась. fromWindow — страница окна трансляции, а не скрытая. */
    update(list, fromWindow) {
      people = cleanPeople(list);
      muted = new Set([...muted].filter((id) => people.some((p) => p.id === id)));
      save();
      if (fromWindow) { deps.send({ muted: [...muted], ...(wanted ? { watch: wanted } : {}) }); wanted = null; } else sync();
    },
    live(message) {
      if (!deps.enabled()) return;
      const watching = message?.watching;
      for (const id of started(cleanIDs(message?.live))) {
        const person = people.find((p) => p.id === id);
        if (person && !muted.has(id) && id !== watching) deps.announce(person);
      }
    },
    /** «Смотреть»: окно открыто — сразу; закрыто — страница подключится, когда загрузится. */
    watch(id) {
      if (!people.some((p) => p.id === id)) return false;
      if (deps.hasWindow()) deps.send({ watch: id }); else wanted = id;
      deps.openWindow();
      return true;
    },
    setMuted(id, on) {
      if (!people.some((p) => p.id === id)) return false;
      if (on) muted.add(id); else muted.delete(id);
      save();
      if (deps.hasWindow()) deps.send({ muted: [...muted] });
      sync();
      return true;
    },
    dispose() { clearTimeout(retry); background?.close(); background = null; },
  };
}

module.exports = { createSharePeople, createWatch, cleanPeople, GAP_MS };
