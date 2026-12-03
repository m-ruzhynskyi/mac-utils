"use strict";
// Всё, что «Зима» держит на одном мониторе: снег в воздухе, сугробы, осыпание — как `WinterScene` на Mac.
// Координаты локальные (0,0 — левый верх монитора, y вниз), в DIP. Без DOM: шаги детерминированы (тесты в Node).
// Отличие Windows: вместо Дока — панель задач; если она внизу и не скрывается, её сугроб («bar») служит и землёй.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");
  const { Drift, span, barDip, BAR_MAX_HEIGHT } = require("./drift");
  const { windowEdges, hasFullscreen, WindowTracker, ShakeDetector, taskbarEdge } = require("./surfaces");
  const { windAt, SnowField, ShedField } = require("./snow");
  const { DecorField, installDecor } = require("./decor");
  const { GuestField, installGuests } = require("./guests");
  const { GlowField, installGlow } = require("./glow");

  const windowSeed = (id) => (Math.abs(Number(id) || 0) % 9973) + 3;

  class WinterScene {
    /** geometry: { key, w, h } — монитор в DIP. */
    constructor(geometry, seed = 9) {
      this.geometry = { ...geometry };
      this.seedBase = seed;
      this.snow = new SnowField(geometry.w, geometry.h, seed);
      this.shed = new ShedField(seed);
      this.windowDrifts = new Map();
      this.floor = null; // земля или панель задач
      this.fullscreenHere = false;
      this.tracker = new WindowTracker();
      this.shakes = new ShakeDetector();
      this.lastJerk = new Map();
      this.clearing = null;
      this.pendingRestore = null;
      this.lowBar = false;
      this.baseY = geometry.h; // линия земли без сугроба: верх панели задач внизу или низ экрана
      this.decor = new DecorField(seed); // снеговики, ёлки, след кома (этап 3)
      this.guests = new GuestField(seed); // гости (этап 4)
      this.glow = new GlowField(seed); // сияющие звери (этап 5)
      this.cursor = null; // курсор на этом мониторе (y вниз) — гости его обходят
      this.frontWindowID = null; // переднее обычное окно — у него птицы не садятся на кнопки заголовка
    }

    setGeometry(g) {
      if (g.w === this.geometry.w && g.h === this.geometry.h && g.key === this.geometry.key) return;
      this.geometry = { ...g };
      this.snow.resize(g.w, g.h);
    }

    /** Сугробы для отрисовки: окна по номеру, земля последней. */
    get drifts() {
      const out = [...this.windowDrifts.keys()].sort((a, b) => a - b).map((id) => this.windowDrifts.get(id))
        .filter((d) => d.visible.length && d.fill > 0.001);
      if (this.floor && this.floor.fill > 0.001) out.push(this.floor);
      return out;
    }

    /**
     * Обновить кромки. windows — окна этого монитора в локальных DIP, спереди назад (свои окна уже отброшены);
     * taskbar — { frame (локальная), edge, autohide, centered } или null. Возвращает true, если надо перерисовать.
     */
    updateSurfaces({ windows, taskbar, settings, rules, now }) {
      const screen = { w: this.geometry.w, h: this.geometry.h };
      this.fullscreenHere = hasFullscreen(windows, screen);
      const front = windows.find((w) => !w.topmost);
      this.frontWindowID = front ? front.id : null;
      // Где Alt-клик не лепит ком: окна и сама панель задач (с зажатым Alt нажатие должно дойти до них).
      this.altBlockers = windows.map((w) => w.frame).concat(taskbar && taskbar.frame ? [taskbar.frame] : []);
      const before = this.drifts.map((d) => d.signature()).join("|");

      for (const ch of this.tracker.update(windows, now)) {
        if (ch.type === "moved") {
          const d = this.windowDrifts.get(ch.id);
          if (!d) continue;
          d.move(ch.dx, ch.dy);
          const k = this.shakes.moved(ch.id, ch.dx, ch.dy, now);
          if (k !== null) {
            // Встряска: сначала падает почти всё (пласты), потом остатки. Важнее рывка.
            if (d.fill > 0.02 || d.extra.some((v) => v > 0.3)) {
              this.shed.burst(d, C.shakeBurstShares[k]);
              d.shed(k === 0 ? C.shakeKeepFirst : C.shakeKeepNext);
            }
            this.lastJerk.set(ch.id, now);
          } else if (ch.speed > C.jerkSpeed && now - (this.lastJerk.get(ch.id) ?? -10) > 0.3 && d.fill > 0.05) {
            this.lastJerk.set(ch.id, now);
            this.shed.burst(d, 0.4);
            d.shed(C.jerkKeep);
          } else if (ch.speed > C.dragSpeed) {
            d.fill *= Math.max(0, 1 - C.dragLossPerSecond / C.movingPollHz);
          }
        } else if (ch.type === "resized") {
          this.windowDrifts.get(ch.id)?.reshape(ch.frame.x, ch.frame.w, ch.frame.y);
        } else {
          const d = this.windowDrifts.get(ch.id);
          this.windowDrifts.delete(ch.id);
          if (d && d.visible.length && d.fill > 0.02) this.shed.burst(d, 1);
          this.lastJerk.delete(ch.id);
          this.shakes.forget(ch.id);
        }
      }

      const edges = settings.driftsOnWindows ? windowEdges(windows, screen, 0, rules) : [];
      const seen = new Set();
      for (const e of edges) {
        seen.add(e.windowID);
        let d = this.windowDrifts.get(e.windowID);
        if (d) d.reshape(e.frame.x, e.frame.w, e.frame.y);
        else { d = new Drift({ kind: "window", seed: windowSeed(e.windowID), left: e.frame.x, width: e.frame.w, edgeY: e.frame.y }); this.windowDrifts.set(e.windowID, d); }
        d.visible = e.visible;
      }
      const alive = new Set(windows.map((w) => w.id));
      for (const id of [...this.windowDrifts.keys()]) {
        if (seen.has(id)) continue;
        if (alive.has(id)) this.windowDrifts.get(id).visible = [];
        else this.windowDrifts.delete(id);
      }

      // Развёрнутое окно стоит прямо на панели задач: высокий сугроб закрыл бы его низ (строку состояния, прокрутку) —
      // над панелью остаётся низкая шапка, как над окном.
      this.lowBar = windows.some((w) => w.maximized && !w.topmost);
      this.updateFloor(taskbar, settings, screen);
      return this.drifts.map((d) => d.signature()).join("|") !== before;
    }

    /** Земля: сугроб на панели задач (снизу, без автоскрытия) или по низу экрана. Панель внизу скрывается — земли нет:
     *  выезжая, панель оказалась бы под снегом. «Сугроб на панели задач» выключен — земля тоже по её верху не ложится. */
    updateFloor(taskbar, settings, screen) {
      const bar = taskbarEdge(taskbar, screen);
      this.baseY = bar ? bar.y : screen.h;
      let want = null;
      if (bar && settings.driftOnDock) want = { kind: "bar", left: -6, width: screen.w + 12, edgeY: bar.y, dip: barDip(-6, screen.w + 12, taskbar.centered !== false) };
      else if (!bar && settings.driftsOnGround && !(taskbar && taskbar.edge === "bottom" && taskbar.autohide)) {
        want = { kind: "ground", left: -6, width: screen.w + 12, edgeY: screen.h, dip: null };
      }
      if (!want) { this.floor = null; return; }
      this.syncFloor(want);
      if (this.floor.kind === "bar") this.floor.maxHeight = this.lowBar ? C.windowMaxHeight : BAR_MAX_HEIGHT;
      this.applyPendingRestore();
    }

    syncFloor(want) {
      const f = this.floor;
      if (f && f.kind === want.kind) {
        f.reshape(want.left, want.width, want.edgeY);
        f.setDip(want.dip);
      } else {
        const fill = f ? f.fill : 0;
        const seed = want.kind === "bar" ? this.seedBase * 3 + 19 : this.seedBase * 5 + 29;
        this.floor = new Drift({ kind: want.kind, seed, left: want.left, width: want.width, edgeY: want.edgeY, fill, dip: want.dip });
      }
    }

    pollInterval(now) { return this.tracker.pollInterval(now); }

    /** Шаг. running=false — пауза: снег в воздухе убран, сугробы не растут, осыпание доигрывает. */
    step(dt, time, settings, running, calm, flakeCount) {
      const wind = windAt(time, settings, calm);
      if (running) {
        this.snow.setCount(flakeCount, settings);
        this.snow.step(dt, time, wind, settings, calm);
        if (settings.snowOn && !this.clearing) {
          for (const d of this.windowDrifts.values()) d.grow(dt, settings.density);
          this.floor?.grow(dt, settings.density);
        }
      } else this.snow.clear();
      const floor = this.floor, h = this.geometry.h;
      // Ком падает на панель задач или на землю (на сугробы окон не ложится: с них он и сорвался) и насыпает горку.
      const landings = this.shed.step(dt, wind.speed, (x) => (floor && x >= floor.left && x <= floor.right ? floor.top(x) : h));
      if (!this.clearing && floor) for (const l of landings) floor.bump(l.x, l.amount);
      this.stepClearing(time);
      this.stepDecor(dt, time);
      if (running) this.stepGuests(dt, time, this.cursor);
      if (running || !this.glow.isEmpty) this.stepGlow(dt, time, calm);
      return wind;
    }

    clearSnow(time) {
      const from = new Map();
      for (const [id, d] of this.windowDrifts) from.set(id, d.fill);
      this.clearing = { start: time, from, floor: this.floor ? this.floor.fill : 0 };
      for (const d of this.windowDrifts.values()) if (d.visible.length && d.fill > 0.05) this.shed.burst(d, 0.4);
    }

    get isClearing() { return !!this.clearing; }

    stepClearing(time) {
      const c = this.clearing;
      if (!c) return;
      const u = M.clamp((time - c.start) / C.clearSeconds, 0, 1), k = 1 - M.ease(u);
      for (const [id, d] of this.windowDrifts) d.fill = (c.from.get(id) ?? 0) * k;
      if (this.floor) this.floor.fill = c.floor * k;
      if (u >= 1) {
        this.clearing = null;
        for (const d of this.windowDrifts.values()) d.clearExtra();
        this.floor?.clearExtra();
      }
    }

    advanceGrowth(seconds, density) {
      for (const d of this.windowDrifts.values()) d.grow(seconds, density);
      this.floor?.grow(seconds, density);
    }

    /** Сохраняются земля и декорации (номера окон после перезапуска другие — декорации с окон встают на землю). */
    get saved() {
      const decor = this.savedDecor;
      return decor.length ? { ground: this.floor ? this.floor.fill : 0, decor } : { ground: this.floor ? this.floor.fill : 0 };
    }

    restore(s) {
      this.pendingRestore = s;
      if (s && s.decor) this.restoreDecor(s.decor); // высоту опоры шаг декораций уточнит, когда придут кромки
      this.applyPendingRestore();
    }

    applyPendingRestore() {
      const s = this.pendingRestore;
      if (!s || !this.floor) return;
      this.floor.fill = M.clamp(Number(s.ground) || 0, 0, 1);
      this.pendingRestore = null;
    }
  }

  installDecor(WinterScene);
  installGuests(WinterScene);
  installGlow(WinterScene);

  return { WinterScene, windowSeed };
});
