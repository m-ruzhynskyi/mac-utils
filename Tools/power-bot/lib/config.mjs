// Настройки из окружения (.env). О самом доме в коде нет ничего — всё здесь.
const list = (s) => String(s || '').split(',').map((x) => x.trim()).filter(Boolean);

export function readConfig(env = process.env) {
  const homeTz = env.HOME_TZ;
  if (!homeTz) throw new Error('В .env нет HOME_TZ (часовой пояс дома)');
  new Intl.DateTimeFormat('en', { timeZone: homeTz }); // опечатка в поясе — ошибка сразу
  const defaultTz = env.DISPLAY_TZ || homeTz;
  const users = list(env.CHAT_IDS || env.CHAT_ID).map((x, i) => {
    const [id, tz] = x.split(':');
    return { id, tz: tz || defaultTz, admin: i === 0 };
  });
  if (!users.length) throw new Error('В .env нет CHAT_IDS');
  const tzChoices = list(env.TZ_CHOICES).map((x) => {
    const [tz, label] = x.split('=');
    return { tz, label: label || tz };
  });
  if (!env.DEVICE_ID) throw new Error('В .env нет DEVICE_ID');
  return {
    homeTz,
    defaultTz,
    users,
    tzChoices: tzChoices.length ? tzChoices : [{ tz: homeTz, label: 'время дома' }],
    deviceId: env.DEVICE_ID,
    routerId: env.ROUTER_ID || null,
    pollSec: Number(env.POLL_SEC || 60),
    bulbStaleHours: Number(env.BULB_STALE_HOURS || 8),
    confirmChecks: Number(env.CONFIRM_CHECKS || 2),
    morningHour: Number(env.MORNING_HOUR || 7),
    scheduleEveryMin: Number(env.SCHEDULE_EVERY_MIN || 10),
    // ДБЖ рабочего ПК (ViewPower): адрес ПК в tailnet и порт, например http://<адрес>:15178. Нет — датчика нет.
    ups: { url: env.UPS_URL || null, pollSec: Math.max(5, Number(env.UPS_POLL_SEC || 10)) },
    api: { host: env.API_HOST || 'tailscale', port: Number(env.API_PORT || 8787), token: env.API_TOKEN || '' },
  };
}
