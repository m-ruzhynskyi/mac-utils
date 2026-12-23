"use strict";
// Окно «Связать с Mac»: код с отсчётом, адрес для Mac, причина «порт закрыт» / «жду Tailscale», имя ПК, связанные Mac.
const $ = (id) => document.getElementById(id);
let last = null;
// Перевод (pair-preload.js → window.i18n). Нет моста — русский текст разметки и русские строки ниже.
const RU = {
  "link.pair.codeLeft": "Действует ещё {left} · 5 неверных попыток — код сгорает",
  "link.pair.codeBurned": "Код сгорел после 5 неверных попыток — нажмите «Новый код»",
  "link.pair.codeDone": "Связано ✓",
  "link.pair.codeExpired": "Код истёк — нажмите «Новый код»",
  "link.pair.address": "Mac подключается к: {addrs} (порт {port})",
  "link.pair.online": "на связи",
  "link.pair.onlineRtt": "на связи · {rtt} мс",
  "link.pair.offline": "нет связи",
  "link.pair.unpair": "Отвязать",
  "link.pair.secure": "связь защищена",
  "link.pair.wrongCode": "Неверный код с {address}, осталось попыток: {left}",
};
function t(key, p = {}) {
  const v = window.i18n && typeof window.i18n.t === "function" ? window.i18n.t(key, p) : key;
  if (v !== key) return v;
  return String(RU[key] ?? key).replace(/\{(\w+)\}/g, (m, k) => (p[k] != null ? String(p[k]) : m));
}
function applyI18n() {
  if (!window.i18n) return;
  if (window.i18n.lang) document.documentElement.lang = window.i18n.lang;
  for (const el of document.querySelectorAll("[data-i18n]")) {
    const v = window.i18n.t(el.dataset.i18n);
    if (v !== el.dataset.i18n) el.textContent = v;
  }
  for (const el of document.querySelectorAll("[data-i18n-attr]")) {
    for (const pair of el.dataset.i18nAttr.split(";")) {
      const [attr, key] = pair.split(":").map((x) => x && x.trim());
      if (!attr || !key) continue;
      const v = window.i18n.t(key);
      if (v !== key) el.setAttribute(attr, v);
    }
  }
}
applyI18n();

function fmtCode(c) { return c ? `${c.slice(0, 3)} ${c.slice(3)}` : "— — —"; }
function fmtLeft(s) { return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; }

function render(s) {
  if (!s) return;
  last = s;
  const p = s.pairing;
  $("code").textContent = fmtCode(p.open ? p.code : null);
  $("codeNote").textContent = p.open ? t("link.pair.codeLeft", { left: fmtLeft(p.secondsLeft) })
    : p.ended === "burned" ? t("link.pair.codeBurned")
    : p.ended === "done" ? t("link.pair.codeDone") : t("link.pair.codeExpired");
  const failed = $("codeFailed");
  failed.hidden = !p.failed;
  failed.textContent = p.failed ? t("link.pair.wrongCode", p.failed) : "";
  $("allowOld").checked = s.allowOld !== false;
  $("address").textContent = s.listening.length ? t("link.pair.address", { addrs: s.listening.join(", "), port: s.port }) : "";
  const problem = $("problem");
  problem.hidden = !s.problem;
  problem.textContent = s.problem || "";
  const name = $("name");
  if (document.activeElement !== name) name.value = s.name;
  const list = $("macs");
  list.replaceChildren();
  for (const m of s.macs) {
    const li = document.createElement("li");
    const text = document.createElement("span");
    text.textContent = `${m.name} · ${!m.online ? t("link.pair.offline") : m.rtt != null ? t("link.pair.onlineRtt", { rtt: m.rtt }) : t("link.pair.online")}${m.secure ? ` · ${t("link.pair.secure")}` : ""}`;
    if (m.online) text.className = "ok";
    const btn = document.createElement("button");
    btn.className = "btn c"; btn.type = "button"; btn.textContent = t("link.pair.unpair");
    btn.addEventListener("click", () => window.link.unpair(m.pub).then(render));
    li.append(text, btn);
    list.append(li);
  }
  $("noMacs").hidden = s.macs.length > 0;
}

$("newCode").addEventListener("click", () => window.link.newCode().then(render));
$("saveName").addEventListener("click", () => window.link.rename($("name").value).then(render));
$("allowOld").addEventListener("change", () => window.link.allowOld($("allowOld").checked).then(render));
window.link.onState(render);
window.link.state().then(render);
// Отсчёт кода — локально, раз в секунду; состояние с сервера приходит событиями.
setInterval(() => {
  if (last && last.pairing.open && last.pairing.secondsLeft > 0) { last.pairing.secondsLeft -= 1; render(last); }
  else if (last && last.pairing.open) window.link.state().then(render);
}, 1000);
