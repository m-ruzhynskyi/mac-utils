"use strict";
// Подписи — на языке интерфейса (preload: window.i18n); без него — ключи не подставляются.
if (window.i18n) {
  document.documentElement.lang = window.i18n.lang;
  for (const el of document.querySelectorAll("[data-i18n]")) el.textContent = window.i18n.t(el.dataset.i18n);
  document.title = `MU Station · ${window.i18n.t("station.quit.title")}`;
}
// Окно выхода: «Остаться» — по умолчанию (Enter, Esc); «Выйти» — только кликом или Tab → Enter.
document.getElementById("stay").addEventListener("click", () => window.muQuit.answer(false));
document.getElementById("quit").addEventListener("click", () => window.muQuit.answer(true));
document.addEventListener("keydown", (e) => { if (e.key === "Escape") window.muQuit.answer(false); });
