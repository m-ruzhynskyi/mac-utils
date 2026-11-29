"use strict";
// Журнал Share (mu-link.log) с ротацией: больше 1 МБ — старый становится mu-link.old.log (прежний old удаляется), новый пустой.
// Строки — только шаги и числа. Ошибки записи журнала глотаются: журнал не должен ронять Share.
const fs = require("fs");
const path = require("path");

const MAX_BYTES = 1024 * 1024;

/** Имя старого журнала: mu-link.log → mu-link.old.log. */
const oldName = (file) => path.join(path.dirname(file), `${path.basename(file, path.extname(file))}.old${path.extname(file)}`);

/** Дописать строку; перед записью — ротация, если файл уже больше max. */
function appendLine(file, line, { max = MAX_BYTES, io = fs, now = () => new Date() } = {}) {
  try {
    let size = 0;
    try { size = io.statSync(file).size; } catch (_) {}
    if (size >= max) { try { io.rmSync(oldName(file), { force: true }); } catch (_) {} io.renameSync(file, oldName(file)); }
  } catch (_) {}
  try { io.appendFileSync(file, `${now().toISOString()} ${line}\n`); } catch (_) {}
}

module.exports = { appendLine, oldName, MAX_BYTES };
