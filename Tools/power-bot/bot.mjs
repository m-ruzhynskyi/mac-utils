// Бот «есть ли свет дома».
// Факт: ДБЖ рабочего ПК (ViewPower, пока ПК включён), иначе лампочка Tapo (прямое питание), запасной датчик роутер (на ИБП).
// План: график YASNO/ДТЕК по адресу дома. Read-only API для Mac Utils — lib/api.mjs.
// Запуск: pm2 start "node --env-file=.env bot.mjs" --name power-bot
import { fileURLToPath } from 'node:url';
import { Bot, InlineKeyboard } from 'grammy';
import { listDevices } from './tapo-cloud.mjs';
import { listThings } from './tapo-iot.mjs';
import { resolveGroup, fetchSchedule } from './yasno.mjs';
import { readUps } from './lib/ups.mjs';
import { readConfig } from './lib/config.mjs';
import { loadState, saveState } from './lib/state.mjs';
import { DAY, HOUR, MIN, dateIn, hm } from './lib/time.mjs';
import { createApp } from './lib/app.mjs';
import { createApi } from './lib/api.mjs';
import { startLoop } from './lib/loop.mjs';
import { dayText, historyText, statusText } from './lib/text.mjs';
import { staleAfter } from './lib/engine.mjs';

const env = process.env;
const config = readConfig(env);
const ENV_USERS = config.users;
const ADMIN = ENV_USERS[0];
// плюс те, кого админ добавил кнопкой (хранятся в state.users)
const allUsers = () => [...ENV_USERS, ...state.users.filter((u) => !ENV_USERS.some((e) => e.id === u.id))];
const userOf = (chatId) => allUsers().find((u) => u.id === String(chatId));

const bot = new Bot(env.BOT_TOKEN);
const STATE_FILE = fileURLToPath(new URL('./state.json', import.meta.url));
const { state, problem } = loadState(STATE_FILE, { adminId: ADMIN.id, staleMs: staleAfter(config) });
const save = () => saveState(STATE_FILE, state);

// ---------------------------------------------------------------- отправка
// text(tz) → строка: время всегда в часовом поясе получателя.
// В чате держим одно уведомление: перед новым удаляем предыдущее.
async function send(text, { adminOnly = false, only = null } = {}) {
  for (const u of allUsers()) {
    if ((adminOnly && !u.admin) || (only && u.id !== only)) continue;
    for (const m of state.sent.filter((m) => m.chat === u.id)) {
      if (Date.now() - Date.parse(m.at) < 47 * HOUR) await bot.api.deleteMessage(u.id, m.id).catch(() => {});
    }
    state.sent = state.sent.filter((m) => m.chat !== u.id);
    try {
      const msg = await bot.api.sendMessage(u.id, text(u.tz), { parse_mode: 'HTML' });
      state.sent.push({ chat: u.id, id: msg.message_id, at: new Date().toISOString() });
    } catch (e) { console.error(`send ${u.id}:`, e.message); }
  }
  return true;
}

// ---------------------------------------------------------------- датчики
// лампочка — новое облако Tapo, роутер — старое облако TP-Link
async function readSensors() {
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

const api = createApi({ config, getState: () => state });
const app = createApp({
  state, config, env, send, save, readSensors, resolveGroup, fetchSchedule,
  readUps: config.ups.url ? () => readUps(config.ups.url) : undefined,
  users: allUsers, publish: api.publish, onPowerShown: () => renderAllPanels(true),
});

// ---------------------------------------------------------------- панель
const VIEWS = {
  status: { label: '💡 Статус', text: (tz, now) => statusText(state, config, tz, now) },
  today: { label: '🗓 Сегодня', text: (tz, now) => dayText(state, config, dateIn(now, config.homeTz), 'Сегодня', tz, now) },
  tomorrow: { label: '📅 Завтра', text: (tz, now) => dayText(state, config, dateIn(now + DAY, config.homeTz), 'Завтра', tz, now) },
  history: { label: '📊 История', text: (tz, now) => historyText(state, config, now) },
};
const tzOf = (chatId) => userOf(chatId)?.tz || config.defaultTz;
const viewText = (view, tz) => VIEWS[view].text(tz, Date.now()) + `\n\n<i>обновлено ${hm(Date.now(), tz)}</i>`;
function panelKeyboard(active) {
  const kb = new InlineKeyboard();
  ['status', 'today', 'tomorrow', 'history'].forEach((v, i) => {
    kb.text(v === active ? `• ${VIEWS[v].label} •` : VIEWS[v].label, v);
    if (i === 1) kb.row();
  });
  return kb;
}

async function renderPanel(chatId, view, force = false) {
  const p = state.panels[chatId];
  if (!p?.id) return;
  view ??= p.view || 'status';
  const text = viewText(view, tzOf(chatId));
  if (!force && view === p.view && text === p.text) return;
  try {
    await bot.api.editMessageText(chatId, p.id, text, { parse_mode: 'HTML', reply_markup: panelKeyboard(view) });
  } catch (e) {
    if (!String(e.description || e.message).includes('not modified')) console.error('panel:', e.message);
  }
  Object.assign(p, { view, text, editedAt: new Date().toISOString() });
}
const renderAllPanels = async (force = false) => { for (const u of allUsers()) await renderPanel(u.id, undefined, force); };

async function newPanel(chatId) {
  const old = state.panels[chatId];
  if (old?.id) await bot.api.deleteMessage(chatId, old.id).catch(() => {});
  const tmp = await bot.api.sendMessage(chatId, '…', { reply_markup: { remove_keyboard: true } });
  await bot.api.deleteMessage(chatId, tmp.message_id).catch(() => {});
  const text = viewText('status', tzOf(chatId));
  const msg = await bot.api.sendMessage(chatId, text, { parse_mode: 'HTML', reply_markup: panelKeyboard('status') });
  state.panels[chatId] = { id: msg.message_id, view: 'status', text, editedAt: new Date().toISOString() };
  await bot.api.pinChatMessage(chatId, msg.message_id, { disable_notification: true }).catch(() => {});
  save();
}

// ---------------------------------------------------------------- telegram
bot.command('start', async (ctx) => {
  if (!userOf(ctx.chat.id)) {
    const id = String(ctx.chat.id);
    const name = [ctx.from?.first_name, ctx.from?.last_name].filter(Boolean).join(' ') || 'Без имени';
    const nick = ctx.from?.username ? ` (@${ctx.from.username})` : '';
    await ctx.reply('👋 Запрос отправлен. Как только его одобрят, здесь появится панель со светом.');
    const kb = new InlineKeyboard();
    config.tzChoices.forEach((c) => kb.text(`✅ Добавить (${c.label})`, `add:${id}:${c.tz}`).row());
    kb.text('❌ Отклонить', `deny:${id}`);
    await bot.api.sendMessage(ADMIN.id, `🙋 <b>${name}${nick}</b> хочет получать уведомления о свете`,
      { parse_mode: 'HTML', reply_markup: kb });
    state.pendingNames[id] = name;
    return;
  }
  await ctx.deleteMessage().catch(() => {});
  await newPanel(String(ctx.chat.id));
});
bot.use((ctx, next) => (userOf(ctx.chat?.id) ? next() : undefined));
bot.on('callback_query:data', async (ctx) => {
  const view = ctx.callbackQuery.data;
  const [action, targetId, tz] = view.split(':');
  if (['add', 'deny', 'del'].includes(action)) {
    if (String(ctx.chat.id) !== ADMIN.id) return ctx.answerCallbackQuery();
    const name = state.pendingNames?.[targetId] || state.users.find((u) => u.id === targetId)?.name || targetId;
    if (action === 'add') {
      state.users = state.users.filter((u) => u.id !== targetId);
      state.users.push({ id: targetId, tz: tz || config.homeTz, name });
      delete state.pendingNames?.[targetId];
      const label = config.tzChoices.find((c) => c.tz === tz)?.label ?? 'время дома';
      await ctx.editMessageText(`✅ <b>${name}</b> добавлен(а), ${label}`, { parse_mode: 'HTML' });
      await newPanel(targetId).catch((e) => console.error('panel for new user:', e.message));
    } else if (action === 'deny') {
      delete state.pendingNames?.[targetId];
      await ctx.editMessageText(`❌ Запрос от <b>${name}</b> отклонён`, { parse_mode: 'HTML' });
      await bot.api.sendMessage(targetId, 'Запрос не одобрен.').catch(() => {});
    } else if (action === 'del') {
      state.users = state.users.filter((u) => u.id !== targetId);
      const p = state.panels[targetId];
      if (p?.id) await bot.api.deleteMessage(targetId, p.id).catch(() => {});
      delete state.panels[targetId];
      await ctx.editMessageText(`🗑 <b>${name}</b> больше не получает уведомления`, { parse_mode: 'HTML' });
    }
    save();
    return ctx.answerCallbackQuery();
  }
  if (VIEWS[view]) {
    const chatId = String(ctx.chat.id);
    state.panels[chatId] ??= {};
    state.panels[chatId].id = ctx.callbackQuery.message?.message_id ?? state.panels[chatId].id;
    await renderPanel(chatId, view, true);
    save();
  }
  await ctx.answerCallbackQuery().catch(() => {});
});
bot.command('users', async (ctx) => {
  await ctx.deleteMessage().catch(() => {});
  if (String(ctx.chat.id) !== ADMIN.id) return;
  if (!state.users.length) return send(() => '👥 Кроме тебя, никого нет.', { adminOnly: true });
  const kb = new InlineKeyboard();
  state.users.forEach((u) => kb.text(`🗑 ${u.name}`, `del:${u.id}`).row());
  await bot.api.sendMessage(ADMIN.id, '👥 <b>Кто получает уведомления</b>\nНажми, чтобы убрать:', { parse_mode: 'HTML', reply_markup: kb });
});

// любой набранный текст (в том числе старые кнопки) удаляем, чтобы не засорять чат
bot.on('message', async (ctx) => {
  await ctx.deleteMessage().catch(() => {});
  if (!state.panels[String(ctx.chat.id)]?.id) await newPanel(String(ctx.chat.id));
});
bot.catch((e) => console.error(e));

// ---------------------------------------------------------------- цикл
bot.start();
api.start();
if (problem) await send(() => `⚠️ <b>Состояние бота</b>\n${problem}`, { adminOnly: true });
// Следующий проход — после конца прошлого: при медленном облаке проходы не накладываются.
startLoop(async () => {
  await app.run();
  for (const u of allUsers()) {
    const p = state.panels[u.id];
    if (p?.id && (!p.editedAt || Date.now() - Date.parse(p.editedAt) > 5 * MIN)) await renderPanel(u.id);
  }
  save();
}, config.pollSec * 1000);
// ДБЖ ПК — свой цикл раз в UPS_POLL_SEC: пропажа света видна за ≈ 20 с, а не за минуты. Нет UPS_URL — цикла нет.
if (config.ups.url) startLoop(() => app.checkUps(), config.ups.pollSec * 1000);
