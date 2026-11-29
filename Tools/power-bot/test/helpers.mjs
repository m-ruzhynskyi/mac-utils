import { readConfig } from '../lib/config.mjs';
import { migrate } from '../lib/state.mjs';

export const MIN = 60000, HOUR = 60 * MIN;
export const at = (s) => Date.parse(s);
// Пояса в тестах — произвольные: дом и два получателя с разными датами перехода на летнее время.
export const HOME = 'Europe/Athens';
export const config = (extra = {}) => readConfig({
  HOME_TZ: HOME, CHAT_IDS: '1,2:America/New_York', DEVICE_ID: 'lamp', ROUTER_ID: 'router', ...extra,
});
export const fresh = (now) => migrate({}, { adminId: '1', now });
export const day = (outages, status = 'ScheduleApplies') => ({ status, outages });
export const sched = (days) => ({ group: '1.1', updatedOn: null, fetchedAt: null, days });
/** Отправка как в боте: каждому — текст в его поясе. */
export function recorder(users) {
  const sent = [];
  const send = async (text, { adminOnly = false, only = null } = {}) => {
    for (const u of users) {
      if ((adminOnly && !u.admin) || (only && u.id !== only)) continue;
      sent.push({ to: u.id, text: text(u.tz) });
    }
  };
  return { sent, send };
}
