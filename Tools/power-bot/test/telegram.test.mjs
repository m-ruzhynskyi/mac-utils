// Весь бот через поддельный Telegram: свой дом друга, мастер, датчик, приглашение, изоляция.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Bot } from 'grammy';
import { readConfig } from '../lib/config.mjs';
import { createPowerBot } from '../lib/telegram.mjs';
import { MfaRequired, NeedsLogin } from '../tapo-iot.mjs';
import { MIN } from './helpers.mjs';

const PASSWORD = 'p@ss-very-secret';

function harness(t, extraDeps = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'power-bot-tg-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const clock = { t: Date.parse('2026-12-02T10:00:00Z') };
  const calls = [];
  let nextId = 100;
  const bot = new Bot('1:x', { botInfo: { id: 9, is_bot: true, first_name: 'Свет', username: 'svet_bot', can_join_groups: false, can_read_all_group_messages: false, supports_inline_queries: false } });
  bot.api.config.use(async (_prev, method, payload) => {
    calls.push({ method, ...payload });
    if (method === 'sendMessage') return { ok: true, result: { message_id: nextId++, date: 0, chat: { id: payload.chat_id, type: 'private' }, text: payload.text } };
    return { ok: true, result: true };
  });
  const lamp = { online: true, friendOnline: true };
  const tapoCalls = [];
  const deps = {
    now: () => clock.t,
    readMainSensors: async () => ({ bulbOnline: lamp.online, routerOnline: true }),
    mainYasno: { resolveGroup: async () => ({ error: 'нет' }), fetchSchedule: async () => ({ updatedOn: null, days: {} }) },
    NeedsLogin,
    tapo: ({ session, onSession }) => {
      let s = { ...session };
      return {
        async login(email, pass) { tapoCalls.push(['login', email, pass]); throw new MfaRequired('code'); },
        async submitCode(_email, code) {
          if (code !== '123456') throw new Error('код не подошёл');
          s = { token: 'tok', refreshToken: 'ref' };
          onSession(s);
        },
        async listThings() {
          if (!s.token) throw new NeedsLogin('нет входа');
          return [{ id: 'dev-friend', name: 'Лампа у Оли', online: lamp.friendOnline }];
        },
        session: () => ({ ...s }),
      };
    },
    listRegions: async () => [{ id: 25, name: 'Київ', hasCities: false, dsos: [{ id: 902, name: 'ДТЕК' }] }],
    searchCities: async () => [],
    yasno: () => ({
      searchStreets: async (q) => (/хрещ/i.test(q) ? [{ id: 1, value: 'вул. Хрещатик' }] : []),
      searchHouses: async () => [{ id: 7, value: '5' }, { id: 8, value: '5А' }],
      groupOf: async () => '3.2',
      resolveGroup: async () => ({ group: '3.2', street: 'вул. Хрещатик', house: '5' }),
      fetchSchedule: async () => ({ updatedOn: null, days: {} }),
    }),
    publish: () => {},
    ...extraDeps,
  };
  const config = readConfig({ HOME_TZ: 'Europe/Kyiv', CHAT_IDS: '1', DEVICE_ID: 'lamp', TZ_CHOICES: 'Europe/Kyiv=Украина,Europe/Berlin=Германия' });
  const app = createPowerBot({ bot, config, env: {}, dir, deps, log: { error() {}, log() {} } });

  let upd = 1;
  const user = (id, name) => ({ id: Number(id), is_bot: false, first_name: name });
  const chat = (id) => ({ id: Number(id), type: 'private' });
  const say = (id, text, name = 'U') => bot.handleUpdate({
    update_id: upd++,
    message: {
      message_id: nextId++, date: 0, chat: chat(id), from: user(id, name), text,
      ...(text.startsWith('/') ? { entities: [{ type: 'bot_command', offset: 0, length: text.split(' ')[0].length }] } : {}),
    },
  });
  const press = (id, data, name = 'U') => bot.handleUpdate({
    update_id: upd++,
    callback_query: { id: String(upd), from: user(id, name), chat_instance: 'c', data, message: { message_id: 1, date: 0, chat: chat(id) } },
  });
  const to = (id) => calls.filter((c) => String(c.chat_id) === String(id) && (c.method === 'sendMessage' || c.method === 'editMessageText'));
  const last = (id) => to(id).at(-1)?.text ?? '';
  return { app, calls, clock, lamp, say, press, to, last, dir, tapoCalls };
}

test('друг получает свой дом: адрес, датчик, уведомления — только ему', async (t) => {
  const h = harness(t);
  await h.say(1, '/start');
  await h.app.tick();

  // Незнакомец просит доступ, админ даёт свой дом.
  await h.say(500, '/start', 'Оля');
  assert.match(h.last(1), /Оля.*хочет пользоваться ботом/);
  await h.press(1, 'own:500');
  assert.match(h.last(1), /получил\(а\) свой дом/);
  assert.match(h.last(500), /Это твой дом в боте[\s\S]*Напиши улицу/);

  // Мастер адреса: улица → два дома → кнопка.
  await h.say(500, 'хрещатик');
  assert.match(h.last(500), /Напиши номер дома/);
  await h.say(500, '5');
  assert.match(h.last(500), /Адрес сохранён[\s\S]*Хрещатик, 5 · группа 3\.2/);

  // Датчик: почта → пароль → код из письма → устройство.
  await h.press(500, 'set:sensor:new');
  await h.say(500, 'olya@example.com');
  await h.say(500, PASSWORD);
  assert.match(h.last(500), /код на почту/);
  await h.say(500, '000000');
  assert.match(h.last(500), /код не подошёл/);
  await h.say(500, '123456');
  assert.match(h.last(500), /Выбери устройство/);
  await h.press(500, 'w:o:0');
  assert.match(h.last(500), /Датчик подключён[\s\S]*Лампа у Оли/);

  // Пароль не остался ни в одном файле; сессия зашифрована; файлы закрыты.
  const files = readdirSync(h.dir, { recursive: true }).map((f) => join(h.dir, f)).filter((f) => statSync(f).isFile());
  for (const f of files) {
    const text = readFileSync(f, 'utf8');
    assert.ok(!text.includes(PASSWORD), `пароль в ${f}`);
    assert.ok(!text.includes('"tok"'), `открытая сессия в ${f}`);
  }
  assert.equal(statSync(join(h.dir, 'homes.json')).mode & 0o777, 0o600);
  assert.equal(statSync(join(h.dir, 'secret.key')).mode & 0o777, 0o600);
  // Все сообщения в чате друга, включая пароль, удалены.
  assert.ok(h.calls.filter((c) => c.method === 'deleteMessage' && String(c.chat_id) === '500').length >= 5);

  // Свет у друга пропал: знает только друг. У админа свет есть — ему ничего.
  for (let i = 0; i < 3; i++) { h.clock.t += MIN; await h.app.tick(); }
  h.lamp.friendOnline = false;
  const before1 = h.to(1).length;
  for (let i = 0; i < 3; i++) { h.clock.t += MIN; await h.app.tick(); }
  assert.ok(h.to(500).some((c) => /Свет пропал/.test(c.text)));
  assert.ok(!h.to(1).slice(before1).some((c) => /Свет пропал/.test(c.text)));

  // Статистика друга видна в его панели.
  await h.press(500, 'stats');
  assert.match(h.last(500), /Статистика[\s\S]*⚡ \d\d:\d\d–сейчас/);
  // Админ в своей панели не видит ни адреса, ни датчика друга.
  await h.press(1, 'set');
  assert.doesNotMatch(h.last(1), /Хрещатик|Лампа у Оли|3\.2/);
  await h.say(1, '/homes');
  assert.match(h.last(1), /Дом Оля · участников 1/);
  assert.doesNotMatch(h.last(1), /Хрещатик|Лампа/);
});

test('приглашение: человек сразу в доме друга, видит его свет; может выйти', async (t) => {
  const h = harness(t);
  await h.say(1, '/start');
  await h.say(500, '/start', 'Оля');
  await h.press(1, 'own:500');
  await h.press(500, 'w:x');
  await h.press(500, 'set:members');
  await h.press(500, 'inv');
  const link = /start=(j[\w-]+)/.exec(h.last(500))[1];
  await h.say(600, `/start ${link}`, 'Мама Оли');
  assert.match(h.last(500), /Мама Оли.*присоединился/);
  assert.match(h.to(600).at(-1).text, /Адрес ещё не задан/);
  // Второй раз ссылка не работает.
  await h.say(700, `/start ${link}`, 'Кто-то');
  assert.match(h.last(700), /недействительно/);
  // Админ про это ничего не получил.
  assert.ok(!h.to(1).some((c) => /Мама Оли/.test(c.text)));
  // Участник не может менять адрес.
  await h.press(600, 'set:addr');
  assert.ok(!h.app.drafts.has('600'));
  await h.press(600, 'leave!');
  assert.equal(h.app.homeOf('600'), null);
});

test('владелец удаляет дом — файлы и панели исчезают', async (t) => {
  const h = harness(t);
  await h.say(1, '/start');
  await h.say(500, '/start', 'Оля');
  await h.press(1, 'own:500');
  await h.app.tick();
  assert.ok(readdirSync(join(h.dir, 'homes')).includes('500.json'));
  await h.press(500, 'delete!');
  assert.equal(h.app.homeOf('500'), null);
  assert.ok(!readdirSync(join(h.dir, 'homes')).includes('500.json'));
  assert.deepEqual(h.app.registry.homes, {});
});

test('прежний путь: админ добавляет человека в свой дом', async (t) => {
  const h = harness(t);
  await h.say(1, '/start');
  await h.say(300, '/start', 'Ірина');
  await h.press(1, 'add:300:Europe/Kyiv');
  assert.equal(h.app.homeOf('300'), h.app.main);
  h.lamp.online = false;
  for (let i = 0; i < 4; i++) { h.clock.t += MIN; await h.app.tick(); }
  h.lamp.online = true;
  h.lamp.online = false;
  assert.equal(h.app.main.members().length, 2);
});

test('ДБЖ ПК — только у основного дома: две «Battery mode» подряд → «Свет пропал» с 🔋, у друзей датчика ДБЖ нет', async (t) => {
  const ups = { mode: 'ac' };
  const h = harness(t, { readMainUps: async () => ({ mode: ups.mode, percent: 80, minutesLeft: 25, low: false, reason: null }) });
  await h.say(1, '/start');
  await h.app.tick();
  h.clock.t += 60000;
  await h.app.tick();
  assert.equal(h.app.main.state.power, true);
  await h.app.main.app.checkUps();
  h.clock.t += 10000;
  await h.app.main.app.checkUps();
  ups.mode = 'battery';
  h.clock.t += 10000;
  await h.app.main.app.checkUps();
  h.clock.t += 10000;
  await h.app.main.app.checkUps();
  assert.equal(h.app.main.state.power, false);
  assert.ok(h.to(1).some((m) => /Свет пропал[\s\S]*🔋 по ДБЖ ПК · заряд 80 %/.test(m.text)), 'админу — пропажа по ДБЖ');
  // Дом друга: свой app без ДБЖ — опрос ничего не меняет.
  await h.say(500, '/start', 'Оля');
  await h.press(1, 'own:500');
  const friend = [...h.app.homes.values()].find((x) => !x.isMain);
  await friend.app.checkUps();
  assert.equal(friend.state.ups ?? null, null);
});
