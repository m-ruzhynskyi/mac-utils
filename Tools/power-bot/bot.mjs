// Бот «есть ли свет дома».
// Основной дом — из .env: лампочка Tapo (прямое питание), запасной датчик роутер (на ИБП), график YASNO.
// Друзья получают свои дома: свой адрес, свой датчик Tapo, свою историю — и не видят чужие (lib/telegram.mjs).
// Read-only API для Mac Utils (только основной дом) — lib/api.mjs.
// Запуск: pm2 start "node --env-file=.env bot.mjs" --name power-bot
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Bot } from 'grammy';
import { listDevices } from './tapo-cloud.mjs';
import { NeedsLogin, createTapoIot, listThings } from './tapo-iot.mjs';
import { createYasno, fetchSchedule, listRegions, resolveGroup, searchCities } from './yasno.mjs';
import { readConfig } from './lib/config.mjs';
import { createApi } from './lib/api.mjs';
import { startLoop } from './lib/loop.mjs';
import { createPowerBot } from './lib/telegram.mjs';

const env = process.env;
const config = readConfig(env);

// лампочка — новое облако Tapo, роутер — старое облако TP-Link
async function readMainSensors() {
  const things = await listThings();
  const bulb = things.find((d) => d.id === config.deviceId);
  if (!bulb) throw new Error('лампочка не найдена в облаке Tapo');
  let routerOnline = null;
  if (config.routerId) {
    const router = (await listDevices().catch(() => [])).find((d) => d.id === config.routerId);
    routerOnline = router ? router.online : null;
  }
  return { bulbOnline: bulb.online, routerOnline };
}

let state = null;
const api = createApi({ config, getState: () => state });
const bot = new Bot(env.BOT_TOKEN);
const power = createPowerBot({
  bot, config, env, dir: dirname(fileURLToPath(import.meta.url)),
  deps: {
    readMainSensors, mainYasno: { resolveGroup, fetchSchedule },
    tapo: (opts) => createTapoIot(opts), NeedsLogin,
    yasno: (o) => createYasno(o), listRegions: () => listRegions(), searchCities: (r, d, q) => searchCities(r, d, q),
    publish: (type, data) => api.publish(type, data),
  },
});
state = power.main.state;

bot.start();
api.start();
if (power.problem) await power.main.send(() => `⚠️ <b>Состояние бота</b>\n${power.problem}`, { adminOnly: true });
// Следующий проход — после конца прошлого: при медленном облаке проходы не накладываются.
startLoop(power.tick, config.pollSec * 1000);
