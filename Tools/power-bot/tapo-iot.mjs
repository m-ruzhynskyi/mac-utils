// Новое облако Tapo (IOT): статус устройств «в сети / не в сети».
// Протокол восстановлен проектом OnTapo (MIT) из приложения Tapo. Неофициально.
import https from 'node:https';
import tls from 'node:tls';
import { createHash, createHmac, randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync, chmodSync } from 'node:fs';

const DIR = new URL('./', import.meta.url);
const APP_TYPE = 'TP-Link_Tapo_Android';
const APP_VERSION = '3.20.512';
const MFA_EMAIL = 2;

// Облако TP-Link использует собственный центр сертификации (файл из пакета ontapo).
let ca = [...tls.rootCertificates];
try { ca.push(readFileSync(new URL('tapo-ca.pem', DIR), 'utf8')); } catch {}

function httpsRequest(method, url, { headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = https.request(url, { method, headers, ca, timeout: 20000 }, (res) => {
      let data = '';
      res.on('data', (c) => (data += c));
      res.on('end', () => {
        let json = null;
        try { json = JSON.parse(data); } catch {}
        resolve({ status: res.statusCode, json, text: data });
      });
    });
    req.on('timeout', () => req.destroy(new Error('таймаут облака Tapo')));
    req.on('error', reject);
    if (body) req.write(body);
    req.end();
  });
}

export class NeedsLogin extends Error {}
export class MfaRequired extends Error {}

/**
 * Клиент одного аккаунта Tapo.
 * session — { terminalUUID, accountBase, token, refreshToken }; onSession(session) сохраняет её.
 * Без пароля (дома друзей) вход только кодом из письма; кончилась сессия — NeedsLogin.
 */
export function createTapoIot({
  email = null, password = null, session = {}, onSession = () => {},
  accessKey = process.env.TAPO_ACCESS_KEY, secretKey = process.env.TAPO_SECRET_KEY,
  appServer = process.env.TAPO_APP_SERVER || 'euw1-app-server.iot.i.tplinkcloud.com',
  request = httpsRequest,
}) {
  session = { ...session };
  session.terminalUUID ||= randomUUID().replace(/-/g, '').toUpperCase();
  session.accountBase ||= 'https://n-wap.i.tplinkcloud.com';
  let mfaProcessId = null;
  const save = () => onSession({ ...session });

  function signedHeaders(path, body) {
    if (!accessKey || !secretKey) throw new Error('в .env нет TAPO_ACCESS_KEY / TAPO_SECRET_KEY');
    const md5 = createHash('md5').update(body).digest('base64');
    const nonce = randomUUID().replace(/-/g, '').toUpperCase();
    const sig = createHmac('sha1', secretKey).update(`${md5}\n9999999999\n${nonce}\n${path}`).digest('hex');
    return {
      'Content-Type': 'application/json; charset=UTF-8',
      'Content-MD5': md5,
      'X-Authorization': `Timestamp=9999999999, Nonce=${nonce}, AccessKey=${accessKey}, Signature=${sig}`,
      'User-Agent': `TP-Link_Tapo_Android/${APP_VERSION}(power-bot;Android 15)`,
    };
  }
  const post = (path, obj) => {
    const body = JSON.stringify(obj);
    return request('POST', session.accountBase + path, { headers: signedHeaders(path, body), body });
  };

  /** Вход по паролю. Пароль берётся из аргументов (мастер в боте) или из настроек (дом из .env). */
  async function login(user = email, pass = password) {
    if (!user || !pass) throw new NeedsLogin('нужно войти в Tapo заново');
    const path = '/api/v2/account/login';
    const obj = {
      appType: APP_TYPE, appVersion: APP_VERSION, cloudUserName: user, cloudPassword: pass,
      platform: 'Android 15', refreshTokenNeeded: true,
      terminalUUID: session.terminalUUID, terminalName: 'power-bot', terminalMeta: 'power-bot',
    };
    let r = await post(path, obj);
    let result = r.json?.result || {};
    if (!result.token && !result.MFAProcessId && result.appServerUrlV2) {
      session.accountBase = result.appServerUrlV2.replace(/\/$/, '');
      r = await post(path, obj);
      result = r.json?.result || {};
    }
    if (result.MFAProcessId) {
      mfaProcessId = result.MFAProcessId;
      const sent = await post('/api/v2/account/getPushVC4TerminalMFA', {
        appType: APP_TYPE, cloudUserName: user, MFAProcessId: mfaProcessId, MFAType: MFA_EMAIL, terminalUUID: session.terminalUUID,
      });
      if (sent.status !== 200) throw new Error('облако Tapo не отправило код');
      throw new MfaRequired('облако Tapo прислало код на почту');
    }
    if (!result.token) {
      const code = r.json?.error_code;
      throw new Error(`вход не удался — проверь почту и пароль (код ${code ?? r.status})`);
    }
    session.token = result.token;
    session.refreshToken = result.refreshToken || session.refreshToken;
    save();
  }

  /** Код из письма после MfaRequired. */
  async function submitCode(user, code) {
    if (!mfaProcessId) throw new Error('код не запрашивали');
    const r = await post('/api/v2/account/checkMFACodeAndLogin', {
      appType: APP_TYPE, cloudUserName: user, code: String(code).trim(), MFAProcessId: mfaProcessId, MFAType: MFA_EMAIL,
      terminalUUID: session.terminalUUID, terminalName: 'power-bot', refreshTokenNeeded: true,
    });
    const result = r.json?.result || {};
    if (!result.token) throw new Error('код не подошёл');
    mfaProcessId = null;
    session.token = result.token;
    session.refreshToken = result.refreshToken || session.refreshToken;
    save();
  }

  async function refresh() {
    if (!session.refreshToken) return login();
    const body = JSON.stringify({ method: 'refreshToken', params: { appType: APP_TYPE, refreshToken: session.refreshToken, terminalUUID: session.terminalUUID } });
    const r = await request('POST', session.accountBase + '/', { headers: { 'Content-Type': 'application/json; charset=UTF-8' }, body });
    const result = r.json?.result || {};
    if (!result.token) return login();
    session.token = result.token;
    if (result.refreshToken) session.refreshToken = result.refreshToken;
    save();
  }

  const cloudHeaders = () => ({
    Authorization: 'ut|' + session.token,
    'app-cid': `app:${APP_TYPE}:${session.terminalUUID}`,
    'x-app-name': APP_TYPE, 'x-app-version': APP_VERSION, 'x-term-id': session.terminalUUID,
    'x-ospf': 'Android 15', 'x-net-type': 'wifi', 'x-strict': '0', 'x-locale': 'en_US',
    'Content-Type': 'application/json; charset=UTF-8',
    'User-Agent': `TP-Link_Tapo_Android/${APP_VERSION}(power-bot;Android 15)`,
  });

  // [{ id, name, model, online }]
  async function listThings(retried = false) {
    if (!session.token) await login();
    const r = await request('GET', `https://${appServer}/v2/things`, { headers: cloudHeaders() });
    if ((r.status === 401 || r.json?.code === 401) && !retried) { await refresh(); return listThings(true); }
    if (r.status !== 200) throw new Error(`облако Tapo ответило ${r.status}`);
    return (r.json?.data || []).map((d) => ({
      id: d.thingName,
      name: Buffer.from(d.nickname || '', 'base64').toString('utf8') || d.deviceName,
      model: d.model || d.deviceModel || '',
      online: d.status === 1,
    }));
  }

  return { login, submitCode, listThings, session: () => ({ ...session }) };
}

// --- дом из .env: пароль из окружения, сессия в tapo-session.json --------------
const SESSION_FILE = new URL('tapo-session.json', DIR);
let main = null;
function mainClient() {
  if (main) return main;
  let session = {};
  try { session = JSON.parse(readFileSync(SESSION_FILE, 'utf8')); } catch {}
  main = createTapoIot({
    email: process.env.TPLINK_EMAIL, password: process.env.TPLINK_PASSWORD, session,
    onSession: (s) => { writeFileSync(SESSION_FILE, JSON.stringify(s)); chmodSync(SESSION_FILE, 0o600); },
  });
  return main;
}
export const listThings = () => mainClient().listThings();
