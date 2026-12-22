"use strict";
// Холст ведущего поверх транслируемого экрана: перо, маркер, стрелка, рамка. Зрители видят его в самой картинке.
const COLORS = { red: "#ff453a", yellow: "#ffd60a", green: "#30d158", blue: "#0a84ff", white: "#ffffff" };
const FADE_AFTER = 3000, FADE_FOR = 500;

/** Точки фигуры от a до b (пиксели): стрелка — линия с наконечником, рамка — замкнутая. */
function shape(tool, a, b) {
  if (tool === "rect") return [a, [b[0], a[1]], b, [a[0], b[1]], a];
  const angle = Math.atan2(b[1] - a[1], b[0] - a[0]), head = Math.min(Math.hypot(b[0] - a[0], b[1] - a[1]) * 0.4, 28);
  const wing = (turn) => [b[0] - head * Math.cos(angle + turn), b[1] - head * Math.sin(angle + turn)];
  return [a, b, wing(0.5), b, wing(-0.5)];
}
/** Непрозрачность штриха: «Исчезает» — 3 с целиком, потом гаснет. */
function alphaAt(stroke, now) { return stroke.fade ? Math.max(0, Math.min(1, 1 - (now - stroke.end - FADE_AFTER) / FADE_FOR)) : 1; }

if (typeof document !== "undefined") {
  const canvas = document.getElementById("c"), ctx = canvas.getContext("2d");
  let pen = { tool: "pen", color: "red", fade: false }, strokes = [], current = null, asked = false;
  const ask = () => { if (!asked) { asked = true; requestAnimationFrame(render); } };
  function render(now) {
    asked = false;
    const dpr = devicePixelRatio || 1;
    if (canvas.width !== Math.round(innerWidth * dpr) || canvas.height !== Math.round(innerHeight * dpr)) { canvas.width = Math.round(innerWidth * dpr); canvas.height = Math.round(innerHeight * dpr); }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.clearRect(0, 0, innerWidth, innerHeight);
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    strokes = strokes.filter((s) => alphaAt(s, now) > 0);
    for (const s of current ? [...strokes, current] : strokes) {
      const marker = s.tool === "marker";
      ctx.globalAlpha = (s === current ? 1 : alphaAt(s, now)) * (marker ? 0.4 : 1);
      ctx.strokeStyle = COLORS[s.color] || COLORS.red; ctx.lineWidth = marker ? 20 : 5;
      ctx.beginPath(); s.points.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y))); ctx.stroke();
    }
    ctx.globalAlpha = 1;
    if (strokes.some((s) => s.fade)) ask();
  }
  canvas.onpointerdown = (e) => {
    if (e.button !== 0 || pen.tool === "mouse") return;
    canvas.setPointerCapture(e.pointerId);
    current = { tool: pen.tool, color: pen.color, fade: pen.fade, start: [e.clientX, e.clientY], points: [[e.clientX, e.clientY]] };
  };
  canvas.onpointermove = (e) => {
    if (!current) return;
    const p = [e.clientX, e.clientY];
    if (current.tool === "pen" || current.tool === "marker") current.points.push(p); else current.points = shape(current.tool, current.start, p);
    ask();
  };
  canvas.onpointerup = canvas.onpointercancel = () => {
    if (current && current.points.length > 1) strokes.push({ ...current, end: performance.now() });
    current = null; ask();
  };
  addEventListener("resize", ask);
  window.bar.onPen((p) => { pen = p; canvas.style.cursor = p.tool === "mouse" ? "default" : "crosshair"; });
  window.bar.onUndo(() => { strokes.pop(); ask(); });
  window.bar.onClear(() => { strokes = []; current = null; ask(); });
}
if (typeof module !== "undefined") module.exports = { shape, alphaAt };
