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

/**
 * Чем RDP-клиент совпал с Mac на связи MU Link: "address" | "name" | null. peers: [{ name, address }].
 * Адрес клиента RDP сообщает сам клиент (часто LAN-адрес, а не 100.x Tailscale) — поэтому ещё и имя. Windows App режет
 * имя до 15 символов ДО удаления знаков: «Mac-Book-Pro-Office» → «MAC-BOOK-PRO-OF» — сравниваем и так, и префиксом.
 */
function linkMatch(session, peers = []) {
  if (!session || session.kind !== "rdp") return null;
  const addr = plainAddress(session.address);
  if (addr && peers.some((p) => plainAddress(p.address) === addr)) return "address";
  const key = nameKey(session.client);
  if (key.length < 3) return null;
  const full = (n) => String(n || "").toUpperCase().replace(/[^0-9A-ZА-ЯЁ]/g, "");
  const hit = peers.some((p) => {
    const cut = nameKey(String(p.name || "").slice(0, 15)), whole = full(p.name);
    return key === cut || key === nameKey(p.name) || (Math.min(key.length, whole.length) >= 6 && (whole.startsWith(key) || key.startsWith(whole)));
  });
  return hit ? "name" : null;
}
const fromLinkedMac = (session, peers = []) => linkMatch(session, peers) !== null;

/**
 * session — из session.js (или null — ещё неизвестно); peers — Mac на связи; prefs — { winterRdp, rdpRules }.
 * rdpRules: false — «Правила под RDP» выключены: всё как в консоли; трансляция в отключённом сеансе всё равно не начинается.
 * → { winter: "normal" | "eco" | "pause" | "hide", clipboardViaRdp, broadcastBlocked, fromLinkedMac, remote }
 */
function decide(session, { peers = [], prefs = {} } = {}) {
  const base = { winter: "normal", clipboardViaRdp: false, broadcastBlocked: false, fromLinkedMac: false, remote: false };
  if (!session) return base;
  const linked = fromLinkedMac(session, peers);
  // «Правила под RDP» выключены в каталоге — «Зима» как настроена. Буфер через RDP остаётся: это защита от дублей и петли
  // картинок, а не выбор оформления; трансляция в отключённом сеансе невозможна сама по себе.
  const off = prefs.rdpRules === false;
  if (session.state === "disconnected") return { ...base, winter: off ? "normal" : "hide", broadcastBlocked: true, fromLinkedMac: linked, remote: session.kind === "rdp" };
  if (session.kind !== "rdp") return base;
  const mode = WINTER_RDP.includes(prefs.winterRdp) ? prefs.winterRdp : "eco";
  return {
    ...base,
    remote: true,
    fromLinkedMac: linked,
    winter: off ? "normal" : session.state === "locked" ? "pause" : mode,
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

module.exports = { decide, fromLinkedMac, linkMatch, statusSession, plainAddress, nameKey, WINTER_RDP };
