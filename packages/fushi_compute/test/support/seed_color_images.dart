/// 取种子色测试向量的输入图生成器：tool 侧（native/fushi_compute/tool/gen_seed_color_vectors.dart，
/// 生成 fixtures/seed_color_vectors.json）与绑定测试（image_seed_colors_test.dart）共用。
/// Rust 单测里有逐行对应的同一份（seed_color::tests::gen_image）；改这里必须同步改那边并重生成向量。
library;

import 'dart:typed_data';

/// xorshift32：两种语言都能逐位复现的输入发生器（与取色算法无关）。
class SeedColorImageRng {
  SeedColorImageRng(int seed) : _x = seed == 0 ? 0x9E3779B9 : seed & 0xFFFFFFFF;

  int _x;

  int next() {
    int x = _x;
    x ^= (x << 13) & 0xFFFFFFFF;
    x ^= x >> 17;
    x ^= (x << 5) & 0xFFFFFFFF;
    _x = x & 0xFFFFFFFF;
    return _x;
  }

  int below(int n) => next() % n;
}

int _clamp255(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

int _jitter(SeedColorImageRng rng, int v, int amount) {
  if (amount == 0) return v;
  return _clamp255(v + rng.below(2 * amount + 1) - amount);
}

/// 生成 [w]×[h] 的非预乘 RGBA8888。[kind]：
/// 0 纯色；1 全随机噪声；2 调色板（p0 种颜色，逐通道抖动 ±p1）；3 渐变（蓝通道 p0 + 抖动 p1）；
/// 4 色块（底色 + p0 个矩形，抖动 ±p1）；5 灰阶（p0 档灰，抖动 ±p1）；
/// 6 透明底图标（透明区填随机 RGB，圆形主体 + 圆环，抖动 ±p1，p0 = 边缘半透明带宽度）；
/// 7 调色板 + 逐像素随机 alpha（p0 种颜色，抖动 ±p1）。
Uint8List genSeedColorImage(int kind, int w, int h, int seed, int p0, int p1) {
  final SeedColorImageRng rng = SeedColorImageRng(seed);
  final Uint8List out = Uint8List(w * h * 4);
  void put(int i, int r, int g, int b, int a) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = a;
  }

  switch (kind) {
    case 0:
      final int c = rng.next();
      for (int i = 0; i < w * h; i++) {
        put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 255);
      }
    case 1:
      for (int i = 0; i < w * h; i++) {
        final int c = rng.next();
        put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 255);
      }
    case 2:
    case 7:
      final List<int> palette = <int>[
        for (int k = 0; k < p0; k++) rng.next() & 0xFFFFFF,
      ];
      for (int i = 0; i < w * h; i++) {
        final int c = palette[rng.below(p0)];
        final int r = _jitter(rng, (c >> 16) & 255, p1);
        final int g = _jitter(rng, (c >> 8) & 255, p1);
        final int b = _jitter(rng, c & 255, p1);
        final int a = kind == 7 ? rng.below(256) : 255;
        put(i, r, g, b, a);
      }
    case 3:
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final int r = w > 1 ? x * 255 ~/ (w - 1) : 0;
          final int g = h > 1 ? y * 255 ~/ (h - 1) : 0;
          final int b = _jitter(rng, p0, p1);
          put(y * w + x, r, g, b, 255);
        }
      }
    case 4:
      final int bg = rng.next() & 0xFFFFFF;
      final Uint32List canvas = Uint32List(w * h)..fillRange(0, w * h, bg);
      for (int k = 0; k < p0; k++) {
        final int c = rng.next() & 0xFFFFFF;
        final int x0 = rng.below(w);
        final int y0 = rng.below(h);
        final int x1 = x0 + 1 + rng.below(w - x0);
        final int y1 = y0 + 1 + rng.below(h - y0);
        for (int y = y0; y < y1; y++) {
          for (int x = x0; x < x1; x++) {
            canvas[y * w + x] = c;
          }
        }
      }
      for (int i = 0; i < w * h; i++) {
        final int c = canvas[i];
        final int r = _jitter(rng, (c >> 16) & 255, p1);
        final int g = _jitter(rng, (c >> 8) & 255, p1);
        final int b = _jitter(rng, c & 255, p1);
        put(i, r, g, b, 255);
      }
    case 5:
      final List<int> levels = <int>[
        for (int k = 0; k < p0; k++) rng.below(256),
      ];
      for (int i = 0; i < w * h; i++) {
        final int v = _jitter(rng, levels[rng.below(p0)], p1);
        put(i, v, v, v, 255);
      }
    case 6:
      final int body = rng.next() & 0xFFFFFF;
      final int ring = rng.next() & 0xFFFFFF;
      final int cx2 = w; // 圆心 ×2，避免半像素
      final int cy2 = h;
      final int rad2 = (w < h ? w : h); // 直径
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final int dx = 2 * x + 1 - cx2;
          final int dy = 2 * y + 1 - cy2;
          final int d2 = dx * dx + dy * dy; // (2·距离)²
          final int outer = rad2 * rad2;
          final int inner = (rad2 * 3 ~/ 4) * (rad2 * 3 ~/ 4);
          final int edge = (rad2 + 2 * p0) * (rad2 + 2 * p0);
          final int i = y * w + x;
          if (d2 <= inner) {
            put(
              i,
              _jitter(rng, (body >> 16) & 255, p1),
              _jitter(rng, (body >> 8) & 255, p1),
              _jitter(rng, body & 255, p1),
              255,
            );
          } else if (d2 <= outer) {
            put(
              i,
              _jitter(rng, (ring >> 16) & 255, p1),
              _jitter(rng, (ring >> 8) & 255, p1),
              _jitter(rng, ring & 255, p1),
              255,
            );
          } else if (d2 <= edge) {
            put(
              i,
              (ring >> 16) & 255,
              (ring >> 8) & 255,
              ring & 255,
              rng.below(256),
            );
          } else {
            final int c = rng.next();
            put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 0);
          }
        }
      }
    default:
      throw ArgumentError('unknown kind $kind');
  }
  return out;
}

/// 全透明图：所有像素 alpha 都低于取色门槛 128（没有可用像素）。
Uint8List allTransparentImage(int w, int h) {
  final Uint8List out = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    out[i * 4] = 255;
    out[i * 4 + 3] = i % 128;
  }
  return out;
}
