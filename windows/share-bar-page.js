"use strict";
// Рисует плашку или панель инструментов по готовому виду от main (share-bar.js). Имена зрителей и программ — только textContent.
const ICONS = {
  mouse: "M5 3l14 8-6 2-3 6z", pen: "M4 20l4-1 11-11-3-3L5 16z", marker: "M9 15l-3 5h5l1-2M9 15l8-11 4 3-8 11z", arrow: "M5 19L19 5M10 5h9v9", rect: "M4 6h16v12H4z",
  fade: "M12 21a8 8 0 1 0 0-16 8 8 0 0 0 0 16zM12 9v4l3 2M9 2h6", undo: "M9 7L4 12l5 5M4 12h10a6 6 0 0 1 6 6", clear: "M5 7h14M9 7V4h6v3M7 7l1 13h8l1-13", done: "M5 12l5 5 9-10",
};
const box = document.getElementById("box");
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const button = (b) => { const e = el("button", b.kind, b.label); e.type = "button"; e.onclick = () => window.bar.act(b.act, b.arg); return e; };
let shown = "";

function render(view, build) {
  const next = JSON.stringify(view);
  if (next === shown) return;
  shown = next;
  if (view.theme === "light" || view.theme === "dark") document.documentElement.dataset.theme = view.theme; else delete document.documentElement.dataset.theme;
  box.replaceChildren(...build());
  report();
}
// Размер — по содержимому; его ждёт main, чтобы показать окно.
function report() { const r = box.getBoundingClientRect(); window.bar.size(r.width, r.height); }

// Плашку тянут за любое место, кроме кнопок и списков. Захват указателя: быстрое движение не теряет окно.
box.addEventListener("pointerdown", (e) => {
  if (e.button !== 0 || e.target.closest("button, label, .list")) return;
  box.setPointerCapture(e.pointerId);
  box.classList.add("dragging");
  window.bar.drag("start");
});
box.addEventListener("pointermove", () => { if (box.classList.contains("dragging")) window.bar.drag("move"); });
box.addEventListener("lostpointercapture", () => { if (box.classList.contains("dragging")) { box.classList.remove("dragging"); window.bar.drag("end"); } });

window.bar.onSafe((on) => document.body.classList.toggle("safe", on));

window.bar.onView((v) => render(v, () => {
  const row = el("div", "row"), title = el("b", "", v.title);
  title.setAttribute("role", "status");
  row.append(el("span", v.warn ? "dot warn" : "dot"), title, ...v.buttons.map(button));
  if (!v.details) return [row];
  const d = el("div", "details");
  if (v.details.title) d.append(el("h2", "", v.details.title));
  if (v.details.text) d.append(el("p", "", v.details.text));
  if (v.details.top?.length) { const b = el("div", "row wrap top"); b.append(...v.details.top.map(button)); d.append(b); }
  if (v.details.rows?.length) {
    const list = el("div", "list");
    for (const r of v.details.rows) {
      if (r.pick) {
        const b = button({ act: r.act, arg: r.arg, label: r.label, kind: r.on ? "pick on" : "pick" });
        b.setAttribute("aria-pressed", String(!!r.on)); list.append(b); continue;
      }
      if (!r.act) { list.append(el("div", "", r.text)); continue; }
      const label = el("label"), input = el("input");
      input.type = "checkbox"; input.checked = r.checked; input.onchange = () => window.bar.act(r.act, r.arg);
      label.append(input, ` ${r.label}`); list.append(label);
    }
    d.append(list);
  }
  if (v.details.buttons?.length) { const b = el("div", "row wrap"); b.append(...v.details.buttons.map(button)); d.append(b); }
  return [row, d];
}));

window.bar.onTools((v) => render(v, () => {
  const tool = (t) => {
    const e = el("button", t.on ? "tool on" : "tool"), svg = document.createElementNS("http://www.w3.org/2000/svg", "svg"), path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    svg.setAttribute("viewBox", "0 0 24 24"); svg.setAttribute("aria-hidden", "true"); path.setAttribute("d", ICONS[t.icon]); svg.append(path);
    e.type = "button"; if (t.on != null) e.setAttribute("aria-pressed", String(!!t.on));
    e.append(svg, el("span", "", t.label)); e.onclick = () => window.bar.act(t.act, t.arg); return e;
  };
  const color = (c) => { const e = el("button", `color ${c.arg}${c.on ? " on" : ""}`); e.type = "button"; e.setAttribute("aria-label", c.label); e.setAttribute("aria-pressed", String(c.on)); e.onclick = () => window.bar.act(c.act, c.arg); return e; };
  const row = el("div", "row");
  row.append(...v.tools.map(tool), el("span", "sep"), ...v.colors.map(color), el("span", "sep"), ...v.rest.map(tool));
  return [row];
}));
