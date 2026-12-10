"use strict";
// Окно выхода: «Остаться» — по умолчанию (Enter, Esc); «Выйти» — только кликом или Tab → Enter.
document.getElementById("stay").addEventListener("click", () => window.muQuit.answer(false));
document.getElementById("quit").addEventListener("click", () => window.muQuit.answer(true));
document.addEventListener("keydown", (e) => { if (e.key === "Escape") window.muQuit.answer(false); });
