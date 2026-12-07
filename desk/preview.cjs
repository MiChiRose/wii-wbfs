'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const { loadEngine, locateKey } = require('./core.cjs')('tiles');
const { online } = require('./catalog.cjs');

function rgb565(v) {
  return [((v >> 11) * 255) / 31, (((v >> 5) & 63) * 255) / 63, ((v & 31) * 255) / 31, 255];
}
function rgb5a3(v) {
  return v & 32768
    ? [(((v >> 10) & 31) * 255) / 31, (((v >> 5) & 31) * 255) / 31, ((v & 31) * 255) / 31, 255]
    : [((v >> 8) & 15) * 17, ((v >> 4) & 15) * 17, (v & 15) * 17, (((v >> 12) & 7) * 255) / 7];
}
function texture(tpl) {
  if (tpl.length < 20 || tpl.readUInt32BE() !== 0x20af30) return;
  const table = tpl.readUInt32BE(8),
    hdr = tpl.readUInt32BE(table);
  const h = tpl.readUInt16BE(hdr),
    w = tpl.readUInt16BE(hdr + 2),
    fmt = tpl.readUInt32BE(hdr + 4);
  const dims = {
    0: [8, 8],
    1: [8, 4],
    2: [8, 4],
    3: [4, 4],
    4: [4, 4],
    5: [4, 4],
    6: [4, 4],
    8: [8, 8],
    9: [8, 4],
    10: [4, 4],
    14: [8, 8],
  }[fmt];
  if (!dims || !w || !h || w * h > 1024 * 1024) return;
  const [bw, bh] = dims,
    step = fmt === 6 ? 64 : 32;
  const offset = tpl.readUInt32BE(hdr + 8),
    stride = Math.ceil(w / bw);
  if (offset + stride * Math.ceil(h / bh) * step > tpl.length) return;
  let palette;
  if ([8, 9, 10].includes(fmt)) {
    const p = tpl.readUInt32BE(table + 4),
      n = tpl.readUInt16BE(p),
      type = tpl.readUInt32BE(p + 4),
      base = tpl.readUInt32BE(p + 8);
    if (!n || n > 16384 || base + 2 * n > tpl.length) return;
    palette = Array.from({ length: n }, (_, i) => {
      const v = tpl.readUInt16BE(base + i * 2);
      return type === 2 ? rgb5a3(v) : type === 1 ? rgb565(v) : [v & 255, v & 255, v & 255, v >> 8];
    });
  }
  const out = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const base = offset + (Math.floor(y / bh) * stride + Math.floor(x / bw)) * step,
        i = (y % bh) * bw + (x % bw);
      let rgba;
      if (fmt === 6)
        rgba = [tpl[base + 2 * i + 1], tpl[base + 32 + 2 * i], tpl[base + 33 + 2 * i], tpl[base + 2 * i]];
      else if (fmt === 14) {
        const p = base + 8 * (Math.floor((y % 8) / 4) * 2 + Math.floor((x % 8) / 4));
        const a = tpl.readUInt16BE(p),
          b = tpl.readUInt16BE(p + 2),
          u = rgb565(a),
          v = rgb565(b);
        const idx = (tpl[p + 4 + (y % 4)] >> (6 - 2 * (x % 4))) & 3;
        if (idx < 2) rgba = idx ? v : u;
        else if (a <= b && idx === 3) rgba = [0, 0, 0, 0];
        else
          rgba = u.map((n, c) =>
            a <= b ? (n + v[c]) / 2 : (idx === 2 ? 2 * n + v[c] : n + 2 * v[c]) / 3,
          );
      } else {
        const v = [0, 8].includes(fmt)
          ? (tpl[base + (i >> 1)] >> (i % 2 ? 0 : 4)) & 15
          : [1, 2, 9].includes(fmt)
            ? tpl[base + i]
            : tpl.readUInt16BE(base + i * 2);
        const lum = fmt === 0 ? v * 17 : fmt === 2 ? (v & 15) * 17 : v & 255;
        rgba = palette
          ? palette[fmt === 10 ? v & 0x3fff : v]
          : fmt === 4
            ? rgb565(v)
            : fmt === 5
              ? rgb5a3(v)
              : [lum, lum, lum, fmt === 2 ? (v >> 4) * 17 : fmt === 3 ? v >> 8 : 255];
      }
      if (rgba) out.set(rgba, (y * w + x) * 4);
    }
  return { w, h, data: out.toString('base64') };
}
async function wadPreview(file, env, db, device) {
  if ((await fs.stat(file)).size > 32 * 1024 ** 2) throw Error('Превышен размер WAD.');
  let key = await locateKey(db.key, device.root, device.root);
  for (const d of db.devices)
    if (!key && d.role === 'sd' && (await online(d))) key = await locateKey(null, d.root, d.root);
  if (!key) throw Error('Для чтения баннера укажи keys.bin.');
  const { sandbox, invoke } = loadEngine(
    await fs.readFile(path.join(env.tiles, 'tile-engine.js'), 'utf8'),
  );
  const banner = await invoke('prepareWiiBanner', (await fs.readFile(file)).toString('base64'), key);
  return {
    layers: sandbox.artwork(banner).map((parts) => {
      const list = [];
      for (const p of parts) {
        try {
          const t = texture(Buffer.from(p.data, 'base64'));
          if (t) list.push({ ...t, name: p.name });
        } catch {
          /* Other texture layers can still be displayed. */
        }
      }
      // Prefer the actual wide title artwork over square background textures.
      return list
        .sort((a, b) => Number(b.w / b.h > 2) - Number(a.w / a.h > 2) || b.w * b.h - a.w * a.h)
        .slice(0, 4);
    }),
  };
}
module.exports = { wadPreview, texture };
