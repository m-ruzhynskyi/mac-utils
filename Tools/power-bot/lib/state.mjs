// state.json: атомарная запись (временный файл → rename), копия прошлой версии, порченый файл не затирается.
import { closeSync, copyFileSync, existsSync, fsyncSync, openSync, readFileSync, renameSync, writeFileSync } from 'node:fs';

export const emptyState = () => ({
  power: null, since: null,
  bulbTrusted: false, bulbOfflineSince: null,
  pending: null,                   // кандидат на подтверждение { value, count, firstAt } — переживает перезапуск
  lastCheckAt: null,               // пульс: последняя удавшаяся проверка
  sensors: null,                   // { lamp: bool, router: bool|null }
  ups: null,                       // ДБЖ ПК: { mode, count, trusted, firstAt, lastAt, percent, minutesLeft, low, …расхождение/нет данных }
  offByUps: false,                 // «света нет» решил ДБЖ: «есть» — только по лампе или ДБЖ, не по одному роутеру
  routerOnlySince: null, routerOnlyNoted: false, // при offByUps роутер в сети, лампы нет: когда началось, сказано ли админу
  outage: null,                    // { start, plannedEnd, scheduled }
  history: [],                     // [{ start, end, scheduled }]
  gaps: [],                        // [{ start, end }] — «нет данных»
  sched: null,                     // { group, updatedOn, days, fetchedAt }
  groupResolvedAt: null,
  notified: {},                    // ключ → время, чтобы не повторять предупреждения
  morning: {},                     // chatId → дата последней утренней сводки
  emergencyNotified: null,
  trackingSince: null,
  panels: {},                      // chatId → { id, view, text, editedAt }
  users: [],                       // [{ id, tz, name }] добавленные через запрос
  tzOverride: {},                  // chatId → пояс, выбранный в ⚙️ (для людей из CHAT_IDS)
  pendingNames: {},
  sent: [],                        // [{ chat, id, at }]
  events: [], eventSeq: 0,         // для /v1/events
  tapoDownSince: null, tapoAlerted: false,
  schedDownSince: null, schedAlerted: false,
});

// Прежний формат (одна лампа и роутер): поля переносятся, лишние отбрасываются.
export function migrate(raw, { adminId, now }) {
  const state = emptyState();
  for (const key of Object.keys(state)) if (raw[key] !== undefined) state[key] = raw[key];
  state.trackingSince ??= new Date(now).toISOString();
  if (raw.panelId) state.panels[adminId] = { id: raw.panelId, view: 'status' };
  state.sent = state.sent.map((m) => ({ chat: adminId, ...m }));
  // Была общая дата утренней сводки: чтобы не прислать сегодняшнюю повторно.
  if (raw.morningSent && !raw.morning) state.morning = { '*': raw.morningSent };
  return state;
}

const parse = (file) => {
  const value = JSON.parse(readFileSync(file, 'utf8'));
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('не объект');
  return value;
};

/** → { state, problem }: problem — текст для админа, если пришлось брать копию или начинать заново. */
export function loadState(file, { adminId, now = Date.now(), staleMs = Infinity }) {
  const loaded = read(file, { adminId, now });
  const { state } = loaded;
  // После долгого простоя прежний кандидат на подтверждение не годится.
  if (state.pending && !(now - Date.parse(state.lastCheckAt) <= staleMs)) state.pending = null;
  return loaded;
}

function read(file, { adminId, now }) {
  const bak = `${file}.bak`;
  let problem = null;
  if (existsSync(file)) {
    try {
      return { state: migrate(parse(file), { adminId, now }), problem };
    } catch (e) {
      const kept = `${file}.corrupt-${now}`;
      renameSync(file, kept);
      problem = `state.json не читается (${e.message}); сохранён как ${kept.split('/').pop()}`;
    }
  }
  if (existsSync(bak)) {
    try {
      const state = migrate(parse(bak), { adminId, now });
      return { state, problem: problem ? `${problem}. Взята прошлая копия.` : 'state.json пропал, взята прошлая копия.' };
    } catch (e) {
      renameSync(bak, `${bak}.corrupt-${now}`);
      problem = `${problem ?? 'state.json пропал'}; копия тоже не читается`;
    }
  }
  if (problem) problem += '. Начинаю с пустого состояния.';
  return { state: migrate({}, { adminId, now }), problem };
}

export function saveState(file, state) {
  const tmp = `${file}.tmp`;
  const fd = openSync(tmp, 'w', 0o600);
  try {
    writeFileSync(fd, JSON.stringify(state, null, 2));
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
  if (existsSync(file)) copyFileSync(file, `${file}.bak`);
  renameSync(tmp, file);
}
