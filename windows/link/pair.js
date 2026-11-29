"use strict";
// Окно «Связать с Mac»: код с отсчётом, адрес для Mac, причина «порт закрыт» / «жду Tailscale», имя ПК, связанные Mac.
const $ = (id) => document.getElementById(id);
let last = null;

function fmtCode(c) { return c ? `${c.slice(0, 3)} ${c.slice(3)}` : "— — —"; }
function fmtLeft(s) { return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; }

function render(s) {
  if (!s) return;
  last = s;
  const p = s.pairing;
  $("code").textContent = fmtCode(p.open ? p.code : null);
  $("codeNote").textContent = p.open ? `Действует ещё ${fmtLeft(p.secondsLeft)} · 5 неверных попыток — код сгорает`
    : p.ended === "burned" ? "Код сгорел после 5 неверных попыток — нажмите «Новый код»"
    : p.ended === "done" ? "Связано ✓" : "Код истёк — нажмите «Новый код»";
  $("address").textContent = s.listening.length ? `Mac подключается к: ${s.listening.join(", ")} (порт ${s.port})` : "";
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
    text.textContent = `${m.name} · ${m.online ? `на связи${m.rtt != null ? ` · ${m.rtt} мс` : ""}` : "нет связи"}`;
    if (m.online) text.className = "ok";
    const btn = document.createElement("button");
    btn.className = "btn c"; btn.type = "button"; btn.textContent = "Отвязать";
    btn.addEventListener("click", () => window.link.unpair(m.pub).then(render));
    li.append(text, btn);
    list.append(li);
  }
  $("noMacs").hidden = s.macs.length > 0;
}

$("newCode").addEventListener("click", () => window.link.newCode().then(render));
$("saveName").addEventListener("click", () => window.link.rename($("name").value).then(render));
window.link.onState(render);
window.link.state().then(render);
// Отсчёт кода — локально, раз в секунду; состояние с сервера приходит событиями.
setInterval(() => {
  if (last && last.pairing.open && last.pairing.secondsLeft > 0) { last.pairing.secondsLeft -= 1; render(last); }
  else if (last && last.pairing.open) window.link.state().then(render);
}, 1000);
