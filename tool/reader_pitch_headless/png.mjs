// Decodes the PNG that `Page.captureScreenshot` returns, for harnesses that assert on
// pixels (the driver in cdp_client.mjs only hands out the encoded bytes).
//
// There is exactly one copy of this on purpose. fushi/test/reader's three highlight harnesses,
// multicol_screenshot_proof.mjs and tools/browser-extension/embedded-frame-lookup.test.js each
// carry their own identical decodePng. SonarCloud's quality gate counts duplicated lines in a
// PR's new code (limit 3%), so copying the function once more turned the gate red (PR #4910,
// 4.5% on its first analysis). New pixel assertions import from here.
//
// Scope: what Chromium's screenshot encoder emits — 8-bit grayscale / RGB / RGBA,
// non-interlaced. Anything else is rejected rather than misdecoded. CRCs are not verified.

import zlib from 'node:zlib';

const CHANNELS_BY_COLOUR_TYPE = { 0: 1, 2: 3, 6: 4 };

/**
 * @param {Buffer} buffer PNG bytes.
 * @returns {{ width: number, height: number, channels: number, data: Buffer }}
 *   `data` is row-major with `channels` bytes per pixel.
 */
export function decodePng(buffer) {
  let width = 0;
  let height = 0;
  let channels = 0;
  const idat = [];
  for (let offset = 8; offset + 12 <= buffer.length;) {
    const length = buffer.readUInt32BE(offset);
    const type = buffer.toString('ascii', offset + 4, offset + 8);
    const data = buffer.subarray(offset + 8, offset + 8 + length);
    if (type === 'IHDR') {
      width = data.readUInt32BE(0);
      height = data.readUInt32BE(4);
      if (data[8] !== 8 || data[12] !== 0) {
        throw new Error(`unsupported PNG: ${data[8]}-bit, interlace ${data[12]}`);
      }
      channels = CHANNELS_BY_COLOUR_TYPE[data[9]];
      if (!channels) throw new Error(`unsupported PNG colour type ${data[9]}`);
    } else if (type === 'IDAT') {
      idat.push(data);
    } else if (type === 'IEND') {
      break;
    }
    offset += 12 + length;
  }
  if (!width || !height || !idat.length) throw new Error('not a decodable PNG');

  const raw = zlib.inflateSync(Buffer.concat(idat));
  const stride = width * channels;
  const pixels = Buffer.alloc(height * stride);
  let position = 0;
  for (let y = 0; y < height; y++) {
    const filter = raw[position++];
    const row = y * stride;
    for (let i = 0; i < stride; i++) {
      const left = i >= channels ? pixels[row + i - channels] : 0;
      const up = y > 0 ? pixels[row - stride + i] : 0;
      const upLeft = (y > 0 && i >= channels) ? pixels[row - stride + i - channels] : 0;
      let predictor;
      switch (filter) {
        case 0:
          predictor = 0;
          break;
        case 1:
          predictor = left;
          break;
        case 2:
          predictor = up;
          break;
        case 3:
          predictor = (left + up) >> 1;
          break;
        case 4: {
          const estimate = left + up - upLeft;
          const toLeft = Math.abs(estimate - left);
          const toUp = Math.abs(estimate - up);
          const toUpLeft = Math.abs(estimate - upLeft);
          predictor = (toLeft <= toUp && toLeft <= toUpLeft) ? left : (toUp <= toUpLeft ? up : upLeft);
          break;
        }
        default:
          throw new Error(`unsupported PNG row filter ${filter} on row ${y}`);
      }
      pixels[row + i] = (raw[position++] + predictor) & 0xff;
    }
  }
  return { width, height, channels, data: pixels };
}

/**
 * @returns {number[]} [r, g, b] of the pixel at (x, y); grayscale is replicated to the
 *   three channels.
 */
export function pngPixel(image, x, y) {
  const at = (y * image.width + x) * image.channels;
  const first = image.data[at];
  if (image.channels < 3) return [first, first, first];
  return [first, image.data[at + 1], image.data[at + 2]];
}
