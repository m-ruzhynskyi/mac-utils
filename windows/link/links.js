"use strict";
// Ссылки Mac → ПК (MOON-5, docs/mu-link-protocol.md §6.5): ПК проверяет ссылку сам, не доверяя Mac, и открывает только
// разобранную `URL.href` в браузере по умолчанию. Только http/https: никаких file:, javascript:, data:, ms-settings: и схем
// запуска программ. Удалённая функция — только связанный Mac после ready (§6.1, проверяет сервер).

const MAX_URL = 8192;

/** { ok: true, href } или { ok: false, error: "bad-url" }. */
function checkUrl(raw) {
  if (typeof raw !== "string" || !raw.length || raw.length > MAX_URL) return { ok: false, error: "bad-url" };
  // Пробелы и управляющие символы — не ссылка (и не повод «починить»).
  if (/[\s\u0000-\u001f\u007f]/.test(raw)) return { ok: false, error: "bad-url" };
  let u;
  try { u = new URL(raw); } catch (_) { return { ok: false, error: "bad-url" }; }
  if (u.protocol !== "http:" && u.protocol !== "https:") return { ok: false, error: "bad-url" };
  if (!u.hostname) return { ok: false, error: "bad-url" };
  if (u.username || u.password) return { ok: false, error: "bad-url" };
  if (u.href.length > MAX_URL) return { ok: false, error: "bad-url" };
  return { ok: true, href: u.href };
}

/**
 * Открыть в браузере по умолчанию. openExternal — electron.shell.openExternal (в тестах двойник).
 * null — передано браузеру, строка — код для ack.
 */
async function openUrl(raw, openExternal, log = () => {}) {
  const c = checkUrl(raw);
  if (!c.ok) { log("link: ссылка с Mac отклонена (не http/https или кривая)"); return c.error; }
  try { await openExternal(c.href, { activate: true }); } catch (e) { return String(e && e.message || e); }
  // В журнал — только хост: путь и параметры могут содержать личное.
  log(`link: ссылка с Mac открыта (${new URL(c.href).hostname})`);
  return null;
}

module.exports = { checkUrl, openUrl, MAX_URL };
