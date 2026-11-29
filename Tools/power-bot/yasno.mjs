// Графики отключений из публичного API YASNO (тот же, что у сайта yasno.ua).
// Неофициально: формат может измениться.
const ADDR = 'https://app.yasno.ua/api/blackout-service/public/shutdowns/addresses/v2/';
// Регион и оператор сети — из окружения (номера из адресов yasno.ua).
const REGION = process.env.YASNO_REGION;
const DSO = process.env.YASNO_DSO;
const planned = () => {
  if (!REGION || !DSO) throw new Error('в .env нет YASNO_REGION / YASNO_DSO');
  return `https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/${REGION}/dsos/${DSO}/planned-outages`;
};

async function getJSON(url, params) {
  const u = new URL(url);
  if (params) for (const [k, v] of Object.entries(params)) u.searchParams.set(k, String(v));
  const res = await fetch(u, { signal: AbortSignal.timeout(15000) });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`YASNO ответил ${res.status}`);
  return res.json();
}

// --- адрес → группа ---------------------------------------------------------
const LOOK_ALIKES = { a: 'а', c: 'с', e: 'е', i: 'і', o: 'о', p: 'р', x: 'х', y: 'у', k: 'к', m: 'м', h: 'н', b: 'в', t: 'т' };
const KINDS = /^(вул|вулиця|просп|проспект|пров|провулок|бульв|бульвар|пл|площа|наб|набережна|шосе|узвіз|туп|тупик|проїзд|пр-т|ул|улица)\.?\s+/;
const norm = (s) => s.toLowerCase().replace(/[aceiopxykmhbt]/g, (c) => LOOK_ALIKES[c])
  .replace(/[.,]/g, ' ').replace(/\s+/g, ' ').trim();
const bare = (s) => norm(s).replace(KINDS, '').trim();

function pick(items, query, keyFn) {
  if (!items?.length) return { error: 'не найдено' };
  const exact = items.filter((i) => keyFn(i.value) === keyFn(query));
  if (exact.length === 1) return { item: exact[0] };
  if (items.length === 1) return { item: items[0] };
  return { error: 'несколько вариантов', options: items.map((i) => i.value) };
}

export async function resolveGroup(street, house) {
  const base = { regionId: REGION, dsoId: DSO };
  const streets = await getJSON(ADDR + 'streets', { ...base, query: street.trim() });
  const s = pick(streets, street, bare);
  if (!s.item) return { error: `улица: ${s.error}`, options: s.options };

  const houses = await getJSON(ADDR + 'houses', { ...base, streetId: s.item.id, query: house.trim() });
  const h = pick(houses, house, norm);
  if (!h.item) return { error: `дом: ${h.error}`, options: h.options };

  const g = await getJSON(ADDR + 'group', { ...base, streetId: s.item.id, houseId: h.item.id });
  if (!g || !Number.isInteger(g.group)) return { error: 'группа не найдена' };
  return { group: `${g.group}.${g.subgroup}`, street: s.item.value, house: h.item.value };
}

// --- график -------------------------------------------------------------------
// Возвращает { updatedOn, days: { 'YYYY-MM-DD': { status, outages: [[startISO, endISO], ...] } } }
export async function fetchSchedule(group) {
  const data = await getJSON(planned());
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
