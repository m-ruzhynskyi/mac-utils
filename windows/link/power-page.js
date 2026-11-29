"use strict";
// Окно «ПК выключится через 0:47»: отсчёт приходит из main, «Отменить» и «Выключить сейчас» — туда же.
const $ = (id) => document.getElementById(id);
const clock = (s) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
function render(s) {
  if (!s) return;
  $("title").textContent = `ПК выключится через ${clock(s.left)}`;
  $("why").textContent = s.why;
  $("bar").style.width = `${Math.round((s.left / s.total) * 100)}%`;
}
$("cancel").addEventListener("click", () => window.power.cancel());
$("now").addEventListener("click", () => window.power.now());
window.power.onState(render);
window.power.state().then(render);
