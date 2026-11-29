// Один раз при переходе на эту версию: дописывает в .env то, что раньше было зашито в коде.
// Значения берутся из старой копии бота и на экран не выводятся — только имена добавленных ключей.
//   node tools/migrate-env.mjs <папка старой копии> <.env>
import { randomBytes } from 'node:crypto';
import { appendFileSync, chmodSync, readFileSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

export function additions(old, env, token = () => randomBytes(32).toString('base64url')) {
  const pick = (source, re, what) => {
    const m = re.exec(source);
    if (!m) throw new Error(`в старом коде не найдено: ${what}`);
    return m;
  };
  const has = (key) => new RegExp(`^${key}=.+`, 'm').test(env);
  const out = [];
  const add = (key, value) => { if (!has(key)) out.push([key, value()]); };
  add('HOME_TZ', () => pick(old.bot, /const KYIV = '([^']+)'/, 'пояс дома')[1]);
  add('DISPLAY_TZ', () => pick(old.bot, /const DEFAULT_TZ = env\.DISPLAY_TZ \|\| '([^']+)'/, 'пояс получателя')[1]);
  add('TZ_CHOICES', () => {
    const buttons = [...old.bot.matchAll(/Добавить \(([^)]+)\)', `add:\$\{id\}:([^`]+)`/g)];
    if (!buttons.length) throw new Error('в старом коде не найдены кнопки поясов');
    return buttons.map((m) => `${m[2]}=${m[1]}`).join(',');
  });
  add('YASNO_REGION', () => pick(old.yasno, /YASNO_REGION \|\| '(\d+)'/, 'регион')[1]);
  add('YASNO_DSO', () => pick(old.yasno, /YASNO_DSO \|\| '(\d+)'/, 'оператор сети')[1]);
  add('TAPO_ACCESS_KEY', () => pick(old.iot, /const ACCESS_KEY = '([0-9a-f]+)'/, 'ключ Tapo')[1]);
  add('TAPO_SECRET_KEY', () => pick(old.iot, /const SECRET_KEY = '([0-9a-f]+)'/, 'секрет Tapo')[1]);
  add('API_HOST', () => 'tailscale');
  add('API_PORT', () => '8787');
  add('API_TOKEN', token);
  return out;
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  const [dir, envFile] = process.argv.slice(2);
  if (!dir || !envFile) { console.error('Использование: node tools/migrate-env.mjs <старая копия> <.env>'); process.exit(2); }
  const read = (f) => readFileSync(join(dir, f), 'utf8');
  const env = readFileSync(envFile, 'utf8');
  const out = additions({ bot: read('bot.mjs'), yasno: read('yasno.mjs'), iot: read('tapo-iot.mjs') }, env);
  if (out.length) {
    appendFileSync(envFile, `${env.endsWith('\n') ? '' : '\n'}${out.map(([k, v]) => `${k}=${v}`).join('\n')}\n`);
  }
  chmodSync(envFile, 0o600);
  console.log(out.length ? `Добавлено: ${out.map(([k]) => k).join(', ')}` : 'Всё уже есть');
}
