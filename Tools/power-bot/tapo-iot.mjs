// Новое облако Tapo (IOT): статус устройств «в сети / не в сети».
// Протокол восстановлен проектом OnTapo (MIT) из приложения Tapo. Неофициально.
import https from 'node:https';
import tls from 'node:tls';
import { createHash, createHmac, randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync, chmodSync } from 'node:fs';

const DIR = new URL('./', import.meta.url);
const SESSION_FILE = new URL('tapo-session.json', DIR);
const APP_TYPE = 'TP-Link_Tapo_Android';
const APP_VERSION = '3.20.512';
// Ключи самого приложения Tapo (не пользователя) — из окружения: в репозитории их нет.
const ACCESS_KEY = process.env.TAPO_ACCESS_KEY;
const SECRET_KEY = process.env.TAPO_SECRET_KEY;
const APP_SERVER = process.env.TAPO_APP_SERVER || 'euw1-app-server.iot.i.tplinkcloud.com';

// Облако TP-Link использует собственный центр сертификации (файл из пакета ontapo).
let ca = [...tls.rootCertificates];
try { ca.push(readFileSync(new URL('tapo-ca.pem', DIR), 'utf8')); } catch {}

let session;
try { session = JSON.parse(readFileSync(SESSION_FILE, 'utf8')); } catch { session = {}; }
session.terminalUUID ||= randomUUID().replace(/-/g, '').toUpperCase();
session.accountBase ||= 'https://n-wap.i.tplinkcloud.com';
const saveSession = () => { writeFileSync(SESSION_FILE, JSON.stringify(session)); chmodSync(SESSION_FILE, 0o600); };

function request(method, url, { headers = {}, body } = {}) {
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

function signedHeaders(path, body) {
  if (!ACCESS_KEY || !SECRET_KEY) throw new Error('в .env нет TAPO_ACCESS_KEY / TAPO_SECRET_KEY');
  const md5 = createHash('md5').update(body).digest('base64');
  const nonce = randomUUID().replace(/-/g, '').toUpperCase();
  const sig = createHmac('sha1', SECRET_KEY).update(`${md5}\n9999999999\n${nonce}\n${path}`).digest('hex');
  return {
    'Content-Type': 'application/json; charset=UTF-8',
    'Content-MD5': md5,
    'X-Authorization': `Timestamp=9999999999, Nonce=${nonce}, AccessKey=${ACCESS_KEY}, Signature=${sig}`,
    'User-Agent': `TP-Link_Tapo_Android/${APP_VERSION}(power-bot;Android 15)`,
  };
}

async function login() {
  const path = '/api/v2/account/login';
  const body = JSON.stringify({
    appType: APP_TYPE, appVersion: APP_VERSION,
    cloudUserName: process.env.TPLINK_EMAIL, cloudPassword: process.env.TPLINK_PASSWORD,
    platform: 'Android 15', refreshTokenNeeded: true,
    terminalUUID: session.terminalUUID, terminalName: 'power-bot', terminalMeta: 'power-bot',
  });
  let r = await request('POST', session.accountBase + path, { headers: signedHeaders(path, body), body });
  let result = r.json?.result || {};
  if (!result.token && !result.MFAProcessId && result.appServerUrlV2) {
    session.accountBase = result.appServerUrlV2.replace(/\/$/, '');
    r = await request('POST', session.accountBase + path, { headers: signedHeaders(path, body), body });
    result = r.json?.result || {};
  }
  if (result.MFAProcessId) throw new Error('облако Tapo просит код из письма: запусти tapo-iot-probe.py');
  if (!result.token) throw new Error(`вход в облако Tapo не удался (${r.text.slice(0, 120)})`);
  session.token = result.token;
  session.refreshToken = result.refreshToken || session.refreshToken;
  saveSession();
}

async function refresh() {
  if (!session.refreshToken) return login();
  const body = JSON.stringify({ method: 'refreshToken', params: { appType: APP_TYPE, refreshToken: session.refreshToken, terminalUUID: session.terminalUUID } });
  const r = await request('POST', session.accountBase + '/', { headers: { 'Content-Type': 'application/json; charset=UTF-8' }, body });
  const result = r.json?.result || {};
  if (!result.token) return login();
  session.token = result.token;
  if (result.refreshToken) session.refreshToken = result.refreshToken;
  saveSession();
}

const cloudHeaders = () => ({
  Authorization: 'ut|' + session.token,
  'app-cid': `app:${APP_TYPE}:${session.terminalUUID}`,
  'x-app-name': APP_TYPE, 'x-app-version': APP_VERSION, 'x-term-id': session.terminalUUID,
  'x-ospf': 'Android 15', 'x-net-type': 'wifi', 'x-strict': '0', 'x-locale': 'en_US',
  'Content-Type': 'application/json; charset=UTF-8',
  'User-Agent': `TP-Link_Tapo_Android/${APP_VERSION}(power-bot;Android 15)`,
});

// [{ id, name, online }]
export async function listThings(retried = false) {
  if (!session.token) await login();
  const r = await request('GET', `https://${APP_SERVER}/v2/things`, { headers: cloudHeaders() });
  if ((r.status === 401 || r.json?.code === 401) && !retried) { await refresh(); return listThings(true); }
  if (r.status !== 200) throw new Error(`облако Tapo ответило ${r.status}`);
  return (r.json?.data || []).map((d) => ({
    id: d.thingName,
    name: Buffer.from(d.nickname || '', 'base64').toString('utf8') || d.deviceName,
    online: d.status === 1,
  }));
}
