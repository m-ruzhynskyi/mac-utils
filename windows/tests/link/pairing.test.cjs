"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { Pairing, LIFETIME_MS } = require("../../link/pairing");

test("попытка тратится до ответа Mac; после пятой неудачи код сгорает; новый код — сразу", () => {
  const p = new Pairing({ newCode: () => "123456" });
  p.open();
  const left = [];
  for (const a of ["a", "a", "b", "b", "c"]) {
    assert.equal(p.refusal(a), null);
    const t = p.begin(a);
    left.push(t.left);
    assert.equal(p.fail(t), t.left === 0);
  }
  assert.deepEqual(left, [4, 3, 2, 1, 0]);
  assert.equal(p.ended, "burned");
  assert.equal(p.refusal("d"), "code-burned");
  assert.deepEqual(p.failed, { address: "c", left: 0 });
  p.open();
  assert.equal(p.refusal("a"), null, "счётчики адресов — на код");
  assert.equal(p.failed, null);
});

test("F10: третья попытка с адреса — rate-limited, другой адрес не страдает; второе сопряжение сразу — busy", () => {
  const p = new Pairing({ newCode: () => "1" });
  p.open();
  const t = p.begin("a");
  assert.equal(p.refusal("b"), "busy");
  p.fail(t);
  p.fail(p.begin("a"));
  assert.equal(p.refusal("a"), "rate-limited");
  assert.equal(p.refusal("b"), null);
});

test("код живёт 2 минуты; начатое до срока сопряжение доводится", () => {
  let now = 0;
  const p = new Pairing({ now: () => now, newCode: () => "654321" });
  p.open();
  assert.equal(p.secondsLeft, 120);
  now = LIFETIME_MS - 1;
  const t = p.begin("a");
  now = LIFETIME_MS;
  assert.ok(p.complete(t));
  p.open();
  now += LIFETIME_MS;
  assert.ok(!p.isOpen);
  assert.equal(p.ended, "expired");
  assert.equal(p.refusal("a"), "pairing-closed");
});

test("после связывания код не действует; новый или закрытый код отменяет начатое сопряжение", () => {
  const p = new Pairing({ newCode: () => "111111" });
  p.open();
  assert.ok(p.complete(p.begin("a")));
  assert.equal(p.refusal("a"), "pairing-closed");
  p.open();
  const old = p.begin("a");
  p.open();
  assert.equal(p.complete(old), false);
  assert.equal(p.fail(old), false, "старый билет новому коду не вредит");
  const t = p.begin("a");
  p.close();
  assert.equal(p.complete(t), false);
});
