"use strict";
// Тост MU Station: заголовок, строка, до двух кнопок. Текст — textContent (без разметки из данных).
const box = document.getElementById("t");
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const theme = (t) => {
  const dark = t === "dark" || (t !== "light" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
};

window.toast.onClear(() => box.replaceChildren());
window.toast.onShow((t) => {
  theme(t.theme);
  box.replaceChildren();
  const head = el("div", "th");
  const av = el("span", "av"); av.innerHTML = LOGO; head.append(av, el("span", "", t.group || "MU Station"));
  const x = el("button", "x"); x.type = "button"; x.setAttribute("aria-label", t.closeLabel || "×"); x.innerHTML = `<span class="i" data-i>${icon("x")}</span>`;
  x.addEventListener("click", () => window.toast.close());
  box.append(head, x, el("b", "", t.title));
  if (t.body) box.append(el("span", "small", t.body));
  if (t.actions?.length) {
    const acts = el("div", "acts");
    for (const a of t.actions) {
      const b = el("button", `btn sm${a.primary ? " p" : ""}`, a.label); b.type = "button";
      b.addEventListener("click", () => window.toast.act(a.i));
      acts.append(b);
    }
    box.append(acts);
  }
  requestAnimationFrame(() => window.toast.size(Math.ceil(box.getBoundingClientRect().height) + 2));
});
box.addEventListener("mouseenter", () => window.toast.hold(true));
box.addEventListener("mouseleave", () => window.toast.hold(false));
