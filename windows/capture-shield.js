"use strict";
// Окно, которого не должны видеть зрители: защита от захвата ставится и ПРОВЕРЯЕТСЯ. setContentProtection об отказе не
// сообщает, а на прозрачном окне она уже дважды не вставала (affinity=0x0, см. protectOverlay в main.js). Что стоит на самом
// деле, говорит помощник. Пока нет ответа 0x11, страница окна пустая; не встало — владелец окна его прячет.

const EXCLUDED = 0x11; // WDA_EXCLUDEFROMCAPTURE
const MONITOR_ONLY = 0x1; // Windows 10 до 2004: в захвате чёрный прямоугольник — повторять бесполезно

/** Ответ помощника «affinity=0x11 err=…» → число; нет ответа — null. */
function parseAffinity(out) {
  const match = /affinity=0x([0-9a-f]+)/i.exec(String(out || ""));
  return match ? parseInt(match[1], 16) : null;
}

/** query(win, done(affinity | null)) — что стоит на окне. */
function createShield(query, verifyMs = 15_000) {
  const jobs = new WeakMap();

  function stop(win) {
    const job = jobs.get(win);
    if (job) { clearTimeout(job.timer); jobs.delete(win); }
  }

  /** Окно уже показано. onState: true — зрители его не видят; null — перепроверяется, содержимое убрать; false — не встало. */
  function start(win, onState) {
    stop(win);
    const job = { onState, timer: null, turn: 0, safe: false };
    jobs.set(win, job);
    check(win, job, 1);
  }

  function check(win, job, order) {
    const turn = ++job.turn;
    clearTimeout(job.timer);
    if (win.isDestroyed()) return stop(win); // у закрытого окна номера нет — помощника спрашивать не о чем
    query(win, (affinity) => {
      if (jobs.get(win) !== job || job.turn !== turn || win.isDestroyed()) return;
      if (affinity === EXCLUDED) {
        if (!job.safe) { job.safe = true; job.onState(true); }
        if (jobs.get(win) !== job) return;
        job.timer = setTimeout(() => check(win, job, 0), verifyMs);
        job.timer.unref?.();
        return;
      }
      if (order === 0) { // была и слетела (или помощник не ответил)
        job.safe = false;
        job.onState(null);
        if (jobs.get(win) === job) check(win, job, 1);
        return;
      }
      if (affinity === MONITOR_ONLY || order === 3) { stop(win); return job.onState(false); }
      if (order === 2) win.hide(); // последний порядок: защита на скрытом окне, затем показ
      win.setContentProtection(false);
      win.setContentProtection(true);
      if (order === 2) win.showInactive();
      check(win, job, order + 1);
    });
  }

  return { start, stop,
    /** Стиль окна поменялся — проверить, не дожидаясь срока. */
    verify(win) { const job = jobs.get(win); if (job) check(win, job, job.safe ? 0 : 1); } };
}

module.exports = { createShield, parseAffinity, EXCLUDED, MONITOR_ONLY };
