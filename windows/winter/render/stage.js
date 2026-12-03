"use strict";
// Сцена одного монитора для отрисовки: ядро (WinterScene, Garland) + кэш-слой сугробов + порядок слоёв как в макете v6.
// Без IPC и без DOM-окна: тот же код рисует и оверлей (overlay.js), и офскрин-проверку (PNG в .audit/winter-design/shots-win).
(function (root) {
  const W = root.WinterCore, D = root.WinterDraw, DD = root.WinterDecorDraw;
  const GD = () => root.WinterGuestDraw; // вид гостей (этап 4)
  const GL = () => root.WinterGlowDraw; // сияющие звери (этап 5)
  const { WinterScene, Garland, SnowField, garlandBlocked, FRAME_RATE } = W;

  const QUANT = 300; // кэш сугробов перерисовывается, когда наполнение сдвинулось на 1/300
  const SAVE_EVERY = 10; // с: сколько снега на земле — в main для winter-scene.json

  class WinterStage {
    constructor() {
      this.cfg = null;
      this.scene = null;
      this.time = 0;
      this.garland = null; this.garlandKey = "";
      this.garlandHidden = false;
      this.windows = [];
      this.aux = new WeakMap();
      this.layer = null; this.layerKey = "";
      this.prevY = new Float32Array(0);
      this.lastSave = 0; this.savedGround = -1;
      this.savedDecor = ""; this.lastDecorCheck = 0;
      this.rnd = D.prng(77);
    }

    /** cfg: { key, w, h, settings, state, dark, saved } */
    configure(cfg) {
      const fresh = !this.scene || !this.cfg || this.cfg.key !== cfg.key;
      this.cfg = cfg;
      if (fresh) {
        this.scene = new WinterScene({ key: cfg.key, w: cfg.w, h: cfg.h }, 9);
        if (cfg.saved) this.scene.restore(cfg.saved);
        this.savedGround = cfg.saved ? cfg.saved.ground : -1;
        this.savedDecor = this.decorSignature();
      } else this.scene.setGeometry({ key: cfg.key, w: cfg.w, h: cfg.h });
      this.updateGarland();
      if (this.lastSurfaces) this.setSurfaces(this.lastSurfaces, performance.now() / 1000);
      this.layerKey = "";
    }

    get settings() { return this.cfg.settings; }
    get running() { return !!this.cfg && this.cfg.state.state === "running"; }
    get calm() { return !!(this.cfg && this.cfg.state.calm); }
    get performance() { return (this.cfg && this.cfg.state.performance) || (this.cfg ? this.cfg.settings.performance : "balance"); }
    get frameInterval() { return 1 / (FRAME_RATE[this.performance] || 60); }
    /** Монитор занят полноэкранным окном, а «Над полноэкранными программами» выключено — тут зимы нет. */
    get hiddenHere() { return !!(this.scene && this.scene.fullscreenHere && !this.settings.overFullscreen); }
    /** Нужны ли кадры: снег идёт, осыпание или расчистка доигрывают. В паузе без движения — ни одного кадра. */
    get animating() { return !!this.scene && (this.running || this.scene.shed.parts.length > 0 || this.scene.isClearing || this.decorBusy || !this.scene.glow.isEmpty); }
    /** Декорацию несут, она падает или тает — кадры нужны и на паузе. */
    get decorBusy() { return this.scene.decor.items.some((d) => d.dragging || !d.anchor || d.melt != null); }

    updateGarland() {
      const s = this.settings, calm = this.calm;
      const key = [this.cfg.w, s.garlandMode, s.palette, s.garlandBrightness, s.starsAndTrees, calm].join(":");
      if (key !== this.garlandKey) { this.garlandKey = key; this.garland = new Garland(this.cfg.w, 0, s, calm); }
    }

    /** Окна и панель задач этого монитора (локальные DIP, спереди назад). */
    setSurfaces(surfaces, now = performance.now() / 1000) {
      this.lastSurfaces = surfaces;
      if (!this.scene) return;
      const s = this.settings;
      this.windows = surfaces.windows || [];
      this.scene.updateSurfaces({
        windows: this.windows, taskbar: surfaces.taskbar || null, settings: s, now,
        rules: { noDriftApps: new Set(s.noDriftApps.map((a) => a.toLowerCase())), showInCapture: s.showInCapture },
      });
      this.garlandHidden = s.hideGarlandOverMaximized !== false && garlandBlocked(this.windows, { w: this.cfg.w, h: this.cfg.h }, this.garland ? this.garland.bottom : 40);
    }

    clearSnow() { this.scene?.clearSnow(this.time); }
    resetScene() { if (this.scene) { this.scene.clearSnow(this.time); this.savedGround = 0; } }

    // ---------- декорации (этап 3) ----------
    /** «Слепить снеговика» / «Добавить ёлку» / «Убрать декорации» из трея. */
    addSnowman() { return this.running && this.scene ? this.scene.addBall() : null; }
    addTree() { return this.running && this.scene ? this.scene.addTree() : null; }
    removeDecor() { this.scene?.removeAllDecor(this.time); }
    get decorCounts() {
      const dc = this.scene ? this.scene.decor : null;
      if (!dc) return { snowmen: 0, trees: 0, total: 0, guests: 0 };
      return { snowmen: dc.snowmanCount, trees: dc.treeCount, total: dc.items.filter((d) => d.melt == null).length, guests: this.scene.guests.count,
        glow: this.scene.glow.beast ? 1 : 0 };
    }

    /** «Сияющие звери ›» / пришёл сам (main). Один зверь на монитор. */
    callGlow(kind) { return this.running && this.scene ? this.scene.summonGlow(kind, this.time) : false; }

    /** «Позвать гостей ›» / сами зашли (main). */
    callGuest(kind) { return this.running && this.scene ? this.scene.spawnGuest(kind, this.time) : 0; }
    /** Курсор на этом мониторе (или null) — гости его обходят. */
    setCursor(p) { if (this.scene) this.scene.cursor = p ? { x: p.x, y: p.y } : null; }
    guestAt(p) {
      const hits = this.scene ? this.scene.guestHitRects : [];
      for (let i = hits.length - 1; i >= 0; i--) {
        const r = hits[i].rect;
        if (p.x >= r.x && p.x <= r.x + r.w && p.y >= r.y && p.y <= r.y + r.h) return hits[i].id;
      }
      return null;
    }

    /** Фигура под точкой (верхняя — последняя нарисованная). */
    hitAt(p) {
      const hits = this.scene ? this.scene.decorHitRects : [];
      for (let i = hits.length - 1; i >= 0; i--) {
        const r = hits[i].rect;
        if (p.x >= r.x && p.x <= r.x + r.w && p.y >= r.y && p.y <= r.y + r.h) return hits[i].id;
      }
      return null;
    }
    inAltStrip(p) { const r = this.scene && this.scene.altClickStrip; return !!r && p.y >= r.y && p.x >= r.x && p.x <= r.x + r.w; }

    /** Ловить ли мышь в этой точке: только над фигурами, полоса Alt-клика — пока зажат Alt; на паузе — нигде. */
    wantsMouse(p, alt) {
      if (!this.scene || !this.running || this.hiddenHere) return false;
      return this.scene.decor.draggingID != null || this.hitAt(p) != null || this.guestAt(p) != null || (!!alt && this.inAltStrip(p));
    }

    /** Нажатие: Alt-клик по полосе — новый ком сразу в руке; двойной клик — снеговик рассыпается, ёлка тает. */
    pointerDown(p, { alt = false, clicks = 1 } = {}) {
      if (!this.wantsMouse(p, alt)) return false;
      const sc = this.scene, id = this.hitAt(p);
      const guest = id == null ? this.guestAt(p) : null;
      if (guest != null && !(alt && this.inAltStrip(p))) { sc.pokeGuest(guest, this.time); return true; } // гостя не таскают — отзывается
      if (id == null) {
        const ball = sc.addBall(p.x);
        if (ball == null) return false;
        sc.beginDrag(ball, p);
      } else if (clicks >= 2) sc.destroyDecor(id, this.time);
      else sc.beginDrag(id, p);
      return true;
    }
    pointerMove(p) { if (this.scene && this.scene.decor.draggingID != null) this.scene.dragDecor(p, this.time); }
    pointerUp() { if (this.scene && this.scene.decor.draggingID != null) this.scene.endDrag(this.time); }

    decorSignature() {
      return this.scene ? JSON.stringify(this.scene.savedDecor.map((d) => [d.kind, d.tiers.map((r) => Math.round(r * 10)), Math.round(d.x), d.seed])) : "";
    }

    /** Шаг на dt секунд. Возвращает { ground } раз в SAVE_EVERY с, если земля изменилась (для сохранения сцены). */
    step(dt) {
      if (!this.scene) return null;
      const sc = this.scene, s = this.settings, running = this.running;
      if (running) this.time += dt; else if (sc.shed.parts.length || sc.isClearing || this.decorBusy || !sc.glow.isEmpty) this.time += dt;
      const flakes = sc.snow.flakes;
      if (this.prevY.length < flakes.length) this.prevY = new Float32Array(flakes.length * 2);
      for (let i = 0; i < flakes.length; i++) this.prevY[i] = flakes[i].y;
      const cap = Number.isFinite(this.cfg.flakeCap) ? this.cfg.flakeCap : W.WinterConstants.maxFlakes;
      const target = Math.min(cap, SnowField.target(this.cfg.w, this.cfg.h, { ...s, performance: this.performance }));
      this.wind = sc.step(dt, this.time, s, running, this.calm, target);
      if (running && dt > 0) this.settle();
      // Декорации — раз в секунду, когда их никто не несёт; земля — раз в SAVE_EVERY с.
      let decorChanged = false;
      if (Math.abs(this.time - this.lastDecorCheck) >= 1 && sc.decor.draggingID == null) {
        this.lastDecorCheck = this.time;
        const sig = this.decorSignature();
        if (sig !== this.savedDecor) { this.savedDecor = sig; decorChanged = true; }
      }
      let groundChanged = false;
      if (this.time - this.lastSave >= SAVE_EVERY) {
        this.lastSave = this.time;
        const ground = sc.floor ? sc.floor.fill : 0;
        if (Math.abs(ground - this.savedGround) > 0.002) { this.savedGround = ground; groundChanged = true; }
      }
      if (decorChanged || groundChanged) return { key: this.cfg.key, ground: sc.floor ? sc.floor.fill : Math.max(0, this.savedGround), decor: sc.savedDecor };
      return null;
    }

    /** Средний слой садится на сугробы: снежинка исчезает, на кромке на 6 с остаётся блёстка (как в макете). */
    settle() {
      const sc = this.scene, fl = sc.snow.flakes, sway = this.calm ? W.WinterConstants.calmSway : 1;
      const drifts = sc.drifts;
      if (!drifts.length) return;
      for (let i = 0; i < fl.length; i++) {
        const f = fl[i];
        if (f.layer !== 1) continue;
        const py = this.prevY[i], xd = SnowField.drawX(f, this.time, sway);
        for (const d of drifts) {
          if (xd < d.left || xd > d.right) continue;
          if (d.kind === "window" && !d.visible.some((v) => xd >= v.a && xd <= v.b)) continue;
          const ty = d.top(xd);
          if (py < ty && f.y >= ty) {
            if (this.rnd() < 0.6) {
              const aux = this.auxOf(d);
              aux.settled.push({ x: xd - d.left, r: f.radius, t0: this.time });
              if (aux.settled.length > 90) aux.settled.shift();
              fl[i] = sc.snow.spawn(false, this.settings, 1);
            }
            break;
          }
        }
      }
    }

    auxOf(d) {
      let a = this.aux.get(d);
      if (!a || Math.abs(a.width - d.width) > 0.5) { a = D.driftAux(d); this.aux.set(d, a); }
      return a;
    }

    /** Кадр. ctx — контекст холста pxW×pxH; scale — пикселей на DIP. */
    draw(ctx, pxW, pxH, scale) {
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, pxW, pxH);
      if (!this.scene || this.hiddenHere) return;
      const s = this.settings, dark = !!this.cfg.dark, pal = dark ? D.PAL.dark : D.PAL.light, S = D.sprites(dark);
      const T = this.time, H = this.cfg.h, calm = this.calm, sway = calm ? W.WinterConstants.calmSway : 1;
      const gust = this.wind ? this.wind.gust : 0;
      const flakes = this.scene.snow.flakes;
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
      D.drawFlakes(ctx, flakes, 0, S, T, sway, H);
      // сугробы — из кэш-слоя, искорки и осевшие снежинки — живьём
      const drifts = this.scene.drifts;
      this.drawLayer(ctx, drifts, pal, pxW, pxH, scale, dark);
      for (const d of drifts) D.drawDriftLive(ctx, d, this.auxOf(d), S, T, calm);
      if (DD && this.scene.decor.items.length + this.scene.decor.trail.length) DD.drawDecor(ctx, this.scene, pal, S, T, calm, dark, scale, this.time);
      if (GD() && this.scene.guests.items.length) GD().drawGuests(ctx, this.scene.guests.items, pal, T, gust, calm, scale);
      if (GL() && !this.scene.glow.isEmpty) GL().draw(ctx, this.scene.glow, T, dark, W.glowAlpha(s), s.glowLight !== false, calm, scale);
      D.drawShed(ctx, this.scene.shed.parts, pal, S);
      if (s.garlandOn && !this.garlandHidden && this.garland) D.drawGarland(ctx, this.garland, T, gust, pal, dark, S);
      D.drawFlakes(ctx, flakes, 1, S, T, sway, H);
    }

    drawLayer(ctx, drifts, pal, pxW, pxH, scale, dark) {
      const key = `${pxW}x${pxH}@${scale}:${dark ? 1 : 0}|` + drifts.map((d) => `${d.kind}:${d.seed}:${d.left.toFixed(1)}:${d.width.toFixed(1)}:${d.edgeY.toFixed(1)}:${Math.round(d.fill * QUANT)}:${d.extraVersion}:${d.visible.map((v) => v.a.toFixed(0) + "-" + v.b.toFixed(0)).join(",")}`).join("|");
      if (!this.layer || this.layer.width !== pxW || this.layer.height !== pxH) {
        this.layer = typeof OffscreenCanvas === "function" ? new OffscreenCanvas(pxW, pxH) : Object.assign(document.createElement("canvas"), { width: pxW, height: pxH });
        this.layerKey = "";
      }
      if (key !== this.layerKey) {
        this.layerKey = key;
        const c = this.layer.getContext("2d");
        c.setTransform(1, 0, 0, 1, 0, 0); c.clearRect(0, 0, pxW, pxH);
        c.setTransform(scale, 0, 0, scale, 0, 0);
        for (const d of drifts) D.drawDriftBody(c, d, pal, this.cfg.h);
      }
      ctx.save(); ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.drawImage(this.layer, 0, 0); ctx.restore();
    }
  }

  root.WinterStage = WinterStage;
})(globalThis);
