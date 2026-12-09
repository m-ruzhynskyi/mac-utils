// Графики отключений из публичного API YASNO (тот же, что у сайта yasno.ua).
// Неофициально: формат может измениться.
const BASE = 'https://app.yasno.ua/api/blackout-service/public/shutdowns/';
const ADDR = BASE + 'addresses/v2/';
const plannedUrl = (region, dso) => `${BASE}regions/${region}/dsos/${dso}/planned-outages`;

async function getJSON(url, params, fetchImpl = fetch) {
  const u = new URL(url);
  if (params) for (const [k, v] of Object.entries(params)) if (v !== undefined && v !== null) u.searchParams.set(k, String(v));
  const res = await fetchImpl(u, { signal: AbortSignal.timeout(15000) });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`YASNO ответил ${res.status}`);
  return res.json();
}

// --- адрес → группа ---------------------------------------------------------
const LOOK_ALIKES = { a: 'а', c: 'с', e: 'е', i: 'і', o: 'о', p: 'р', x: 'х', y: 'у', k: 'к', m: 'м', h: 'н', b: 'в', t: 'т' };
const KINDS = /^(вул|вулиця|просп|проспект|пров|провулок|бульв|бульвар|пл|площа|наб|набережна|шосе|узвіз|туп|тупик|проїзд|пр-т|ул|улица)\.?\s+/;
export const norm = (s) => s.toLowerCase().replace(/[aceiopxykmhbt]/g, (c) => LOOK_ALIKES[c])
  .replace(/[.,]/g, ' ').replace(/\s+/g, ' ').trim();
export const bare = (s) => norm(s).replace(KINDS, '').trim();

function pick(items, query, keyFn) {
  if (!items?.length) return { error: 'не найдено' };
  const exact = items.filter((i) => keyFn(i.value) === keyFn(query));
  if (exact.length === 1) return { item: exact[0] };
  if (items.length === 1) return { item: items[0] };
  return { error: 'несколько вариантов', options: items.map((i) => i.value) };
}

// Один запрос графика на регион за минуту: у всех домов региона он общий.
const scheduleCache = new Map();

/** Клиент одного региона и оператора сети. cityId — для регионов с городами (Днепр). */
export function createYasno({ region, dso, cityId = null, fetchImpl = fetch, now = Date.now }) {
  const base = () => ({ regionId: region, dsoId: dso, cityId });
  const get = (path, params) => getJSON(ADDR + path, { ...base(), ...params }, fetchImpl);

  const items = (list) => (Array.isArray(list) ? list.filter((i) => i && i.id !== undefined && i.value) : []);
  const searchStreets = async (query) => items(await get('streets', { query: query.trim() }));
  const searchHouses = async (streetId, query) => items(await get('houses', { streetId, query: query.trim() }));
  async function groupOf(streetId, houseId) {
    const g = await get('group', { streetId, houseId });
    return g && Number.isInteger(g.group) ? `${g.group}.${g.subgroup}` : null;
  }

  async function resolveGroup(street, house) {
    const s = pick(await searchStreets(street), street, bare);
    if (!s.item) return { error: `улица: ${s.error}`, options: s.options };
    const h = pick(await searchHouses(s.item.id, house), house, norm);
    if (!h.item) return { error: `дом: ${h.error}`, options: h.options };
    const group = await groupOf(s.item.id, h.item.id);
    if (!group) return { error: 'группа не найдена' };
    return { group, street: s.item.value, house: h.item.value };
  }

  // Возвращает { updatedOn, days: { 'YYYY-MM-DD': { status, outages: [[startISO, endISO], ...] } } }
  async function fetchSchedule(group) {
    const key = `${region}/${dso}`;
    let hit = scheduleCache.get(key);
    if (!hit || now() - hit.at > 60000) {
      hit = { at: now(), data: await getJSON(plannedUrl(region, dso), null, fetchImpl) };
      scheduleCache.set(key, hit);
    }
    return parseGroup(hit.data, group);
  }

  return { resolveGroup, fetchSchedule, searchStreets, searchHouses, groupOf };
}

/** Регионы YASNO: [{ id, name, hasCities, dsos: [{ id, name }] }]. */
export async function listRegions(fetchImpl = fetch) {
  const list = await getJSON(ADDR + 'regions', null, fetchImpl);
  return (Array.isArray(list) ? list : []).map((r) => ({
    id: r.id, name: r.value, hasCities: r.hasCities === true,
    dsos: (r.dsos || []).map((d) => ({ id: d.id, name: d.name })),
  }));
}

export async function searchCities(region, dso, query, fetchImpl = fetch) {
  const list = await getJSON(ADDR + 'cities', { regionId: region, dsoId: dso, query: query.trim() }, fetchImpl);
  return Array.isArray(list) ? list.filter((i) => i && i.id !== undefined && i.value) : [];
}

export function parseGroup(data, group) {
  const g = data?.[group];
  if (!g) throw new Error(`в графике нет группы ${group}`);
  const days = {};
  for (const [key, day] of Object.entries(g)) {
    if (key === 'updatedOn' || !day?.date || !Array.isArray(day.slots)) continue;
    const dayStart = new Date(day.date).getTime();
    const outages = [];
    for (const slot of [...day.slots].sort((a, b) => a.start - b.start)) {
      if (slot.type !== 'Definite' || slot.start === slot.end) continue;
      const start = dayStart + slot.start * 60000;
      const end = dayStart + slot.end * 60000;
      const prev = outages.at(-1);
      if (prev && prev[1] === start) prev[1] = end; // склеиваем соседние слоты
      else outages.push([start, end]);
    }
    days[day.date.slice(0, 10)] = {
      status: day.status, // ScheduleApplies | WaitingForSchedule | EmergencyShutdowns
      outages: outages.map(([a, b]) => [new Date(a).toISOString(), new Date(b).toISOString()]),
    };
  }
  return { updatedOn: g.updatedOn ?? null, days };
}

// --- прежний интерфейс: дом из .env ------------------------------------------
const fromEnv = () => {
  if (!process.env.YASNO_REGION || !process.env.YASNO_DSO) throw new Error('в .env нет YASNO_REGION / YASNO_DSO');
  return createYasno({ region: process.env.YASNO_REGION, dso: process.env.YASNO_DSO });
};
export const resolveGroup = (street, house) => fromEnv().resolveGroup(street, house);
export const fetchSchedule = (group) => fromEnv().fetchSchedule(group);
