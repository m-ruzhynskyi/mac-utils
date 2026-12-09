// Telegram-часть: дома, панели, настройки, приглашения. Всё внешнее (облака, YASNO, файлы) — в deps,
// поэтому бота целиком можно прогнать в тесте через bot.handleUpdate с поддельным Telegram.
//
// Изоляция: у каждого дома своё состояние (свой файл), свои люди, свои уведомления и панель.
// Чат состоит ровно в одном доме и видит только его. Админ (первый в CHAT_IDS) одобряет новых людей
// и может удалить чужой дом, но ни адреса, ни света, ни истории чужих домов бот ему не показывает.
import { existsSync, mkdirSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { InlineKeyboard } from 'grammy';
import { DAY, HOUR, MIN, dateIn, hm } from './time.mjs';
import { loadState, saveState } from './state.mjs';
import { createApp } from './app.mjs';
import { staleAfter } from './engine.mjs';
import { dayText, statusText } from './text.mjs';
import { statsText } from './stats.mjs';
import { loadKey, open, seal } from './secrets.mjs';
import {
  addMember, createHome, createInvite, deleteHome, homeOfChat, loadRegistry, removeMember, saveRegistry, useInvite,
} from './registry.mjs';
import { addressLabel, createWizard } from './wizard.mjs';

export const FRIEND_TZ = 'Europe/Kyiv'; // графики YASNO — Украина
const EXTRA_TZ = [
  { tz: 'Europe/Kyiv', label: 'Украина' }, { tz: 'Europe/Berlin', label: 'Германия' },
  { tz: 'Europe/Warsaw', label: 'Польша' }, { tz: 'Europe/London', label: 'Лондон' },
];
const esc = (s) => String(s ?? '').replace(/[<>&]/g, (c) => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;' }[c]));
const nameOf = (from) => [from?.first_name, from?.last_name].filter(Boolean).join(' ') || 'Без имени';

/**
 * deps: {
 *   readMainSensors(), mainYasno: { resolveGroup, fetchSchedule },
 *   tapo({ session, onSession }) → { listThings, login, submitCode, session }, NeedsLogin,
 *   yasno({ region, dso, cityId }), listRegions(), searchCities(region, dso, q),
 *   publish(type, data), now()
 * }
 */
export function createPowerBot({ bot, config, env = {}, dir, deps, log = console }) {
  const now = deps.now ?? Date.now;
  const ENV_USERS = config.users;
  const ADMIN = ENV_USERS[0];
  const HOMES_DIR = join(dir, 'homes');
  const HOMES_FILE = join(dir, 'homes.json');
  mkdirSync(HOMES_DIR, { recursive: true, mode: 0o700 });
  const KEY = loadKey(join(dir, 'secret.key'));
  const registry = loadRegistry(HOMES_FILE);
  const saveReg = () => saveRegistry(HOMES_FILE, registry);
  const staleMs = staleAfter(config);
  const tzChoices = [...config.tzChoices, ...EXTRA_TZ].filter((c, i, all) => all.findIndex((x) => x.tz === c.tz) === i);
  const tzLabel = (tz) => tzChoices.find((c) => c.tz === tz)?.label ?? tz;
  const wizard = createWizard({
    listRegions: deps.listRegions, searchCities: deps.searchCities, yasno: deps.yasno,
    tapo: () => deps.tapo({ session: {}, onSession: () => {} }),
  });
  const drafts = new Map(); // chatId → черновик мастера (только в памяти)

  // ---------------------------------------------------------------- дома
  const homes = new Map(); // id → runtime

  function runtime({ id, state, stateFile, cfg, members, readSensors, readUps, yasno, appEnv, isMain }) {
    const home = { id, state, config: cfg, members, isMain };
    home.save = () => saveState(stateFile, state);
    home.send = (text, opts) => sendTo(home, text, opts);
    home.app = createApp({
      state, config: cfg, env: appEnv, send: home.send, save: home.save, readSensors, readUps,
      resolveGroup: yasno?.resolveGroup, fetchSchedule: yasno?.fetchSchedule, users: members, now,
      publish: isMain ? deps.publish : () => {}, onPowerShown: () => renderHome(home, true),
    });
    return home;
  }

  // Дом из .env: как раньше, состояние в state.json.
  const mainFile = join(dir, 'state.json');
  const { state: mainState, problem } = loadState(mainFile, { adminId: ADMIN.id, staleMs, now: now() });
  const mainMembers = () => [
    ...ENV_USERS.map((u) => ({ ...u, tz: mainState.tzOverride[u.id] ?? u.tz, name: u.admin ? 'Ты' : (mainState.users.find((x) => x.id === u.id)?.name ?? u.id) })),
    ...mainState.users.filter((u) => !ENV_USERS.some((e) => e.id === u.id)),
  ];
  const main = runtime({
    id: 'main', state: mainState, stateFile: mainFile, cfg: config, members: mainMembers, isMain: true,
    // ДБЖ рабочего ПК — только у основного дома (ПК и лампа на одной линии); у друзей его нет.
    readSensors: deps.readMainSensors, readUps: deps.readMainUps, yasno: deps.mainYasno, appEnv: env,
  });
  homes.set('main', main);

  function friendHome(meta) {
    const stateFile = join(HOMES_DIR, `${meta.id}.json`);
    const { state } = loadState(stateFile, { adminId: meta.owner, staleMs, now: now() });
    const cfg = {
      ...config, homeTz: FRIEND_TZ, defaultTz: FRIEND_TZ, users: [],
      deviceId: meta.sensor?.deviceId ?? null, routerId: null, sensorless: !meta.sensor,
    };
    const members = () => (registry.homes[meta.id]?.members ?? []).map((m) => ({ ...m, admin: m.id === meta.owner }));
    let readSensors = null;
    if (meta.sensor) {
      const tapo = deps.tapo({
        session: open(KEY, meta.sensor.session) ?? {},
        onSession: (s) => { const h = registry.homes[meta.id]; if (h?.sensor) { h.sensor.session = seal(KEY, s); saveReg(); } },
      });
      readSensors = async () => {
        let things;
        try {
          things = await tapo.listThings();
        } catch (e) {
          if (e instanceof deps.NeedsLogin) {
            const h = registry.homes[meta.id];
            if (h?.sensor && !h.sensor.needsLogin) { h.sensor.needsLogin = true; saveReg(); }
            throw new Error('вход в Tapo устарел: ⚙️ Настройки → 🔌 Датчик → подключить заново');
          }
          throw e;
        }
        const t = things.find((d) => d.id === meta.sensor.deviceId);
        if (!t) throw new Error('датчик не найден в аккаунте Tapo');
        return { bulbOnline: t.online, routerOnline: null };
      };
    }
    const a = meta.address;
    const yasno = a ? deps.yasno({ region: a.regionId, dso: a.dsoId, cityId: a.cityId }) : null;
    const appEnv = a ? { YASNO_STREET: a.street, YASNO_HOUSE: a.house } : {};
    return runtime({ id: meta.id, state, stateFile, cfg, members, readSensors, yasno, appEnv, isMain: false });
  }
  for (const meta of Object.values(registry.homes)) homes.set(meta.id, friendHome(meta));

  /** Пересобрать дом после смены адреса или датчика; reset(state) — что обнулить. */
  function rebuild(id, reset = () => {}) {
    const old = homes.get(id);
    reset(old.state);
    old.save();
    homes.set(id, friendHome(registry.homes[id]));
    return homes.get(id);
  }

  function homeOf(chatId) {
    const id = String(chatId);
    if (mainMembers().some((u) => u.id === id)) return main;
    const meta = homeOfChat(registry, id);
    return meta ? homes.get(meta.id) : null;
  }
  const memberOf = (home, chatId) => home.members().find((u) => u.id === String(chatId));
  const ownerOf = (home) => (home.isMain ? ADMIN.id : registry.homes[home.id]?.owner);
  const isOwner = (home, chatId) => ownerOf(home) === String(chatId);
  const tzOf = (home, chatId) => memberOf(home, chatId)?.tz ?? home.config.defaultTz;

  // ---------------------------------------------------------------- отправка
  // text(tz) → строка. В чате держим одно уведомление: перед новым удаляем предыдущее.
  async function sendTo(home, text, { adminOnly = false, only = null } = {}) {
    const { state } = home;
    for (const u of home.members()) {
      if ((adminOnly && !u.admin) || (only && u.id !== only)) continue;
      for (const m of state.sent.filter((m) => m.chat === u.id)) {
        if (now() - Date.parse(m.at) < 47 * HOUR) await bot.api.deleteMessage(u.id, m.id).catch(() => {});
      }
      state.sent = state.sent.filter((m) => m.chat !== u.id);
      try {
        const msg = await bot.api.sendMessage(u.id, text(u.tz), { parse_mode: 'HTML' });
        state.sent.push({ chat: u.id, id: msg.message_id, at: new Date(now()).toISOString() });
      } catch (e) { log.error(`send ${u.id}:`, e.message); }
    }
    return true;
  }

  // ---------------------------------------------------------------- экраны панели
  const VIEWS = {
    status: { label: '💡 Статус', text: (h, tz, t) => statusText(h.state, h.config, tz, t) },
    today: { label: '🗓 Сегодня', text: (h, tz, t) => dayText(h.state, h.config, dateIn(t, h.config.homeTz), 'Сегодня', tz, t) },
    tomorrow: { label: '📅 Завтра', text: (h, tz, t) => dayText(h.state, h.config, dateIn(t + DAY, h.config.homeTz), 'Завтра', tz, t) },
    stats: { label: '📊 Статистика', text: (h, tz, t) => statsText(h.state, h.config, tz, t) },
  };
  function mainKeyboard(active) {
    const kb = new InlineKeyboard();
    ['status', 'today', 'tomorrow', 'stats'].forEach((v, i) => {
      kb.text(v === active ? `• ${VIEWS[v].label} •` : VIEWS[v].label, v);
      if (i % 2 === 1) kb.row();
    });
    return kb.text('⚙️ Настройки', 'set');
  }
  const kbFrom = (rows) => {
    const kb = new InlineKeyboard();
    for (const row of rows) { for (const [label, data] of row) kb.text(label, data); kb.row(); }
    return kb;
  };

  function settingsScreen(home, chatId) {
    const owner = isOwner(home, chatId);
    const meta = registry.homes[home.id];
    const lines = ['⚙️ <b>Настройки</b>'];
    if (home.isMain) {
      lines.push('🏠 <b>Основной дом</b>' + (owner ? ' · ты владелец' : ''));
      if (owner) {
        lines.push(`📍 Адрес и 🔌 датчики — из .env${home.state.sched?.group ? ` (группа ${home.state.sched.group})` : ''}`);
      }
    } else {
      lines.push(`🏠 <b>${esc(meta.name)}</b>${owner ? ' · ты владелец' : ''}`);
      lines.push(`📍 Адрес: ${meta.address ? `${esc(addressLabel(meta.address))} · группа ${meta.address.group}` : 'не задан'}`);
      const s = meta.sensor;
      const online = home.state.sensors?.lamp;
      lines.push(`🔌 Датчик: ${!s ? 'нет — только график' : s.needsLogin ? `${esc(s.name)} · ⚠️ нужно подключить заново`
        : `${esc(s.name)}${online === undefined ? '' : online ? ' · 🟢 в сети' : ' · ⚪️ не в сети'}`}`);
    }
    lines.push(`🕐 Время в сообщениях: ${esc(tzLabel(tzOf(home, chatId)))}`, `👥 Участников: ${home.members().length}`,
      '<i>Этот дом и его данные видят только его участники.</i>');
    const rows = [];
    if (owner && !home.isMain) rows.push([['📍 Адрес', 'set:addr'], ['🔌 Датчик', 'set:sensor']]);
    rows.push(owner ? [['🕐 Время', 'set:tz'], ['👥 Участники', 'set:members']] : [['🕐 Время', 'set:tz']]);
    if (owner && !home.isMain) rows.push([['🗑 Удалить дом', 'set:delete']]);
    if (!owner) rows.push([['🚪 Выйти из дома', 'set:leave']]);
    rows.push([['◀️ Назад', 'status']]);
    return { text: lines.join('\n'), kb: kbFrom(rows) };
  }

  function membersScreen(home, chatId, invite = null) {
    const owner = ownerOf(home);
    const lines = ['👥 <b>Участники</b>', ...home.members().map((m) => `• ${esc(m.id === owner ? `${m.name} (владелец)` : m.name)} · ${esc(tzLabel(m.tz))}`)];
    const rows = home.members().filter((m) => m.id !== owner && !(home.isMain && ENV_USERS.some((e) => e.id === m.id)))
      .map((m) => [[`🗑 ${m.name}`, `rm:${m.id}`]]);
    if (invite) {
      lines.push('', '🔗 <b>Ссылка-приглашение</b> (одна, на сутки):', `https://t.me/${bot.botInfo.username}?start=j${invite}`,
        '<i>Перешли её тому, кого хочешь добавить: он сразу увидит свет этого дома.</i>');
    }
    rows.push([['🔗 Пригласить', 'inv']], [['◀️ Назад', 'set']]);
    return { text: lines.join('\n'), kb: kbFrom(rows) };
  }

  function tzScreen(home, chatId) {
    const cur = tzOf(home, chatId);
    return {
      text: `🕐 <b>Время в сообщениях</b>\nСейчас: ${esc(tzLabel(cur))} (${hm(now(), cur)})\nГрафик всё равно по времени дома, это только показ.`,
      kb: kbFrom([...tzChoices.map((c) => [[`${c.tz === cur ? '• ' : ''}${c.label}`, `tz:${c.tz}`]]), [['◀️ Назад', 'set']]]),
    };
  }

  function sensorScreen(home) {
    const s = registry.homes[home.id].sensor;
    const rows = [[[s ? '🔁 Подключить заново / другое' : '➕ Подключить Tapo', 'set:sensor:new']]];
    if (s) rows.push([['❌ Отключить датчик', 'set:sensor:off']]);
    rows.push([['◀️ Назад', 'set']]);
    return {
      text: '🔌 <b>Датчик света</b>\n' + (s ? `Сейчас: ${esc(s.name)}${s.needsLogin ? ' · ⚠️ вход устарел' : ''}` : 'Сейчас датчика нет, бот показывает только график.') +
        '\n\nНужна лампочка или розетка Tapo, включённая в сеть напрямую. Без неё бот не знает, есть ли свет на самом деле.',
      kb: kbFrom(rows),
    };
  }

  const confirmScreen = (text, yes) => ({ text, kb: kbFrom([[['✅ Да', yes], ['◀️ Нет', 'set']]]) });

  function screen(home, chatId, view, extra) {
    const t = now();
    if (VIEWS[view]) {
      return { text: VIEWS[view].text(home, tzOf(home, chatId), t) + `\n\n<i>обновлено ${hm(t, tzOf(home, chatId))}</i>`, kb: mainKeyboard(view) };
    }
    if (view === 'set') return settingsScreen(home, chatId);
    if (view === 'members') return membersScreen(home, chatId, extra);
    if (view === 'tz') return tzScreen(home, chatId);
    if (view === 'sensor') return sensorScreen(home);
    if (view === 'delete') return confirmScreen('🗑 <b>Удалить дом?</b>\nПропадут настройки, история и статистика, участники перестанут получать уведомления.', 'delete!');
    if (view === 'leave') return confirmScreen('🚪 <b>Выйти из дома?</b>\nПанель и уведомления пропадут.', 'leave!');
    if (view === 'wizard') return { text: extra.text, kb: kbFrom(extra.buttons) };
    return screen(home, chatId, 'status');
  }

  // ---------------------------------------------------------------- панель
  async function render(home, chatId, view, { force = false, extra = null, flash = null } = {}) {
    const p = home.state.panels[chatId];
    if (!p?.id) return;
    view ??= p.view || 'status';
    let { text, kb } = screen(home, chatId, view, extra);
    if (flash) text = `${flash}\n\n${text}`;
    if (!force && view === p.view && text === p.text) return;
    try {
      await bot.api.editMessageText(chatId, p.id, text, { parse_mode: 'HTML', reply_markup: kb, link_preview_options: { is_disabled: true } });
    } catch (e) {
      if (!String(e.description || e.message).includes('not modified')) log.error('panel:', e.message);
    }
    Object.assign(p, { view, text, editedAt: new Date(now()).toISOString() });
  }
  // Сами обновляются только экраны со светом; настройки и мастер не трогаем.
  async function renderHome(home, force = false) {
    for (const u of home.members()) {
      const p = home.state.panels[u.id];
      if (p?.id && VIEWS[p.view ?? 'status']) await render(home, u.id, undefined, { force });
    }
  }

  async function newPanel(home, chatId) {
    const old = home.state.panels[chatId];
    if (old?.id) await bot.api.deleteMessage(chatId, old.id).catch(() => {});
    const tmp = await bot.api.sendMessage(chatId, '…', { reply_markup: { remove_keyboard: true } });
    await bot.api.deleteMessage(chatId, tmp.message_id).catch(() => {});
    const { text, kb } = screen(home, chatId, 'status');
    const msg = await bot.api.sendMessage(chatId, text, { parse_mode: 'HTML', reply_markup: kb });
    home.state.panels[chatId] = { id: msg.message_id, view: 'status', text, editedAt: new Date(now()).toISOString() };
    await bot.api.pinChatMessage(chatId, msg.message_id, { disable_notification: true }).catch(() => {});
    home.save();
  }

  async function dropPanel(home, chatId) {
    const p = home.state.panels[chatId];
    if (p?.id) await bot.api.deleteMessage(chatId, p.id).catch(() => {});
    for (const m of home.state.sent.filter((m) => m.chat === chatId)) await bot.api.deleteMessage(chatId, m.id).catch(() => {});
    delete home.state.panels[chatId];
    home.state.sent = home.state.sent.filter((m) => m.chat !== chatId);
    drafts.delete(chatId);
  }

  // ---------------------------------------------------------------- мастер
  async function wizardStep(home, chatId, result) {
    if (result.cancelled) { drafts.delete(chatId); return render(home, chatId, 'set', { force: true }); }
    if (result.draft) drafts.set(chatId, result.draft); else drafts.delete(chatId);
    if (!result.done) return render(home, chatId, 'wizard', { force: true, extra: result });
    const meta = registry.homes[home.id];
    if (result.done.address) {
      meta.address = result.done.address;
      saveReg();
      home = rebuild(home.id, (s) => { s.sched = null; s.groupResolvedAt = null; s.notified = {}; s.emergencyNotified = null; });
      await home.app.refreshSchedule().catch((e) => log.error('schedule:', e.message));
      home.save();
    }
    if (result.done.sensor) {
      const { session, ...rest } = result.done.sensor;
      const fresh = !meta.sensor;
      meta.sensor = { ...rest, session: seal(KEY, session), needsLogin: false };
      saveReg();
      home = rebuild(home.id, (s) => {
        if (!fresh && s.power !== null) return; // тот же дом, другой вход: история продолжается
        Object.assign(s, { power: null, since: null, pending: null, outage: null, bulbTrusted: false, bulbOfflineSince: null, sensors: null });
        s.trackingSince = new Date(now()).toISOString();
      });
    }
    return render(home, chatId, 'set', { force: true, flash: result.text });
  }

  async function startWizard(home, chatId, kind, intro = '') {
    try {
      const r = kind === 'address' ? await wizard.startAddress() : wizard.startSensor();
      if (intro) r.text = `${intro}\n\n${r.text}`;
      return wizardStep(home, chatId, r);
    } catch (e) {
      return render(home, chatId, 'set', { force: true, flash: `⚠️ ${esc(e.message)}` });
    }
  }

  // ---------------------------------------------------------------- люди и дома
  async function joinHome(home, user) {
    if (home.isMain) {
      mainState.users = mainState.users.filter((u) => u.id !== user.id);
      mainState.users.push(user);
    } else {
      addMember(registry, home.id, user);
      saveReg();
    }
    await newPanel(home, user.id);
  }

  async function removeHome(id, why) {
    const home = homes.get(id);
    for (const m of home.members()) {
      await dropPanel(home, m.id);
      await bot.api.sendMessage(m.id, why).catch(() => {});
    }
    homes.delete(id);
    deleteHome(registry, id);
    saveReg();
    for (const f of [`${id}.json`, `${id}.json.bak`]) rmSync(join(HOMES_DIR, f), { force: true });
  }

  async function requestAccess(ctx) {
    const id = String(ctx.chat.id);
    const name = nameOf(ctx.from);
    if (mainState.pendingNames[id]) return ctx.reply('⏳ Запрос уже отправлен, жди одобрения.');
    const nick = ctx.from?.username ? ` (@${esc(ctx.from.username)})` : '';
    await ctx.reply('👋 Запрос отправлен. Как только его одобрят, здесь появится панель со светом.\n\n' +
      'Можно получить свой дом (свой адрес, свой датчик, его видишь только ты) или присоединиться к дому того, кто тебя пригласил.');
    const kb = new InlineKeyboard().text('🏠 Свой дом', `own:${id}`).row();
    config.tzChoices.forEach((c) => kb.text(`➕ В мой дом (${c.label})`, `add:${id}:${c.tz}`).row());
    kb.text('❌ Отклонить', `deny:${id}`);
    await bot.api.sendMessage(ADMIN.id, `🙋 <b>${esc(name)}${nick}</b> хочет пользоваться ботом`, { parse_mode: 'HTML', reply_markup: kb });
    mainState.pendingNames[id] = name;
    main.save();
  }

  async function adminAction(ctx, action, targetId, tz) {
    const name = mainState.pendingNames[targetId] ?? mainState.users.find((u) => u.id === targetId)?.name ?? targetId;
    if (action !== 'del' && action !== 'hdel' && !mainState.pendingNames[targetId]) {
      return ctx.editMessageText(`Запрос от <b>${esc(name)}</b> уже обработан`, { parse_mode: 'HTML' });
    }
    if (action === 'add' || action === 'own') {
      if (homeOf(targetId)) return ctx.editMessageText(`<b>${esc(name)}</b> уже в доме`, { parse_mode: 'HTML' });
      delete mainState.pendingNames[targetId];
      if (action === 'add') {
        await joinHome(main, { id: targetId, tz: tz || config.homeTz, name });
        await ctx.editMessageText(`✅ <b>${esc(name)}</b> добавлен(а) в твой дом, ${esc(tzLabel(tz))}`, { parse_mode: 'HTML' });
      } else {
        let meta;
        try { meta = createHome(registry, { owner: targetId, name, tz: FRIEND_TZ, now: now() }); } catch (e) {
          return ctx.editMessageText(`⚠️ ${esc(e.message)}`);
        }
        saveReg();
        const home = friendHome(meta);
        homes.set(meta.id, home);
        await ctx.editMessageText(`🏠 <b>${esc(name)}</b> получил(а) свой дом. Его данные видит только он(а).`, { parse_mode: 'HTML' });
        await newPanel(home, targetId);
        await startWizard(home, targetId, 'address',
          '👋 <b>Это твой дом в боте.</b> Его видишь только ты и те, кого ты пригласишь.\nШаг 1 — адрес, чтобы брать график отключений. Датчик можно подключить потом в ⚙️ Настройках.');
      }
    } else if (action === 'deny') {
      delete mainState.pendingNames[targetId];
      await ctx.editMessageText(`❌ Запрос от <b>${esc(name)}</b> отклонён`, { parse_mode: 'HTML' });
      await bot.api.sendMessage(targetId, 'Запрос не одобрен.').catch(() => {});
    } else if (action === 'del') {
      mainState.users = mainState.users.filter((u) => u.id !== targetId);
      await dropPanel(main, targetId);
      await ctx.editMessageText(`🗑 <b>${esc(name)}</b> больше не получает уведомления`, { parse_mode: 'HTML' });
    } else if (action === 'hdel') {
      const meta = registry.homes[targetId];
      if (!meta) return ctx.editMessageText('Этого дома уже нет');
      await removeHome(targetId, '🗑 Твой дом в боте удалён администратором. /start — отправить запрос снова.');
      await ctx.editMessageText(`🗑 ${esc(meta.name)} удалён`, { parse_mode: 'HTML' });
    }
    main.save();
  }

  // ---------------------------------------------------------------- команды
  bot.command('start', async (ctx) => {
    const id = String(ctx.chat.id);
    await ctx.deleteMessage().catch(() => {});
    const home = homeOf(id);
    const payload = ctx.match?.trim() ?? '';
    if (payload.startsWith('j')) {
      if (home) return ctx.reply('Ты уже в доме. Чтобы перейти в другой, сначала выйди: ⚙️ Настройки → 🚪 Выйти.').then(() => newPanel(home, id));
      const target = useInvite(registry, payload.slice(1), now(), (hid) => hid === 'main' || Boolean(registry.homes[hid]));
      saveReg();
      if (!target) return ctx.reply('⚠️ Приглашение недействительно или уже использовано. Попроси новое.');
      const h = homes.get(target);
      const name = nameOf(ctx.from);
      await joinHome(h, { id, tz: h.config.defaultTz, name });
      delete mainState.pendingNames[id];
      await h.send(() => `👋 <b>${esc(name)}</b> присоединился(ась) к дому`, { only: ownerOf(h) });
      return;
    }
    if (!home) return requestAccess(ctx);
    await newPanel(home, id);
  });

  bot.command('users', async (ctx) => {
    await ctx.deleteMessage().catch(() => {});
    const home = homeOf(ctx.chat.id);
    if (!home || !isOwner(home, ctx.chat.id)) return;
    home.state.panels[String(ctx.chat.id)] ?? await newPanel(home, String(ctx.chat.id));
    await render(home, String(ctx.chat.id), 'members', { force: true });
  });

  bot.command('homes', async (ctx) => {
    await ctx.deleteMessage().catch(() => {});
    if (String(ctx.chat.id) !== ADMIN.id) return;
    const list = Object.values(registry.homes);
    if (!list.length) return main.send(() => '🏠 Других домов нет.', { adminOnly: true });
    const kb = new InlineKeyboard();
    list.forEach((h) => kb.text(`🗑 ${h.name}`, `hdel:${h.id}`).row());
    // Только имя и число людей: адрес, свет и история чужого дома админу не показываются.
    await bot.api.sendMessage(ADMIN.id, `🏠 <b>Другие дома</b>\n${list.map((h) => `• ${esc(h.name)} · участников ${h.members.length}`).join('\n')}\nНажми, чтобы удалить:`,
      { parse_mode: 'HTML', reply_markup: kb });
  });

  bot.on('callback_query:data', async (ctx) => {
    const chatId = String(ctx.chat?.id);
    const data = ctx.callbackQuery.data;
    const [action, targetId, ...rest] = data.split(':');
    if (['add', 'deny', 'del', 'own', 'hdel'].includes(action)) {
      if (chatId === ADMIN.id) await adminAction(ctx, action, targetId, rest.join(':'));
      return ctx.answerCallbackQuery().catch(() => {});
    }
    const home = homeOf(chatId);
    if (!home) return ctx.answerCallbackQuery({ text: 'Ты не подключён. Напиши /start' }).catch(() => {});
    const p = (home.state.panels[chatId] ??= {});
    p.id = ctx.callbackQuery.message?.message_id ?? p.id;
    const owner = isOwner(home, chatId);
    const friendOwner = owner && !home.isMain;
    let answer;

    if (data.startsWith('w:')) {
      const draft = drafts.get(chatId);
      if (!draft) await render(home, chatId, 'set', { force: true, flash: 'Мастер устарел, начни заново.' });
      else await wizardStep(home, chatId, await wizard.onButton(draft, data).catch((e) => ({ draft, text: `⚠️ ${esc(e.message)}`, buttons: [[['✖️ Отмена', 'w:x']]] })));
    } else if (VIEWS[data]) {
      drafts.delete(chatId);
      await render(home, chatId, data, { force: true });
    } else if (data === 'set') {
      drafts.delete(chatId);
      await render(home, chatId, 'set', { force: true });
    } else if (data === 'set:tz') {
      await render(home, chatId, 'tz', { force: true });
    } else if (action === 'tz') {
      const tz = [targetId, ...rest].join(':');
      if (tzChoices.some((c) => c.tz === tz)) {
        if (home.isMain) {
          const u = mainState.users.find((x) => x.id === chatId);
          if (u) u.tz = tz; else mainState.tzOverride[chatId] = tz;
        } else {
          const m = registry.homes[home.id].members.find((x) => x.id === chatId);
          m.tz = tz;
          saveReg();
        }
        await render(home, chatId, 'set', { force: true, flash: `✅ Время: ${esc(tzLabel(tz))}` });
      }
    } else if (data === 'set:members' && owner) {
      await render(home, chatId, 'members', { force: true });
    } else if (data === 'inv' && owner) {
      const token = createInvite(registry, home.id, now());
      saveReg();
      await render(home, chatId, 'members', { force: true, extra: token });
    } else if (action === 'rm' && owner) {
      const ok = home.isMain
        ? mainState.users.some((u) => u.id === targetId) && (mainState.users = mainState.users.filter((u) => u.id !== targetId))
        : removeMember(registry, home.id, targetId);
      if (ok) {
        if (!home.isMain) saveReg();
        await dropPanel(home, targetId);
        await bot.api.sendMessage(targetId, 'Тебя убрали из дома. /start — отправить запрос снова.').catch(() => {});
      }
      await render(home, chatId, 'members', { force: true });
    } else if (data === 'set:addr' && friendOwner) {
      await startWizard(home, chatId, 'address');
    } else if (data === 'set:sensor' && friendOwner) {
      await render(home, chatId, 'sensor', { force: true });
    } else if (data === 'set:sensor:new' && friendOwner) {
      await startWizard(home, chatId, 'sensor');
    } else if (data === 'set:sensor:off' && friendOwner) {
      registry.homes[home.id].sensor = null;
      saveReg();
      const h = rebuild(home.id, (s) => Object.assign(s, { power: null, since: null, pending: null, outage: null, sensors: null }));
      await render(h, chatId, 'set', { force: true, flash: '✅ Датчик отключён, дальше только график' });
    } else if (data === 'set:delete' && friendOwner) {
      await render(home, chatId, 'delete', { force: true });
    } else if (data === 'delete!' && friendOwner) {
      await removeHome(home.id, '🗑 Дом удалён. /start — начать заново.');
    } else if (data === 'set:leave' && !owner) {
      await render(home, chatId, 'leave', { force: true });
    } else if (data === 'leave!' && !owner) {
      await dropPanel(home, chatId);
      if (home.isMain) mainState.users = mainState.users.filter((u) => u.id !== chatId);
      else { removeMember(registry, home.id, chatId); saveReg(); }
      await bot.api.sendMessage(chatId, '🚪 Ты вышел(ла) из дома. /start — отправить запрос снова.').catch(() => {});
    } else {
      answer = 'Недоступно';
    }
    homes.get(home.id)?.save();
    await ctx.answerCallbackQuery(answer ? { text: answer } : undefined).catch(() => {});
  });

  // Набранный текст: в мастере — ответ ему, иначе просто удаляем, чтобы не засорять чат.
  bot.on('message', async (ctx) => {
    const chatId = String(ctx.chat.id);
    const home = homeOf(chatId);
    if (!home) return;
    await ctx.deleteMessage().catch(() => {});
    const draft = drafts.get(chatId);
    const text = ctx.message.text;
    if (draft && text) {
      const result = await wizard.onText(draft, text).catch((e) => ({ draft, text: `⚠️ ${esc(e.message)}`, buttons: [[['✖️ Отмена', 'w:x']]] }));
      await wizardStep(homes.get(home.id), chatId, result);
      homes.get(home.id)?.save();
      return;
    }
    if (!home.state.panels[chatId]?.id) await newPanel(home, chatId);
  });
  bot.catch((e) => log.error(e));

  // ---------------------------------------------------------------- цикл
  async function tick() {
    for (const home of [...homes.values()]) {
      try { await home.app.run(); } catch (e) { log.error(`дом ${home.id}:`, e.message); }
      if (homes.get(home.id) !== home) continue; // дом пересобрали или удалили, пока шла проверка
      for (const u of home.members()) {
        const p = home.state.panels[u.id];
        if (p?.id && VIEWS[p.view ?? 'status'] && (!p.editedAt || now() - Date.parse(p.editedAt) > 5 * MIN)) await render(home, u.id);
      }
      home.save();
    }
  }

  return { tick, homes, registry, main, problem, drafts, homeOf };
}
