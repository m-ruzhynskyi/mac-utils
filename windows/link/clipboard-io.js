"use strict";
// Буфер Windows для MU Link через Electron 44 (только main process). В Electron 44 модуль `clipboard` переделан под W3C
// Clipboard API (docs/breaking-changes.md «API Changed: clipboard module rearchitected»): readText/writeText/read/write —
// Promise, а readImage/writeImage удалены. Картинка — `clipboard.write([new ClipboardItem({ "image/png": Blob })])`,
// чтение — `clipboard.read()` → `getType("image/png")`.
// До этого модуля общий буфер звал удалённые readImage/writeImage (TypeError → «clipboard-busy») и получал Promise вместо
// текста из readText (бета 1690345). Здесь — только вызовы буфера; попытки, петля и журнал — в clip.js и index.js.

const PNG = "image/png";

/** Короткая причина ошибки для журнала и ack: имя и сообщение, без стека и содержимого буфера. */
function reason(e) {
  if (e == null) return "unknown";
  const name = e.name && e.name !== "Error" ? `${e.name}: ` : "";
  return `${name}${e.message || e}`.slice(0, 200);
}

/** Есть ли у Electron новый буфер (Electron 44+). Нет — понятная ошибка в журнал, а не «буфер занят». */
function check(electron) {
  const c = electron && electron.clipboard;
  if (!c || typeof c.write !== "function" || typeof c.read !== "function" || typeof c.readText !== "function") {
    throw new Error("clipboard API недоступен (нужен main process Electron 44+)");
  }
  if (typeof electron.ClipboardItem !== "function") throw new Error("ClipboardItem недоступен (нужен Electron 44+)");
  return c;
}

/** Текст из буфера Windows; пусто — "". */
async function readText(electron) {
  const t = await check(electron).readText();
  return typeof t === "string" ? t : "";
}

async function writeText(electron, text) {
  await check(electron).writeText(String(text));
}

/**
 * Картинка из буфера как PNG (Buffer) или null. Chromium на Windows отдаёт CF_DIB/PNG как `image/png`; другой `image/*` —
 * перекодируется в PNG через nativeImage.
 */
async function readImagePng(electron) {
  const items = await check(electron).read();
  for (const item of items || []) {
    const types = item.types || [];
    const type = types.includes(PNG) ? PNG : types.find((t) => /^image\//.test(t));
    if (!type) continue;
    const blob = await item.getType(type);
    const buf = Buffer.from(await blob.arrayBuffer());
    if (!buf.length) continue;
    if (type === PNG) return buf;
    const img = electron.nativeImage.createFromBuffer(buf);
    return img.isEmpty() ? null : img.toPNG();
  }
  return null;
}

/** PNG → буфер Windows как изображение. Проверка, что это картинка, — до записи (nativeImage). */
async function writeImagePng(electron, png) {
  const c = check(electron);
  const blob = new Blob([png], { type: PNG });
  await c.write([new electron.ClipboardItem({ [PNG]: blob })]);
}

module.exports = { readText, writeText, readImagePng, writeImagePng, reason, PNG };
