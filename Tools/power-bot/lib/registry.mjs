// Дома друзей: кто в каком доме, адрес, датчик, приглашения. Файл homes.json (600).
// Дом из .env («main») здесь не хранится — его люди в state.json, как раньше.
// Каждый дом видит только себя: состояние дома — в homes/<id>.json, сюда попадает лишь настройка.
import { randomBytes } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { saveState } from './state.mjs';

export const INVITE_TTL = 24 * 3600 * 1000;
export const MAX_HOMES = 20;

export const emptyRegistry = () => ({ v: 1, homes: {}, invites: {} });

export function loadRegistry(file) {
  if (!existsSync(file)) return emptyRegistry();
  const raw = JSON.parse(readFileSync(file, 'utf8'));
  return { ...emptyRegistry(), ...raw };
}
export const saveRegistry = (file, reg) => saveState(file, reg);

/** Дом, в котором состоит чат, или null. */
export const homeOfChat = (reg, chatId) =>
  Object.values(reg.homes).find((h) => h.members.some((m) => m.id === String(chatId))) ?? null;

export function createHome(reg, { owner, name, tz, now }) {
  const id = String(owner);
  if (reg.homes[id]) throw new Error('дом уже есть');
  if (Object.keys(reg.homes).length >= MAX_HOMES) throw new Error('домов уже слишком много');
  reg.homes[id] = {
    id, owner: id, name: `Дом ${name}`, createdAt: new Date(now).toISOString(),
    members: [{ id, tz, name }],
    address: null,   // { regionId, dsoId, cityId, street, house, group }
    sensor: null,    // { deviceId, name, session (зашифрована), needsLogin }
  };
  return reg.homes[id];
}

export function deleteHome(reg, id) {
  const home = reg.homes[id];
  delete reg.homes[id];
  for (const [t, inv] of Object.entries(reg.invites)) if (inv.home === id) delete reg.invites[t];
  return home;
}

export function addMember(reg, homeId, user) {
  const home = reg.homes[homeId];
  home.members = home.members.filter((m) => m.id !== user.id);
  home.members.push(user);
}

export function removeMember(reg, homeId, chatId) {
  const home = reg.homes[homeId];
  if (!home || home.owner === String(chatId)) return false;
  const before = home.members.length;
  home.members = home.members.filter((m) => m.id !== String(chatId));
  return home.members.length < before;
}

/** Одноразовая ссылка на сутки. */
export function createInvite(reg, homeId, now, token = randomBytes(9).toString('base64url')) {
  for (const [t, inv] of Object.entries(reg.invites)) if (now > inv.exp) delete reg.invites[t];
  reg.invites[token] = { home: homeId, exp: now + INVITE_TTL };
  return token;
}

/** → id дома или null; приглашение тратится. */
export function useInvite(reg, token, now, exists = (id) => Boolean(reg.homes[id])) {
  const inv = reg.invites[token];
  if (!inv) return null;
  delete reg.invites[token];
  if (now > inv.exp || !exists(inv.home)) return null;
  return inv.home;
}
