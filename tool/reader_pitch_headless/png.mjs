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

// Per row-filter type (PNG spec). left / up / upLeft are the reconstructed bytes to the left,
// above and above-left; out of range counts as 0.
const PREDICTOR = [
  () => 0,
  (left) => left,
  (left, up) => up,
  (left, up) => (left + up) >> 1,
  paeth,
];

// The candidate nearest to left + up − upLeft; ties go left, then up, then upLeft.
function paeth(left, up, upLeft) {
  const estimate = left + up - upLeft;
  const candidates = [left, up, upLeft];
  const distances = candidates.map((candidate) => Math.abs(estimate - candidate));
  return candidates[distances.indexOf(Math.min(...distances))];
}

/**
 * @param {Buffer} buffer PNG bytes.
 * @returns {{ width: number, height: number, channels: number, data: Buffer }}
 *   `data` is row-major with `channels` bytes per pixel.
 */
export function decodePng(buffer) {
  const { width, height, channels, idat } = readImage(buffer);
  return {
    width,
    height,
    channels,
    data: unfilter(zlib.inflateSync(Buffer.concat(idat)), width, height, channels),
  };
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

// Reads IHDR and the IDAT chunks only: the other chunks in a screenshot (gAMA, pHYs, tEXt, ...)
// carry no pixels. After the signature each chunk is length 4 + type 4 + data + CRC 4.
function readImage(buffer) {
  let header = null;
  const idat = [];
  for (let offset = 8; offset + 12 <= buffer.length;) {
    const length = buffer.readUInt32BE(offset);
    const type = buffer.toString('ascii', offset + 4, offset + 8);
    const data = buffer.subarray(offset + 8, offset + 8 + length);
    if (type === 'IHDR') header = data;
    else if (type === 'IDAT') idat.push(data);
    else if (type === 'IEND') break;
    offset += 12 + length;
  }
  if (!header || !idat.length) throw new Error('not a decodable PNG');
  if (header[8] !== 8 || header[12] !== 0) {
    throw new Error(`unsupported PNG: ${header[8]}-bit, interlace ${header[12]}`);
  }
  const channels = CHANNELS_BY_COLOUR_TYPE[header[9]];
  if (!channels) throw new Error(`unsupported PNG colour type ${header[9]}`);
  return { width: header.readUInt32BE(0), height: header.readUInt32BE(4), channels, idat };
}

function predictorFor(filter, row) {
  const predictor = PREDICTOR[filter];
  if (!predictor) throw new Error(`unsupported PNG row filter ${filter} on row ${row}`);
  return predictor;
}

// The inflated stream is per row "filter type (1 byte) + filtered bytes"; reconstruct in place.
function unfilter(raw, width, height, channels) {
  const stride = width * channels;
  const pixels = Buffer.alloc(height * stride);
  let position = 0;
  for (let y = 0; y < height; y++) {
    const filter = raw[position++];
    position = unfilterRow(raw, position, pixels, y, stride, channels, predictorFor(filter, y));
  }
  return pixels;
}

// Reconstructs row `row`; returns where the next row starts in `raw`.
function unfilterRow(raw, position, pixels, row, stride, channels, predictor) {
  const upRow = (row - 1) * stride;
  for (let i = 0; i < stride; i++) {
    const left = i >= channels ? pixels[row * stride + i - channels] : 0;
    const up = upRow >= 0 ? pixels[upRow + i] : 0;
    const upLeft = upRow >= 0 && i >= channels ? pixels[upRow + i - channels] : 0;
    pixels[row * stride + i] = (raw[position++] + predictor(left, up, upLeft)) & 0xff;
  }
  return position;
}
