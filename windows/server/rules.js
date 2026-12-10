"use strict";
// Правила под RDP (этап «Сервер»): что делать функциям Share в каждом сеансе. Чистые функции — без Electron.
//
// | Сеанс                       | «Зима»                               | Общий буфер MU Link              | Трансляция          |
// | консоль / RDP-состояние «?» | как настроено                        | как решил Mac                    | как обычно          |
// | RDP активен                 | prefs.winterRdp: эко (по умолч.) /   | пауза, если RDP с этого же Mac и | как обычно          |
// |                             | как обычно / пауза                   | буфер переносит RDP (rdpclip)    |                     |
// | RDP заблокирован            | пауза (как блокировка экрана)        | как в активном RDP               | как обычно          |
// | отключён (никто не смотрит) | пауза, оверлеи спрятаны              | как решил Mac                    | не начинать         |
//
// «Эко» в RDP: 30 к/с, без звука и без сияющих зверей — каждый кадр RDP кодирует на процессоре и гонит по сети.

const WINTER_RDP = ["eco", "normal", "pause"];

/** Адрес без IPv4-в-IPv6 («::ffff:100.64.1.2» → «100.64.1.2»). */
const plainAddress = (a) => String(a || "").replace(/^::ffff:/i, "");
/** Имя для сравнения: Windows App передаёт имя Mac до 15 символов, без пробелов и знаков. */
const nameKey = (n) => String(n || "").toUpperCase().replace(/[^0-9A-ZА-ЯЁ]/g, "").slice(0, 15);

/** RDP с одного из Mac на связи MU Link: совпал адрес клиента или имя. peers: [{ name, address }]. */
function fromLinkedMac(session, peers = []) {
  if (!session || session.kind !== "rdp") return false;
  const addr = plainAddress(session.address);
  const key = nameKey(session.client);
  return peers.some((p) => (addr && plainAddress(p.address) === addr) || (key.length >= 3 && nameKey(p.name) === key));
}

/**
 * session — из session.js (или null — ещё неизвестно); peers — Mac на связи; prefs — { winterRdp }.
 * → { winter: "normal" | "eco" | "pause" | "hide", clipboardViaRdp, broadcastBlocked, fromLinkedMac, remote }
 */
function decide(session, { peers = [], prefs = {} } = {}) {
  const base = { winter: "normal", clipboardViaRdp: false, broadcastBlocked: false, fromLinkedMac: false, remote: false };
  if (!session) return base;
  const linked = fromLinkedMac(session, peers);
  if (session.state === "disconnected") return { ...base, winter: "hide", broadcastBlocked: true, fromLinkedMac: linked, remote: session.kind === "rdp" };
  if (session.kind !== "rdp") return base;
  const mode = WINTER_RDP.includes(prefs.winterRdp) ? prefs.winterRdp : "eco";
  return {
    ...base,
    remote: true,
    fromLinkedMac: linked,
    winter: session.state === "locked" ? "pause" : mode,
    // Буфер переносит сам RDP (rdpclip) — второй путь через MU Link дал бы дубли на Mac и петлю картинок.
    clipboardViaRdp: linked && session.rdpClipboard,
  };
}

/** Поля `status.session` для Mac (MU Link §6.6): без адреса клиента. */
function statusSession(session, rules, idleSec = null) {
  if (!session) return null;
  return {
    kind: session.kind,
    state: session.state,
    client: session.kind === "rdp" ? session.client : "",
    fromLinkedMac: !!rules?.fromLinkedMac,
    clipboardViaRdp: !!rules?.clipboardViaRdp,
    idleSec: Number.isFinite(idleSec) ? Math.max(0, Math.round(idleSec)) : null,
  };
}

module.exports = { decide, fromLinkedMac, statusSession, plainAddress, nameKey, WINTER_RDP };
