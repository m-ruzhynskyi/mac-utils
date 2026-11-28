"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const http = require("http");
const ws = require("../../link/ws");
const { until } = require("./helpers.cjs");

function echoServer(t) {
  const conns = [];
  const srv = http.createServer((req, res) => { res.writeHead(426); res.end(); });
  srv.on("upgrade", (req, socket, head) => {
    const c = ws.acceptUpgrade(req, socket, head, { path: "/mu-link", maxMessage: 1024 });
    if (!c) return;
    conns.push(c);
    c.on("text", (s) => c.send("эхо:" + s));
  });
  return new Promise((resolve) => srv.listen(0, "127.0.0.1", () => {
    t.after(() => { for (const c of conns) c.destroy(); srv.close(); });
    resolve({ port: srv.address().port, conns });
  }));
}

test("рукопожатие и текст в обе стороны, включая длинный кадр", async (t) => {
  const { port } = await echoServer(t);
  const c = await ws.connect({ host: "127.0.0.1", port, path: "/mu-link" });
  const got = [];
  c.on("text", (s) => got.push(s));
  c.send("привет");
  c.send("x".repeat(600));
  await until(() => got.length === 2);
  assert.equal(got[0], "эхо:привет");
  assert.equal(got[1].length, 4 + 600);
  c.close(1000);
});

test("неверный путь — отказ рукопожатия", async (t) => {
  const { port } = await echoServer(t);
  await assert.rejects(ws.connect({ host: "127.0.0.1", port, path: "/other" }));
});

test("закрытие с кодом доходит до другой стороны; слишком большой кадр — 1009", async (t) => {
  const { port, conns } = await echoServer(t);
  const c = await ws.connect({ host: "127.0.0.1", port, path: "/mu-link" });
  let code = null;
  c.on("close", (k) => { code = k; });
  await until(() => conns.length === 1);
  conns[0].close(4403);
  await until(() => code !== null);
  assert.equal(code, 4403);

  const big = await ws.connect({ host: "127.0.0.1", port, path: "/mu-link" });
  let bigCode = null;
  big.on("close", (k) => { bigCode = k; });
  big.send("y".repeat(2000));
  await until(() => bigCode !== null);
  assert.equal(bigCode, 1009);
});

test("нет порта — отказ соединения", async () => {
  await assert.rejects(ws.connect({ host: "127.0.0.1", port: 1, path: "/mu-link", timeoutMs: 1000 }));
});
