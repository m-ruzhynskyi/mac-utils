import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { additions } from '../tools/migrate-env.mjs';

const old = {
  bot: "const DEFAULT_TZ = env.DISPLAY_TZ || 'Etc/B';\nconst KYIV = 'Etc/A';\n" +
    ".text('✅ Добавить (время дома)', `add:${id}:Etc/A`).row()\n.text('✅ Добавить (другое)', `add:${id}:Etc/B`)",
  yasno: "const REGION = process.env.YASNO_REGION || '1';\nconst DSO = process.env.YASNO_DSO || '2';",
  iot: "const ACCESS_KEY = 'aa';\nconst SECRET_KEY = 'bb';",
};

test('дописывается только недостающее', () => {
  const out = Object.fromEntries(additions(old, 'BOT_TOKEN=x\nYASNO_REGION=9\nHOME_TZ=\n', () => 'T'));
  assert.equal(out.YASNO_REGION, undefined);
  assert.equal(out.HOME_TZ, 'Etc/A');
  assert.equal(out.DISPLAY_TZ, 'Etc/B');
  assert.equal(out.TZ_CHOICES, 'Etc/A=время дома,Etc/B=другое');
  assert.equal(out.TAPO_SECRET_KEY, 'bb');
  assert.equal(out.API_TOKEN, 'T');
});

test('node --env-file читает дописанное: пробелы, кириллица, пустой ключ выше', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'power-bot-env-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, '.env');
  const start = 'BOT_TOKEN=x\nHOME_TZ=\n';
  writeFileSync(file, start + additions(old, start, () => 'T').map(([k, v]) => `${k}=${v}`).join('\n') + '\n');
  const out = execFileSync(process.execPath, [`--env-file=${file}`, '-p', 'JSON.stringify([process.env.HOME_TZ, process.env.TZ_CHOICES])'], { env: {} });
  assert.deepEqual(JSON.parse(out), ['Etc/A', 'Etc/A=время дома,Etc/B=другое']);
});
