// Неофициальный доступ к облаку TP-Link (тот же, что использует приложение Tapo).
// Может перестать работать после обновлений со стороны TP-Link.
import { randomUUID } from 'node:crypto';

const BASE = process.env.TPLINK_CLOUD_URL || 'https://eu-wap.tplinkcloud.com';
const TERMINAL_UUID = process.env.TERMINAL_UUID || randomUUID();
let token = null;

async function call(body, withToken = true) {
  const url = withToken ? `${BASE}/?token=${token}` : BASE;
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  });
  const json = await res.json();
  if (json.error_code !== 0) {
    const err = new Error(`TP-Link cloud error ${json.error_code}: ${json.msg ?? ''}`);
    err.code = json.error_code;
    throw err;
  }
  return json.result;
}

export async function login() {
  const result = await call(
    {
      method: 'login',
      params: {
        appType: 'Tapo_Android',
        cloudUserName: process.env.TPLINK_EMAIL,
        cloudPassword: process.env.TPLINK_PASSWORD,
        terminalUUID: TERMINAL_UUID,
      },
    },
    false,
  );
  token = result.token;
}

// Имена устройств Tapo в облаке часто закодированы в base64.
function decodeAlias(alias = '') {
  try {
    const decoded = Buffer.from(alias, 'base64').toString('utf8');
    if (decoded && Buffer.from(decoded, 'utf8').toString('base64') === alias) return decoded;
  } catch {}
  return alias;
}

export async function listDevices() {
  if (!token) await login();
  let result;
  try {
    result = await call({ method: 'getDeviceList' });
  } catch {
    token = null;
    await login();
    result = await call({ method: 'getDeviceList' });
  }
  return (result.deviceList || []).map((d) => ({
    id: d.deviceId,
    name: decodeAlias(d.alias),
    model: d.deviceModel,
    online: d.status === 1,
    raw: d,
  }));
}
