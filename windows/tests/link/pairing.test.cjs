"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const P = require("../../link/protocol");
const { Pairing, LIFETIME_MS } = require("../../link/pairing");

const msg = "mu-link/1\npair-mac\nx";
const proofFor = (code) => P.proof(code, msg);

test("5 неверных попыток — код сгорает, блокировки по времени нет, новый код — сразу", () => {
  let now = 1000;
  const p = new Pairing({ now: () => now, newCode: () => "123456" });
  p.open();
  assert.deepEqual([1, 2, 3, 4].map(() => p.check(proofFor("000000"), msg)), [4, 3, 2, 1].map((n) => ({ badCode: n })));
  assert.equal(p.check(proofFor("000000"), msg), "burned");
  assert.equal(p.ended, "burned");
  assert.equal(p.check(proofFor("123456"), msg), "closed", "верный код после сгорания не действует");
  p.open();
  assert.equal(p.check(proofFor("123456"), msg), "ok");
});

test("код живёт 2 минуты", () => {
  let now = 0;
  const p = new Pairing({ now: () => now, newCode: () => "654321" });
  p.open();
  assert.equal(p.secondsLeft, 120);
  now = LIFETIME_MS - 1;
  assert.ok(p.isOpen);
  now = LIFETIME_MS;
  assert.ok(!p.isOpen);
  assert.equal(p.ended, "expired");
  assert.equal(p.check(proofFor("654321"), msg), "closed");
});

test("после связывания код больше не действует", () => {
  const p = new Pairing({ newCode: () => "111111" });
  p.open();
  assert.equal(p.check(proofFor("111111"), msg), "ok");
  assert.equal(p.complete(), "111111");
  assert.equal(p.check(proofFor("111111"), msg), "closed");
});
