"use strict";
// Цикл оверлея «Зимы» на одном мониторе: настройки и рамки окон приходят от main (winterHost), шаг и кадр — WinterStage.
// Кадры идут, только пока что-то движется (снег, осыпание, расчистка), с частотой режима (Эко 30, Баланс 60, Максимум 120).
// В паузе — один кадр на каждое изменение (сугробы едут вместе с окнами), без таймеров.
(function () {
  const canvas = document.getElementById("winter");
  const ctx = canvas.getContext("2d");
  const stage = new WinterStage();
  let pxW = 0, pxH = 0, scale = 1;
  let raf = 0, last = 0, acc = 0;

  function fit() {
    if (!stage.cfg) return;
    const dpr = window.devicePixelRatio || 1;
    const w = Math.max(1, Math.round(window.innerWidth * dpr)), h = Math.max(1, Math.round(window.innerHeight * dpr));
    if (w !== pxW || h !== pxH) { pxW = canvas.width = w; pxH = canvas.height = h; }
    // Окно стоит ровно на физической рамке монитора: пикселей на DIP монитора — по факту, а не по devicePixelRatio
    // (окно, созданное на мониторе с другим масштабом, живёт с его DPI).
    scale = Math.min(pxW / stage.cfg.w, pxH / stage.cfg.h);
  }

  function frame(now) {
    raf = 0;
    if (!stage.cfg) return;
    const dt = last ? Math.min(0.05, (now - last) / 1000) : 0;
    last = now; acc += dt;
    const need = stage.frameInterval * 0.92;
    if (acc >= need || dt === 0) {
      const step = Math.min(0.05, acc); acc = 0;
      const saved = stage.step(step);
      if (saved) window.winterHost.save(saved);
      stage.draw(ctx, pxW, pxH, scale);
    }
    if (stage.animating && !stage.hiddenHere) raf = requestAnimationFrame(frame);
    else { last = 0; acc = 0; }
  }

  /** Перерисовать: в движении — цикл уже идёт; в покое — один кадр. */
  function kick() { if (!raf) raf = requestAnimationFrame(frame); }

  window.winterHost.onConfig((cfg) => { stage.configure(cfg); fit(); kick(); });
  window.winterHost.onSurfaces((s) => { stage.setSurfaces(s, performance.now() / 1000); kick(); });
  window.winterHost.onCommand((cmd) => {
    if (cmd && cmd.type === "clearSnow") stage.clearSnow();
    else if (cmd && cmd.type === "resetScene") stage.resetScene();
    kick();
  });
  window.addEventListener("resize", () => { fit(); kick(); });
})();
