'use strict';

const { createHash } = require('node:crypto');

// The layout and offsets below apply only to the pinned UNEO archive. Preserve
// the IMET sizes, animation, audio and texture headers of the working channel.
function loadTemplate(bytes) {
  const digest = createHash('sha256').update(bytes.subarray(1600)).digest('hex');
  if (digest !== 'e0d13554b7ffac4d4abe53a336875043376a9726bc05f66853f3bccba7eb9158') return null;
  function unpack(offset, size) {
    const output = Buffer.alloc(size);
    let read = offset + 40, written = 0;
    while (written < size) {
      const flags = bytes[read++];
      for (let bit = 7; bit >= 0 && written < size; bit--) {
        if (flags & (1 << bit)) {
          const pair = bytes.readUInt16BE(read);
          read += 2;
          const distance = (pair & 4095) + 1;
          for (let i = 0; i < 3 + (pair >> 12); i++, written++) output[written] = output[written - distance];
        } else output[written++] = bytes[read++];
      }
    }
    return output;
  }
  return { prefix: bytes.subarray(0, 1728), sound: bytes.subarray(467056), icon: unpack(439184, 61888), banner: unpack(1728, 1445824) };
}

function wrap(raw) {
  const stream = Buffer.alloc(12 + raw.length + Math.ceil(raw.length / 8));
  stream.write('LZ77');
  stream[4] = 16;
  stream.writeUIntLE(raw.length, 5, 3);
  let pos = 0, out = 8;
  const last = new Int32Array(65536).fill(-4097);
  while (pos < raw.length) {
    const flags = out++;
    for (let bit = 7; bit >= 0 && pos < raw.length; bit--) {
      let length = 0, distance = 0;
      if (pos + 2 < raw.length) {
        const key = ((raw[pos] * 251 + raw[pos + 1]) * 251 + raw[pos + 2]) & 65535;
        const match = last[key];
        last[key] = pos;
        distance = pos - match;
        if (distance <= 4096) {
          while (length < 18 && pos + length < raw.length && raw[match + length] === raw[pos + length]) length++;
        }
      }
      if (length >= 3) {
        stream[flags] |= 1 << bit;
        stream.writeUInt16BE(((length - 3) << 12) | (distance - 1), out);
        out += 2;
        pos += length;
      } else stream[out++] = raw[pos++];
    }
  }
  const packed = stream.subarray(0, Math.ceil(out / 4) * 4);
  const header = Buffer.alloc(32);
  header.write('IMD5');
  header.writeUInt32BE(packed.length, 4);
  createHash('md5').update(packed).digest().copy(header, 16);
  return Buffer.concat([header, packed]);
}

function discArt(disc) {
  if (disc.length < 32 + 96 * 32 * 2 || !['BNR1', 'BNR2'].includes(disc.toString('latin1', 0, 4))) return null;
  const pixels = Buffer.alloc(96 * 32 * 3);
  const sums = [0, 0, 0];
  for (let y = 0; y < 32; y++) for (let x = 0; x < 96; x++) {
    const tile = (y >> 2) * 24 + (x >> 2);
    const value = disc.readUInt16BE(32 + 2 * (tile * 16 + (y % 4) * 4 + x % 4));
    const alpha = (value >> 12) & 7;
    for (let c = 0; c < 3; c++) {
      const color = value & 0x8000 ? (((value >> (10 - c * 5)) & 31) * 255 / 31)
        : ((((value >> (8 - c * 4)) & 15) * 17 * alpha + 20 * (7 - alpha)) / 7);
      const channel = Math.floor(color);
      pixels[(y * 96 + x) * 3 + c] = channel;
      sums[c] += channel;
    }
  }
  return { pixels, dark: sums.map(sum => Math.floor(sum / (96 * 32 * 4)) + 10) };
}

function paint(raw, offset, width, height, art, frame) {
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const tile = (y >> 2) * Math.ceil(width / 4) + (x >> 2);
    const p = offset + tile * 64 + ((y % 4) * 4 + x % 4) * 2;
    raw[p] = 255;
    const inside = frame && x >= frame.x && x < frame.x + frame.w && y >= frame.y && y < frame.y + frame.h;
    const rgb = [...art.dark];
    if (inside) {
      const sx = Math.max(0, Math.min(95 * 256, Math.floor((2 * (x - frame.x) + 1) * 96 * 128 / frame.w) - 128));
      const sy = Math.max(0, Math.min(31 * 256, Math.floor((2 * (y - frame.y) + 1) * 32 * 128 / frame.h) - 128));
      for (let c = 0; c < 3; c++) {
        function row(j) {
          const left = sx >> 8, right = Math.min(95, left + 1);
          return (art.pixels[(j * 96 + left) * 3 + c] * (256 - sx % 256) + art.pixels[(j * 96 + right) * 3 + c] * (sx % 256)) >> 8;
        }
        rgb[c] = (row(sy >> 8) * (256 - sy % 256) + row(Math.min(31, (sy >> 8) + 1)) * (sy % 256)) >> 8;
      }
    }
    raw[p + 1] = rgb[0]; raw[p + 32] = rgb[1]; raw[p + 33] = rgb[2];
  }
}

function personalize(template, disc) {
  const art = discArt(disc);
  if (!template || !art) return null;
  const icon = Buffer.from(template.icon), banner = Buffer.from(template.banner);
  paint(icon, 1280, 120, 90, art, { x: 0, y: 25, w: 120, h: 40 });
  icon.fill(0, 45504, 61888);
  paint(banner, 4992, 512, 512, art);
  banner.fill(0, 1053952, 1069440);
  paint(banner, 1069504, 588, 159, art, { x: 55, y: 0, w: 477, h: 159 });
  const prefix = Buffer.from(template.prefix), chunks = [prefix];
  let end = prefix.length, node = 2;
  for (const bytes of [wrap(banner), wrap(icon), template.sound]) {
    const padding = (16 - end % 16) % 16;
    chunks.push(Buffer.alloc(padding), bytes);
    const field = 1600 + 32 + (node++) * 12 + 4;
    prefix.writeUInt32BE(end + padding - 1600, field);
    prefix.writeUInt32BE(bytes.length, field + 4);
    end += padding + bytes.length;
  }
  return Buffer.concat(chunks);
}
module.exports = { loadTemplate, personalize, discArt };
