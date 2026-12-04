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
      reportCounts();
    }
    if (stage.animating && !stage.hiddenHere) raf = requestAnimationFrame(frame);
    else { last = 0; acc = 0; }
  }

  /** Перерисовать: в движении — цикл уже идёт; в покое — один кадр. */
  function kick() { if (!raf) raf = requestAnimationFrame(frame); }

  // ---------- мышь: снеговики и ёлки ----------
  // Окно пропускает клики насквозь, движения мыши ему не приходят: где курсор, сообщает main (опрос помощника, без
  // глобального хука мыши — forward у setIgnoreMouseEvents его ставил). Над фигурой, в полосе Alt-клика при зажатом Alt
  // и пока фигуру несут — просим main ловить мышь; тогда события настоящие. Иначе снова насквозь.
  let helperAlt = false, eventAlt = false, wantMouse = false, lastPoint = null, countsSent = "";
  const pointOf = (e) => ({ x: e.clientX, y: e.clientY });
  function updateMouse() {
    const want = !!lastPoint && stage.wantsMouse(lastPoint, helperAlt || eventAlt);
    const dragging = !!stage.scene && stage.scene.decor.draggingID != null;
    document.body.style.cursor = dragging ? "grabbing" : want && stage.hitAt(lastPoint) != null ? "grab" : want ? "copy" : "";
    if (want !== wantMouse) { wantMouse = want; window.winterHost.mouse(want); }
  }
  function reportCounts() {
    const c = stage.decorCounts, key = `${c.snowmen}:${c.trees}:${c.total}:${c.guests}:${c.glow}`;
    if (key !== countsSent) { countsSent = key; window.winterHost.counts(c); }
  }
  window.addEventListener("mousemove", (e) => {
    lastPoint = pointOf(e);
    stage.setCursor(lastPoint);
    eventAlt = e.altKey;
    stage.pointerMove(lastPoint);
    if (stage.scene && stage.scene.decor.draggingID != null) kick();
    updateMouse();
  });
  // Курсор от main, пока окно мышь не ловит (ловит — приходят настоящие события). null — курсор ушёл с этого монитора.
  window.winterHost.onPointer((p) => {
    if (wantMouse) return;
    if (!p) {
      if (!lastPoint) return;
      stage.pointerUp(); lastPoint = null; stage.setCursor(null); updateMouse();
      return;
    }
    lastPoint = { x: Number(p.x) || 0, y: Number(p.y) || 0 };
    stage.setCursor(lastPoint);
    eventAlt = false;
    stage.pointerMove(lastPoint);
    if (stage.scene && stage.scene.decor.draggingID != null) kick();
    updateMouse();
  });
  window.addEventListener("mousedown", (e) => {
    if (e.button !== 0) return;
    lastPoint = pointOf(e);
    if (stage.pointerDown(lastPoint, { alt: helperAlt || e.altKey, clicks: e.detail || 1 })) { e.preventDefault(); kick(); }
    updateMouse();
  });
  window.addEventListener("mouseup", (e) => {
    if (e.button !== 0) return;
    stage.pointerUp(); kick(); updateMouse();
  });
  window.addEventListener("mouseleave", () => { stage.pointerUp(); lastPoint = null; stage.setCursor(null); updateMouse(); });
  window.addEventListener("blur", () => { stage.pointerUp(); updateMouse(); });
  // Звук играет только тот оверлей, кому main прислал on; AudioContext появляется при первом on.
  let sound = null;
  window.winterHost.onSound((v) => {
    if (!v || (!v.on && !sound)) return;
    if (!sound) sound = new window.WinterSound();
    try { sound.set(v); } catch (_) {}
  });
  window.addEventListener("pagehide", () => { if (sound) sound.dispose(); });
  window.winterHost.onAlt((down) => { helperAlt = !!down; if (!down) eventAlt = false; updateMouse(); });

  let prewarmed = false; // мех гостей считается один раз (~0.1 с) — заранее, в простое, а не в кадре прихода гостя
  window.winterHost.onConfig((cfg) => {
    stage.configure(cfg); fit(); kick(); updateMouse();
    if (!prewarmed && cfg.state.state === "running" && cfg.settings.guestKinds.length && window.WinterGuestDraw?.prewarm) {
      prewarmed = true;
      (window.requestIdleCallback || setTimeout)(() => window.WinterGuestDraw.prewarm(), { timeout: 5000 });
    }
  });
  window.winterHost.onSurfaces((s) => { stage.setSurfaces(s, performance.now() / 1000); kick(); updateMouse(); });
  window.winterHost.onCommand((cmd) => {
    if (cmd && cmd.type === "clearSnow") stage.clearSnow();
    else if (cmd && cmd.type === "resetScene") stage.resetScene();
    else if (cmd && cmd.type === "addSnowman") stage.addSnowman();
    else if (cmd && cmd.type === "addTree") stage.addTree();
    else if (cmd && cmd.type === "removeDecor") stage.removeDecor();
    else if (cmd && cmd.type === "callGuest") stage.callGuest(String(cmd.kind));
    else if (cmd && cmd.type === "callGlow") stage.callGlow(String(cmd.kind));
    kick(); reportCounts(); updateMouse();
  });
  window.addEventListener("resize", () => { fit(); kick(); });
})();
