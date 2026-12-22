"use strict";
// Криптография v2 внутри самого Electron: его node:crypto собран на BoringSSL и отличается от Node (нет chacha20-poly1305,
// другие ошибки X25519). Electron запускается как Node (ELECTRON_RUN_AS_NODE) — без окон и без профиля пользователя.
const test = require("node:test");
const assert = require("node:assert/strict");
const { spawnSync } = require("child_process");
const path = require("path");

test("crypto-v2.test.cjs проходит в Electron", (t) => {
  let exe;
  try { exe = require("electron"); } catch (e) {
    // В CI Electron обязан стоять: пропуск скрыл бы именно то, что тест ловит.
    if (process.env.CI) throw e;
    return t.skip("Electron не скачан (npm ci без скриптов)");
  }
  const env = { ...process.env, ELECTRON_RUN_AS_NODE: "1", MU_EXPECT_ELECTRON: "1" };
  delete env.NODE_TEST_CONTEXT; delete env.NODE_OPTIONS;
  const r = spawnSync(exe, [path.join(__dirname, "crypto-v2.test.cjs")], { env, encoding: "utf8", timeout: 60000 });
  assert.equal(r.status, 0, `${r.error || ""}\n${r.stdout}\n${r.stderr}`);
  assert.match(r.stdout, /(#|ℹ) pass [1-9]/);
});
