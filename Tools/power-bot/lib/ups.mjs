// ДБЖ рабочего ПК как датчик света: ViewPower на ПК отдаёт данные монитора (тот же JSON, что опрашивает его страница).
// Только чтение: GET `<UPS_URL>/ViewPower/workstatus/reqMonitorData`, без входа; настройки, управление и тест батареи не трогаем.
// ПК и лампа — на одной линии в одном доме (решение 06.12): пока ПК включён, ДБЖ точнее и быстрее лампы.
// Разбор — как у Share для Windows (windows/link/power.js, parseViewPower): поведение одно и то же.

export const UPS_PATH = '/ViewPower/workstatus/reqMonitorData';
/** Часы монитора отстали больше — ДБЖ, видимо, отключили от USB, а служба отдаёт последнее. */
export const UPS_STALE_MS = 60_000;
const MAX_BYTES = 1 << 20;

/**
 * JSON монитора → { mode: 'ac' | 'battery' | 'unknown', percent, minutesLeft, low, reason }.
 * `workInfo.workMode` — английская строка при любом языке интерфейса: «Line mode» — от сети, «Battery mode» — от батареи;
 * «Battery test», Standby, Fault, Shutdown, «No connection» и незнакомое — unknown (ни ложной пропажи, ни возвращения).
 * Не JSON, «nologin» (на ViewPower поставили пароль), нет `workInfo` — unknown с reason.
 */
export function parseUps(text, now = Date.now()) {
  const unknown = (reason) => ({ mode: 'unknown', percent: null, minutesLeft: null, low: false, reason });
  let d;
  try { d = typeof text === 'string' ? JSON.parse(text) : text; } catch { return unknown(String(text).trim() === 'nologin' ? 'login' : 'format'); }
  const w = d && typeof d === 'object' ? d.workInfo : null;
  if (!w || typeof w !== 'object') return unknown('format');
  const at = Number(w.currentTime?.time);
  if (Number.isFinite(at) && Math.abs(now - at) > UPS_STALE_MS) return unknown('stale');
  const modeText = String(w.workMode || '').toLowerCase();
  // «Battery test» — свет есть, ДБЖ проверяет батарею.
  const mode = /\btest/.test(modeText) ? 'unknown' : /\bbattery\b/.test(modeText) ? 'battery' : /\b(line|eco|bypass)\b/.test(modeText) ? 'ac' : 'unknown';
  if (mode === 'unknown') return unknown('mode');
  // null и "" — не 0 %: Number(null) === 0.
  const num = (v) => (v == null || String(v).trim() === '' ? NaN : Number(v));
  const charge = num(w.batteryCapacity);
  const percent = Number.isFinite(charge) && charge >= 0 && charge <= 100 ? Math.round(charge) : null;
  const remain = num(w.batteryRemainTime);
  const warnings = (Array.isArray(w.warnings) ? w.warnings : [w.warnings]).map((x) => String(x ?? ''));
  const lowWarning = warnings.some((x) => /bat\w*\W*low|low\W*bat/i.test(x));
  return {
    mode,
    percent,
    // На сети ViewPower шлёт 0 — это не «осталось 0 мин».
    minutesLeft: mode === 'battery' && Number.isFinite(remain) && remain > 0 && remain < 10000 ? Math.round(remain) : null,
    low: mode === 'battery' && (lowWarning || (percent != null && percent <= 20)),
    reason: null,
  };
}

/**
 * Один опрос. → показание (`parseUps`) или null — ПК не ответил (выключен, нет связи, таймаут): это норма, не ошибка.
 * Ответ не 200 (302/401 — вход) — unknown с reason 'login' / 'http'.
 */
export async function readUps(baseUrl, { fetchImpl = globalThis.fetch, timeoutMs = 3000, now = Date.now } = {}) {
  // Свежесть — по часам ПК (заголовок Date его ответа), не Pi: часы двух машин могут расходиться.
  let res;
  try {
    res = await fetchImpl(`${String(baseUrl).replace(/\/+$/, '')}${UPS_PATH}?${now()}`, {
      method: 'GET', redirect: 'manual', headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(timeoutMs),
    });
  } catch {
    return null;
  }
  try {
    if (res.status !== 200) {
      await res.body?.cancel?.().catch(() => {});
      return { mode: 'unknown', percent: null, minutesLeft: null, low: false, reason: [301, 302, 303, 401, 403].includes(res.status) ? 'login' : 'http' };
    }
    const tooBig = { mode: 'unknown', percent: null, minutesLeft: null, low: false, reason: 'format' };
    if (Number(res.headers?.get?.('content-length')) > MAX_BYTES) { await res.body?.cancel?.().catch(() => {}); return tooBig; }
    const text = await res.text();
    if (text.length > MAX_BYTES) return tooBig;
    const pcNow = Date.parse(res.headers?.get?.('date') ?? '');
    return parseUps(text, Number.isFinite(pcNow) ? pcNow : now());
  } catch {
    return null;
  }
}
