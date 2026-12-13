import { decompressLz77, detectLz77 } from "./build/vendor/x-channel-manager-wii-main/src/lib/lz77";
import { parseImd5 } from "./build/vendor/x-channel-manager-wii-main/src/lib/wad/imd5";
import { buildModernProductionChannelWad } from "./build/vendor/x-channel-manager-wii-main/src/lib/wad/modern-generator";
import { parseU8Archive, patchOpeningBnrImetTitles, validateOpeningBnr } from "./build/vendor/x-channel-manager-wii-main/src/lib/opening-bnr";
import { verifySerializedWadContentHashes } from "./build/vendor/x-channel-manager-wii-main/src/lib/wad/import-verifier";

declare const nativeDigest: (algorithm: string, encoded: string) => string;
declare const tileFinished: (encoded: string, error: string) => void;
const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

function encode(bytes: Uint8Array): string {
  const lines: string[] = [];
  let line = "";
  for (let p = 0; p < bytes.length; p += 3) {
    const n = (bytes[p] << 16) | ((bytes[p + 1] ?? 0) << 8) | (bytes[p + 2] ?? 0);
    line += alphabet[n >>> 18] + alphabet[(n >>> 12) & 63] +
      (p + 1 < bytes.length ? alphabet[(n >>> 6) & 63] : "=") +
      (p + 2 < bytes.length ? alphabet[n & 63] : "=");
    if (line.length >= 8192) { lines.push(line); line = ""; }
  }
  lines.push(line);
  return lines.join("");
}

function decode(input: string): Uint8Array {
  if (input.length % 4 !== 0) throw new Error("Invalid Base64 size");
  const result = new Uint8Array(input.length / 4 * 3 - (input.endsWith("==") ? 2 : input.endsWith("=") ? 1 : 0));
  for (let p = 0, out = 0; p < input.length; p += 4) {
    const first = alphabet.indexOf(input[p]);
    const second = alphabet.indexOf(input[p + 1]);
    const third = input[p + 2] === "=" ? 0 : alphabet.indexOf(input[p + 2]);
    const fourth = input[p + 3] === "=" ? 0 : alphabet.indexOf(input[p + 3]);
    if (Math.min(first, second, third, fourth) < 0) throw new Error("Invalid Base64 character");
    const n = (first << 18) | (second << 12) | (third << 6) | fourth;
    result[out++] = n >>> 16;
    if (out < result.length) result[out++] = (n >>> 8) & 255;
    if (out < result.length) result[out++] = n & 255;
  }
  return result;
}

Object.defineProperty(globalThis, "crypto", {
  value: { subtle: { digest: async (algorithm: string, buffer: ArrayBuffer) => {
    const digest = nativeDigest(algorithm, encode(new Uint8Array(buffer)));
    if (!digest) throw new Error("Could not hash Wii channel data");
    return decode(digest).buffer;
  } } }
});

async function buildTile(gameId: string, channelId: string, title: string, encodedBanner: string,
                         base: string, forwarder: string, key: string, storage: string): Promise<string> {
  const cfgDevice = storage === "cfg-sd" ? "sdhc" : storage === "cfg-usb" ? "usb" : undefined;
  if (!cfgDevice && storage !== "sd" && storage !== "usb") {
    throw new Error("Выбери SD-карту или USB-флешку для запуска плитки.");
  }
  const openingBnr = decode(encodedBanner);
  if (!validateOpeningBnr(openingBnr).valid) {
    throw new Error("Баннер не прошёл проверку формата.");
  }
  const result = await buildModernProductionChannelWad({
    gameId, channelId, discTitle: title, channelTitle: title, openingBnr,
    modernBaseWad: decode(base), cfgDevice, gxSdForwarderDol: decode(forwarder), commonKey: decode(key)
  });
  if (!Object.values(result.checks).every(Boolean) || !result.forwarder.dolValid ||
      result.forwarder.appPathMarkerCount === 0 || result.forwarder.sdModeMarkerCount !== (storage === "sd" ? 1 : 0)) {
    throw new Error("WAD не прошёл проверку содержимого.");
  }
  if (cfgDevice) {
    const bytes = result.patchedForwarderDol;
    const { configPlaceholderOffset, discPlaceholderOffset, dolLengthChanged } = result.forwarder;
    const matches = (at: number, s: string) => [...s].every((c, i) => bytes[at + i] === c.charCodeAt(0));
    if (dolLengthChanged || !matches(discPlaceholderOffset, gameId) ||
        !matches(configPlaceholderOffset, "CFGCNF0000000device=" + cfgDevice + " partition=FAT1 intro=0\0")) {
      throw new Error("Ошибка проверки параметров прямого запуска CFG.");
    }
  }
  return encode(result.wad);
}

Object.assign(globalThis, {
  artwork(banner: string) {
    const data = validateOpeningBnr(decode(banner));
    if (!data.valid) throw Error("Повреждён баннер WAD.");
    return [data.components.iconBin, data.components.bannerBin].map(component => {
      if (!component) return [];
      const bytes = component.bytes;
      const payload = bytes[0] === 0x49 && bytes[1] === 0x4d ? parseImd5(bytes).payload : bytes;
      const raw = detectLz77(payload) ? decompressLz77(payload) : payload;
      return parseU8Archive(raw).filter(f => f.path.toLowerCase().endsWith(".tpl"))
        .map(f => ({ name: f.path, data: encode(f.bytes) }));
    });
  },
  prepareWiiBanner(wad: string, key: string): void {
    void verifySerializedWadContentHashes(decode(wad), { commonKeys: { 0: decode(key) }, includePlaintext: true })
      .then((result) => {
        const banner = result.contents.find((content) => content.index === 0)?.plaintext;
        if (!result.pass || !banner || !validateOpeningBnr(banner).valid) {
          throw new Error("Не удалось проверить стандартный баннер для меню Wii.");
        }
        tileFinished(encode(banner), "");
      })
      .catch((error: unknown) => tileFinished("", error instanceof Error ? error.message : "Ошибка чтения стандартного баннера."));
  },
  makeWiiTile(gameId: string, channelId: string, title: string, banner: string, base: string, forwarder: string, key: string, storage: string): void {
    void buildTile(gameId, channelId, title, banner, base, forwarder, key, storage)
      .then((wad) => tileFinished(wad, ""))
      .catch((error: unknown) => tileFinished("", error instanceof Error ? error.message : "Ошибка сборки WAD."));
  },
  checkWiiBanner(banner: string, title: string): boolean {
    try {
      const source = decode(banner);
      return validateOpeningBnr(source).valid && validateOpeningBnr(patchOpeningBnrImetTitles(source, title).bytes).valid;
    } catch {
      return false;
    }
  }
});
