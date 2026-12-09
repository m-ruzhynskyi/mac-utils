// Склейка проверок, графика и уведомлений. Всё внешнее (облако, Yasno, Telegram, часы) передаётся снаружи.
import { MIN, HOUR, DAY } from './time.mjs';
import { step, upsStep } from './engine.mjs';
import { mergeDays } from './schedule.mjs';
import { announceEvents, announceSchedule, scheduleWarnings } from './notify.mjs';
import { statusPayload } from './api.mjs';

export function createApp({
  state, config, send, save, readSensors, readUps = async () => null, resolveGroup, fetchSchedule, users, publish = () => {},
  env = {}, now = Date.now, onPowerShown = async () => {},
}) {
  const ctx = { state, config, send, now };
  let group = env.YASNO_GROUP || state.sched?.group || null;

  async function checkPower() {
    let reading;
    try {
      reading = await readSensors();
    } catch (e) {
      // Облако не ответило: состояние не меняется.
      state.tapoDownSince ??= new Date(now()).toISOString();
      if (!state.tapoAlerted && now() - Date.parse(state.tapoDownSince) > 10 * MIN) {
        await send(() => `⚠️ <b>Не могу проверить свет</b>\n${e.message}`, { adminOnly: true });
        state.tapoAlerted = true;
      }
      return;
    }
    const recovered = state.tapoAlerted;
    state.tapoDownSince = null;
    state.tapoAlerted = false;
    if (recovered) await send(() => '✅ <b>Связь с облаком Tapo восстановлена</b>', { adminOnly: true });

    await apply(step(state, config, reading, now()));
  }

  /** Опрос ДБЖ ПК (раз в UPS_POLL_SEC): ПК не ответил — показание стареет, решает лампа. */
  async function checkUps() {
    let reading = null;
    try { reading = await readUps(); } catch { reading = null; }
    await apply(upsStep(state, config, reading, now()));
  }

  async function apply(events) {
    const changed = events.some((e) => e.type === 'on' || e.type === 'off');
    if (changed) {
      save(); // сначала записать: после перезапуска то же самое не повторится
      publish('power', statusPayload(state, config, now()));
    }
    await announceEvents(events, ctx);
    if (changed) await onPowerShown();
  }

  async function refreshSchedule() {
    try {
      if (env.YASNO_STREET && env.YASNO_HOUSE && !env.YASNO_GROUP &&
          (!group || !state.groupResolvedAt || now() - Date.parse(state.groupResolvedAt) > DAY)) {
        const r = await resolveGroup(env.YASNO_STREET, env.YASNO_HOUSE);
        if (r.group) { group = r.group; state.groupResolvedAt = new Date(now()).toISOString(); }
        else if (!group) throw new Error(`адрес не найден (${r.error})`);
      }
      if (!group) return;

      const fresh = await fetchSchedule(group);
      const prev = state.sched?.group === group ? state.sched : null;
      const days = mergeDays(prev?.days, fresh.days, now(), config.homeTz);
      state.sched = { group, ...fresh, days, fetchedAt: new Date(now()).toISOString() };
      if (state.schedAlerted) await send(() => '✅ <b>График ДТЕК снова доступен</b>', { adminOnly: true });
      state.schedDownSince = null;
      state.schedAlerted = false;
      if (prev) {
        if (JSON.stringify(prev.days) !== JSON.stringify(days)) {
          publish('schedule', { group, fetchedAt: state.sched.fetchedAt });
        }
        await announceSchedule(prev.days, fresh.days, ctx);
      }
    } catch (e) {
      state.schedDownSince ??= new Date(now()).toISOString();
      if (!state.schedAlerted && now() - Date.parse(state.schedDownSince) > HOUR) {
        await send(() => `⚠️ <b>Не могу получить график ДТЕК</b>\n${e.message}\nСвет проверяю как обычно.`, { adminOnly: true });
        state.schedAlerted = true;
      }
    }
  }

  let tick = 0;
  /** Один проход цикла. */
  async function run() {
    try {
      const every = Math.max(1, Math.round((config.scheduleEveryMin * 60) / config.pollSec));
      if (tick % every === 0) await refreshSchedule();
      if (!config.sensorless) await checkPower();
      await scheduleWarnings({ ...ctx, users });
    } finally {
      tick++;
      save();
    }
  }

  return { run, checkPower, checkUps, refreshSchedule, warnings: () => scheduleWarnings({ ...ctx, users }) };
}
