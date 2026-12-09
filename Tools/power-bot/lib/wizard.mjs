// Мастер настройки дома: адрес (YASNO → группа) и датчик (аккаунт Tapo → устройство).
// Без Telegram: на входе текст или кнопка, на выходе { text, buttons, done? }.
// Пароль Tapo живёт только внутри одного вызова: в черновик и на диск он не попадает.
import { MfaRequired } from '../tapo-iot.mjs';
import { bare, norm } from '../yasno.mjs';

const MAX = 8;
const esc = (s) => String(s).replace(/[<>&]/g, (c) => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;' }[c]));
const cancel = [['✖️ Отмена', 'w:x']];
const reply = (text, buttons = []) => ({ text, buttons: [...buttons, cancel] });
const choices = (items, prefix, label = (i) => i.value) =>
  items.slice(0, MAX).map((item, i) => [[label(item), `w:${prefix}:${i}`]]);

/**
 * deps: { listRegions, searchCities(region, dso, q), yasno({ region, dso, cityId }), tapo() → клиент }
 * Черновик (draft) хранится в памяти бота по чату; после перезапуска мастер начинают заново.
 */
export function createWizard(deps) {
  // ---------------------------------------------------------------- адрес
  async function startAddress() {
    const regions = (await deps.listRegions()).flatMap((r) => r.dsos.map((d) => ({
      region: r.id, dso: d.id, hasCities: r.hasCities,
      value: r.dsos.length > 1 ? `${r.name} · ${d.name}` : r.name,
    })));
    if (!regions.length) throw new Error('YASNO не отдал список регионов');
    const draft = { kind: 'address', step: 'region', options: regions, data: {} };
    if (regions.length === 1) return chooseRegion(draft, regions[0]);
    return { draft, ...reply('📍 <b>Адрес дома</b>\nГрафики берутся с yasno.ua. Выбери регион:', choices(regions, 'o')) };
  }

  function chooseRegion(draft, r) {
    Object.assign(draft.data, { regionId: r.region, dsoId: r.dso, regionName: r.value });
    draft.options = null;
    if (r.hasCities) {
      draft.step = 'city';
      return { draft, ...reply(`📍 ${esc(r.value)}\nНапиши город или село:`) };
    }
    draft.step = 'street';
    return { draft, ...reply(`📍 ${esc(r.value)}\nНапиши улицу, например <i>Хрещатик</i>:`) };
  }

  const client = (d) => deps.yasno({ region: d.regionId, dso: d.dsoId, cityId: d.cityId ?? null });

  async function addressText(draft, input) {
    const d = draft.data;
    if (draft.step === 'city') {
      const found = await deps.searchCities(d.regionId, d.dsoId, input);
      if (!found.length) return { draft, ...reply('Не нашёл такой город. Попробуй написать иначе:') };
      draft.options = found;
      if (found.length === 1) return chooseCity(draft, found[0]);
      return { draft, ...reply('Какой из них?', choices(found, 'o')) };
    }
    if (draft.step === 'street') {
      const found = await client(d).searchStreets(input);
      if (!found.length) return { draft, ...reply('Не нашёл такую улицу. Напиши без «вул.», можно часть названия:') };
      draft.options = found;
      const exact = found.filter((s) => bare(s.value) === bare(input));
      if (exact.length === 1 || found.length === 1) return chooseStreet(draft, exact[0] ?? found[0]);
      return { draft, ...reply(found.length > MAX ? 'Нашлось много, вот первые. Если нужной нет, напиши точнее:' : 'Какая из них?', choices(found, 'o')) };
    }
    if (draft.step === 'house') {
      const found = await client(d).searchHouses(d.streetId, input);
      if (!found.length) return { draft, ...reply('Не нашёл такой дом на этой улице. Напиши номер ещё раз:') };
      draft.options = found;
      const exact = found.filter((h) => norm(h.value) === norm(input));
      if (exact.length === 1 || found.length === 1) return chooseHouse(draft, exact[0] ?? found[0]);
      return { draft, ...reply('Какой из них?', choices(found, 'o')) };
    }
    return { draft, ...reply('Выбери вариант кнопкой.') };
  }

  function chooseCity(draft, c) {
    Object.assign(draft.data, { cityId: c.id, city: c.value });
    draft.step = 'street';
    draft.options = null;
    return { draft, ...reply(`📍 ${esc(c.value)}\nНапиши улицу:`) };
  }
  function chooseStreet(draft, s) {
    Object.assign(draft.data, { streetId: s.id, street: s.value });
    draft.step = 'house';
    draft.options = null;
    return { draft, ...reply(`📍 ${esc(s.value)}\nНапиши номер дома:`) };
  }
  async function chooseHouse(draft, h) {
    const d = draft.data;
    const group = await client(d).groupOf(d.streetId, h.id);
    if (!group) return { draft, ...reply('YASNO не знает группу этого дома. Попробуй другой номер или корпус:') };
    const address = {
      regionId: d.regionId, dsoId: d.dsoId, cityId: d.cityId ?? null,
      city: d.city ?? null, street: d.street, house: h.value, group,
    };
    return { draft: null, done: { address }, text: `✅ <b>Адрес сохранён</b>\n${esc(addressLabel(address))} · группа ${group}`, buttons: [] };
  }

  // ---------------------------------------------------------------- датчик
  function startSensor() {
    const draft = { kind: 'sensor', step: 'email', data: {} };
    return {
      draft, ...reply('🔌 <b>Датчик света</b>\n' +
        'Подойдёт лампочка или розетка <b>Tapo</b>, включённая в сеть напрямую (не через ИБП). ' +
        'Когда свет пропадает, она уходит из сети — так бот и узнаёт.\n\n' +
        'Напиши почту от приложения Tapo.\n' +
        '<i>Пароль нужен один раз для входа: бот его не сохраняет, а сообщение сразу удаляет. ' +
        'Хранится только ключ входа, зашифрованно; отозвать его можно сменой пароля Tapo.</i>'),
    };
  }

  async function devices(draft) {
    const list = await draft.client.listThings();
    if (!list.length) return { draft: null, text: '⚠️ В этом аккаунте Tapo нет устройств.', buttons: [] };
    draft.step = 'device';
    draft.options = list;
    return { draft, ...reply('Выбери устройство, которое включено в сеть напрямую:', choices(list, 'o', (t) => `${t.online ? '🟢' : '⚪️'} ${t.name}`)) };
  }

  async function sensorText(draft, input) {
    if (draft.step === 'email') {
      if (!/^\S+@\S+\.\S+$/.test(input.trim())) return { draft, ...reply('Это не похоже на почту. Напиши ещё раз:') };
      draft.data.email = input.trim();
      draft.step = 'password';
      return { draft, ...reply(`Почта: ${esc(draft.data.email)}\nТеперь пароль от Tapo (сообщение я сразу удалю):`) };
    }
    if (draft.step === 'password') {
      draft.client = deps.tapo();
      try {
        await draft.client.login(draft.data.email, input);
      } catch (e) {
        if (e instanceof MfaRequired) {
          draft.step = 'code';
          return { draft, ...reply('📧 Tapo прислал код на почту. Напиши его сюда:') };
        }
        draft.step = 'email';
        draft.client = null;
        return { draft, ...reply(`⚠️ ${esc(e.message)}\nНапиши почту ещё раз:`) };
      }
      return devices(draft);
    }
    if (draft.step === 'code') {
      try {
        await draft.client.submitCode(draft.data.email, input);
      } catch (e) {
        return { draft, ...reply(`⚠️ ${esc(e.message)}. Напиши код ещё раз:`) };
      }
      return devices(draft);
    }
    return { draft, ...reply('Выбери устройство кнопкой.') };
  }

  // ---------------------------------------------------------------- общее
  async function onText(draft, input) {
    return draft.kind === 'address' ? addressText(draft, input) : sensorText(draft, input);
  }

  async function onButton(draft, data) {
    if (data === 'w:x') return { draft: null, cancelled: true };
    const [, , index] = data.split(':');
    const item = draft.options?.[Number(index)];
    if (!item) return { draft, ...reply('Эта кнопка устарела, выбери ещё раз.') };
    if (draft.kind === 'address') {
      if (draft.step === 'region') return chooseRegion(draft, item);
      if (draft.step === 'city') return chooseCity(draft, item);
      if (draft.step === 'street') return chooseStreet(draft, item);
      if (draft.step === 'house') return chooseHouse(draft, item);
    }
    if (draft.kind === 'sensor' && draft.step === 'device') {
      const sensor = { deviceId: item.id, name: item.name, session: draft.client.session() };
      return { draft: null, done: { sensor }, text: `✅ <b>Датчик подключён</b>\n${esc(item.name)}`, buttons: [] };
    }
    return { draft, ...reply('Эта кнопка устарела.') };
  }

  /** Шаг, где пользователь пишет пароль или код: такое сообщение удаляется сразу. */
  const secretStep = (draft) => draft?.kind === 'sensor' && (draft.step === 'password' || draft.step === 'code');

  return { startAddress, startSensor, onText, onButton, secretStep };
}

export const addressLabel = (a) => [a.city, a.street, a.house].filter(Boolean).join(', ');
