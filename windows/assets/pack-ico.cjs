"use strict";
// Собрать icon.ico из PNG: до 64 px — 32-битный BMP с альфой (его понимают все, включая NSIS и старый Проводник),
// 256 px — PNG внутри ICO (Windows Vista+). Запуск: make-icons.sh. В установщик не входит.
// node pack-ico.cjs out.ico 16.png 24.png 32.png 48.png 64.png 256.png
const fs = require("fs");
const zlib = require("zlib");

/** PNG (8 бит, RGBA, без чересстрочности — так пишет rsvg-convert) → { w, h, rgba }. */
function decodePng(buf) {
  if (!buf.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]))) throw new Error("не PNG");
  let pos = 8, w = 0, h = 0;
  const idat = [];
  while (pos < buf.length) {
    const len = buf.readUInt32BE(pos), type = buf.toString("latin1", pos + 4, pos + 8), data = buf.subarray(pos + 8, pos + 8 + len);
    if (type === "IHDR") {
      w = data.readUInt32BE(0); h = data.readUInt32BE(4);
      if (data[8] !== 8 || data[9] !== 6 || data[12] !== 0) throw new Error("нужен 8-битный RGBA без чересстрочности");
    } else if (type === "IDAT") idat.push(data);
    pos += 12 + len;
  }
  const raw = zlib.inflateSync(Buffer.concat(idat)), stride = w * 4, out = Buffer.alloc(stride * h);
  for (let y = 0; y < h; y++) {
    const f = raw[y * (stride + 1)], line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? out[y * stride + x - 4] : 0, b = y ? out[(y - 1) * stride + x] : 0, c = x >= 4 && y ? out[(y - 1) * stride + x - 4] : 0;
      let v = line[x];
      if (f === 1) v += a; else if (f === 2) v += b; else if (f === 3) v += (a + b) >> 1;
      else if (f === 4) { const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c; }
      out[y * stride + x] = v & 255;
    }
  }
  return { w, h, rgba: out };
}

/** RGBA → DIB для ICO: BITMAPINFOHEADER (высота ×2), строки снизу вверх BGRA, пустая маска AND. */
function dib({ w, h, rgba }) {
  const hdr = Buffer.alloc(40);
  hdr.writeUInt32LE(40, 0); hdr.writeInt32LE(w, 4); hdr.writeInt32LE(h * 2, 8); hdr.writeUInt16LE(1, 12); hdr.writeUInt16LE(32, 14);
  hdr.writeUInt32LE(w * h * 4, 20);
  const px = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const s = (y * w + x) * 4, d = ((h - 1 - y) * w + x) * 4;
    px[d] = rgba[s + 2]; px[d + 1] = rgba[s + 1]; px[d + 2] = rgba[s]; px[d + 3] = rgba[s + 3];
  }
  const mask = Buffer.alloc((((w + 31) >> 5) << 2) * h);
  return Buffer.concat([hdr, px, mask]);
}

const [out, ...files] = process.argv.slice(2);
const images = files.map((f) => { const png = fs.readFileSync(f); const img = decodePng(png); return { size: img.w, data: img.w >= 256 ? png : dib(img) }; });
const head = Buffer.alloc(6); head.writeUInt16LE(0, 0); head.writeUInt16LE(1, 2); head.writeUInt16LE(images.length, 4);
let offset = 6 + 16 * images.length;
const dir = images.map(({ size, data }) => {
  const e = Buffer.alloc(16);
  e.writeUInt8(size >= 256 ? 0 : size, 0); e.writeUInt8(size >= 256 ? 0 : size, 1); // 0 = 256
  e.writeUInt16LE(1, 4); e.writeUInt16LE(32, 6); e.writeUInt32LE(data.length, 8); e.writeUInt32LE(offset, 12);
  offset += data.length;
  return e;
});
fs.writeFileSync(out, Buffer.concat([head, ...dir, ...images.map((i) => i.data)]));
console.log(`${out}: ${images.map((i) => `${i.size}${i.size >= 256 ? " png" : ""}`).join(", ")} px`);
