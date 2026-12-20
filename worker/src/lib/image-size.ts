/**
 * 画像の先頭の数バイトから幅と高さを読む（PNG・GIF・JPEG・WebP）。画素は読まない。
 * 読めない形は null。送る前の大きさの確認だけに使うので、読めなくても止めない。
 */
export function imageSize(b: Uint8Array): { width: number; height: number } | null {
  const u16be = (i: number) => (b[i]! << 8) | b[i + 1]!;
  const u16le = (i: number) => b[i]! | (b[i + 1]! << 8);
  const u32be = (i: number) =>
    ((b[i]! << 24) | (b[i + 1]! << 16) | (b[i + 2]! << 8) | b[i + 3]!) >>> 0;
  const ascii = (i: number, s: string) => [...s].every((c, k) => b[i + k] === c.charCodeAt(0));

  if (b.length >= 24 && b[0] === 0x89 && ascii(1, "PNG")) {
    return { width: u32be(16), height: u32be(20) };
  }
  if (b.length >= 10 && ascii(0, "GIF8")) {
    return { width: u16le(6), height: u16le(8) };
  }
  if (b.length >= 4 && b[0] === 0xff && b[1] === 0xd8) {
    let i = 2;
    while (i + 9 < b.length) {
      if (b[i] !== 0xff) {
        i++;
        continue;
      }
      const marker = b[i + 1]!;
      if (
        marker === 0xff ||
        marker === 0x00 ||
        (marker >= 0xd0 && marker <= 0xd8) ||
        marker === 0x01
      ) {
        i += marker === 0xff ? 1 : 2;
        continue;
      }
      // SOF0-15（DHT=C4・JPG=C8・DAC=CC を除く）に高さと幅がある
      if (
        marker >= 0xc0 &&
        marker <= 0xcf &&
        marker !== 0xc4 &&
        marker !== 0xc8 &&
        marker !== 0xcc
      ) {
        return { height: u16be(i + 5), width: u16be(i + 7) };
      }
      i += 2 + u16be(i + 2);
    }
    return null;
  }
  if (b.length >= 30 && ascii(0, "RIFF") && ascii(8, "WEBP")) {
    if (ascii(12, "VP8 ")) return { width: u16le(26) & 0x3fff, height: u16le(28) & 0x3fff };
    if (ascii(12, "VP8L")) {
      return {
        width: 1 + (b[21]! | ((b[22]! & 0x3f) << 8)),
        height: 1 + ((b[22]! >> 6) | (b[23]! << 2) | ((b[24]! & 0x0f) << 10)),
      };
    }
    if (ascii(12, "VP8X")) {
      return {
        width: 1 + (b[24]! | (b[25]! << 8) | (b[26]! << 16)),
        height: 1 + (b[27]! | (b[28]! << 8) | (b[29]! << 16)),
      };
    }
  }
  return null;
}
