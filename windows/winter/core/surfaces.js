"use strict";
// Окна других программ глазами «Зимы» (только рамки и номера — от mu-winter.exe), какие кромки получают снег,
// и что изменилось между опросами. Как `WinterSurfaces`/`WindowTracker` на Mac; рамки — {x, y, w, h} в DIP, y вниз.
// Окно: { id, pid, exe?, frame, topmost?, alpha?, hiddenFromCapture?, maximized? }.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterConstants: C } = require("./constants");
  const { visibleSpans, span } = require("./drift");

  /**
   * Кромки окон на одном мониторе (окна — в локальных координатах монитора, спереди назад).
   * screen — {w, h}; topInset — что занято сверху (на Windows 0: строки меню нет).
   * rules — { noDriftApps: Set<exe в нижнем регистре>, showInCapture }.
   */
  function windowEdges(windows, screen, topInset, rules) {
    const edges = [];
    const front = [];
    const noDrift = rules.noDriftApps || new Set();
    for (const w of windows) {
      const f = w.frame;
      if (!((w.alpha ?? 1) > 0.01 && f.w > 1 && f.h > 1)) continue;
      // Заслоняют все видимые окна; снег — только на обычных (не «поверх всех»).
      const carries = !w.topmost && mayCarry(w, noDrift, rules.showInCapture);
      const done = () => front.push(f);
      if (!carries) { done(); continue; }
      const ok = f.w >= C.minWindowWidth && f.y >= topInset + C.menuBarGap && f.y < screen.h - 20 && f.x + f.w > 0 && f.x < screen.w;
      // Развёрнутое или полноэкранное окно — без сугроба.
      const big = w.maximized || (f.w >= screen.w - 1 && f.h >= screen.h - topInset - 1);
      if (ok && !big) {
        const spans = visibleSpans(span(f.x, f.x + f.w), f.y, front, span(0, screen.w), C.windowMaxHeight);
        if (spans.length) edges.push({ windowID: w.id, frame: f, visible: spans });
      }
      done();
    }
    return edges;
  }

  function mayCarry(w, noDrift, showInCapture) {
    if (w.exe && noDrift.has(String(w.exe).toLowerCase())) return false;
    // Жёсткий критерий ТЗ 3: при видимой в захвате зиме по снегу нельзя угадать скрытое от захвата окно.
    if (showInCapture && w.hiddenFromCapture) return false;
    return true;
  }

  /** На мониторе полноэкранная программа: окно закрывает весь монитор (вместе с панелью задач). */
  function hasFullscreen(windows, screen) {
    return windows.some((w) => (w.alpha ?? 1) > 0.01 && Math.abs(w.frame.x) < 1 && Math.abs(w.frame.y) < 1
      && Math.abs(w.frame.w - screen.w) < 1 && Math.abs(w.frame.h - screen.h) < 1);
  }

  /**
   * Гирлянда по верху экрана легла бы на кнопки «свернуть/закрыть» развёрнутого окна: прячем её, если верх такого окна
   * (полоса высотой `band`) хоть где-то виден из-под окон впереди.
   */
  function garlandBlocked(windows, screen, band) {
    const front = [];
    for (const w of windows) {
      const f = w.frame;
      const big = w.maximized || (Math.abs(f.x) < 1 && Math.abs(f.y) < 1 && f.w >= screen.w - 1 && f.h >= screen.h - 1);
      if (big && f.y < band) {
        const spans = visibleSpans(span(Math.max(0, f.x), Math.min(screen.w, f.x + f.w)), Math.max(0, f.y) + band, front, span(0, screen.w), band);
        if (spans.length) return true;
      }
      front.push(f);
    }
    return false;
  }

  /** Сравнивает опросы окон и выдаёт события: moved / resized / vanished. */
  class WindowTracker {
    constructor() { this.frames = new Map(); this.lastTime = null; this.lastMotion = -Infinity; }

    update(windows, now) {
      const dt = this.lastTime == null ? 0 : Math.max(1 / 240, now - this.lastTime);
      this.lastTime = now;
      const next = new Map();
      const changes = [];
      for (const w of windows) {
        if (w.topmost) continue;
        next.set(w.id, w.frame);
        const old = this.frames.get(w.id);
        if (!old || (old.x === w.frame.x && old.y === w.frame.y && old.w === w.frame.w && old.h === w.frame.h)) continue;
        if (Math.abs(old.w - w.frame.w) > 0.5 || Math.abs(old.h - w.frame.h) > 0.5) changes.push({ type: "resized", id: w.id, frame: w.frame });
        else {
          const dx = w.frame.x - old.x, dy = w.frame.y - old.y;
          changes.push({ type: "moved", id: w.id, dx, dy, speed: dt > 0 ? Math.hypot(dx, dy) / dt : 0 });
        }
        this.lastMotion = now;
      }
      for (const [id, f] of this.frames) if (!next.has(id)) changes.push({ type: "vanished", id, lastFrame: f });
      this.frames = next;
      return changes.sort((a, b) => a.id - b.id);
    }

    pollInterval(now) { return now - this.lastMotion < C.movingHoldSeconds ? 1 / C.movingPollHz : 1 / C.idlePollHz; }
  }

  /**
   * Встряска окна: быстрые развороты туда-обратно. Второй разворот подряд (в пределах shakeReversalWindow) — стряхивание
   * №0, следующие — №1, №2 (доли shakeBurstShares). Плечо короче shakeMinLeg — дрожь, не встряска. Как ShakeDetector на Mac.
   */
  class ShakeDetector {
    constructor() { this.states = new Map(); }

    /** Окно id сдвинулось на (dx, dy) в момент now. Номер стряхивания, если оно случилось сейчас, иначе null. */
    moved(id, dx, dy, now) {
      const s = this.states.get(id) || { x: { dir: 0, leg: 0 }, y: { dir: 0, leg: 0 }, reversals: 0, lastReversal: -Infinity };
      if (now - s.lastReversal > C.shakeReversalWindow) s.reversals = 0;
      const rx = ShakeDetector.feed(s.x, dx), ry = ShakeDetector.feed(s.y, dy);
      let burst = null;
      if (rx || ry) {
        s.reversals += 1;
        s.lastReversal = now;
        const k = s.reversals - 2;
        if (k >= 0 && k < C.shakeBurstShares.length) burst = k;
      }
      this.states.set(id, s);
      return burst;
    }

    forget(id) { this.states.delete(id); }

    static feed(a, d) {
      if (!(Math.abs(d) > 0.01)) return false;
      const dir = d > 0 ? 1 : -1;
      if (dir === a.dir || a.dir === 0) { a.dir = dir; a.leg += Math.abs(d); return false; }
      const reversed = a.leg >= C.shakeMinLeg;
      a.dir = dir; a.leg = Math.abs(d);
      return reversed;
    }
  }

  /**
   * Панель задач на этом мониторе: { frame (локальная), edge: bottom|top|left|right, autohide, centered }.
   * Кромка для сугроба — только снизу, без автоскрытия и с правдоподобной рамкой; при сомнении сугроба нет (ТЗ 8).
   */
  function taskbarEdge(bar, screen) {
    if (!bar || bar.edge !== "bottom" || bar.autohide || !bar.frame) return null;
    const f = bar.frame;
    if (!(f.w >= screen.w * 0.5 && f.h >= 24 && f.h <= 200 && f.x >= -1 && f.x + f.w <= screen.w + 1 && f.y + f.h <= screen.h + 1 && f.y + f.h >= screen.h - 40)) return null;
    return f;
  }

  return { windowEdges, hasFullscreen, garlandBlocked, WindowTracker, ShakeDetector, taskbarEdge };
});
