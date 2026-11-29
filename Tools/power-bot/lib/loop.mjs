// Цикл без наложений: следующий проход — только после конца прошлого.
export function startLoop(run, everyMs, { log = console, timer = setTimeout } = {}) {
  let stopped = false, handle = null;
  const tick = async () => {
    const started = Date.now();
    try { await run(); } catch (e) { log.error(e); }
    if (!stopped) handle = timer(tick, Math.max(1000, everyMs - (Date.now() - started)));
  };
  const first = tick();
  return { first, stop() { stopped = true; clearTimeout(handle); } };
}
