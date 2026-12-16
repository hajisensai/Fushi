// 阅读器「卷页」翻页：把一张页面快照（uSheet）里的纸面矩形沿圆柱卷起。
//
// 纸面 = 覆盖层里的矩形 uOrigin + [0, uSize]（小说是整个视口；漫画只是页图本身，
// 黑边不是纸、不卷，直接露出下面）。几何在「纸面局部、未镜像空间」里算：书脊在
// x = 0、被拎起的角在 x = uSize.x（从左往右读的前进翻页）。从右往左读（竖排 / RTL /
// 漫画右开）时 uMirror = 1，片元先在纸面内水平镜像再算，采样时再镜像回去——同一套
// 几何覆盖两种阅读方向。
//
// 模型：纸面在卷轴线（法向 n 指向被拎起的那一侧）之前是平的；越过轴线后绕一个半径 r
// 的圆柱卷上去，卷过半圈后以背面朝上平铺回轴线这一侧（高度 2r）。投影到屏幕上：
//   s ∈ [0, πr]   x = r·sin(s/r)          （圆柱，正面朝下半圈 / 背面朝上半圈）
//   s > πr        x = −(s − πr)           （背面平铺）
// 其中 s 是纸面上离轴线的弧长、x 是屏幕上离轴线的距离。片元按「最上层优先」取：
// 背面平铺 → 圆柱背面 → 圆柱正面 → 平铺正面 → 底图（uHasBase = 0 时透明，露出下面
// 活的 WebView）。
//
// 纸背像苹果图书那样透出镜像的正文：采样被翻起那一点的快照（qBack 本身就是镜像
// 位置），再蒙一层纸色。明暗只随圆柱表面朝向连续变化——平铺背面与圆柱顶（法向都
// 朝向读者）同一亮度，往圆柱侧面平滑变暗，纸背的暗部集中在轮廓处；
// 不画卷边描线，所以卷轴处、纸边转过圆柱处都不会出现一道「折痕」。
//
// 双页（uSpread = 1）：纸面只是外侧那一页，书脊是它靠里的边（中缝）。对面那一页
// uFacing（屏幕坐标 [l, t, r, b]）在被翻过来的纸盖住之前保持翻页前的样子（取 uSheet
// 同一位置）；纸背是翻过去后落在对面的那一页（uBackSheet），按纸面点关于书脊的镜像
// 位置采样，不再蒙纸色——纸完全落下时背面与活的正文逐像素相同，撤掉覆盖层不闪。
//
// 拎起的角 uCorner 当前在 uPoint：轴线是两点连线的「卷曲中垂线」——取
// a = (|C − F| − πr)/2，使角点刚好落在 F（r 随拖动距离收缩，避免起手时角点跳动）。
#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

// 覆盖层（视口）尺寸。
uniform vec2 uView;
// 纸面矩形左上角（屏幕坐标）与尺寸。
uniform vec2 uOrigin;
uniform vec2 uSize;
uniform vec2 uCorner;
uniform vec2 uPoint;
uniform float uRadius;
uniform float uMirror;
uniform float uHasBase;
// 纸背：rgb = 纸色（0..1），a = 蒙在镜像正文上的纸色比例（0 = 正文原样透出）。
uniform vec4 uBack;
// 双页：1 = 纸面是外侧页、uFacing 是对面页、纸背取 uBackSheet。
uniform float uSpread;
uniform vec4 uFacing;
uniform sampler2D uSheet;
uniform sampler2D uBase;
uniform sampler2D uBackSheet;

out vec4 fragColor;

const float PI = 3.14159265;

// 越出纸面多远（0 = 在纸面内）。阴影按它衰减。
float outside(vec2 q) {
  vec2 lo = max(-q, vec2(0.0));
  vec2 hi = max(q - uSize, vec2(0.0));
  return max(max(lo.x, lo.y), max(hi.x, hi.y));
}

// 纸面局部坐标 → 快照纹理坐标。
vec2 sheetUv(vec2 q) {
  vec2 c = clamp(q, vec2(0.0), uSize);
  if (uMirror > 0.5) {
    c.x = uSize.x - c.x;
  }
  return clamp((uOrigin + c) / uView, vec2(0.0), vec2(1.0));
}

vec3 sheetAt(vec2 q) {
  return texture(uSheet, sheetUv(q)).rgb;
}

// 纸背：单页时镜像正文蒙一层纸色；双页时是翻过去后落在对面的那一页——纸面点 q
// 关于书脊（未镜像空间 x = 0）的镜像点 (-q.x, q.y) 落在对面页上，按它的屏幕位置取
// uBackSheet。再乘表面明暗。
vec4 backAt(vec2 q, float shade) {
  if (uSpread > 0.5) {
    float x = uMirror > 0.5 ? uSize.x + q.x : -q.x;
    vec2 screen = uOrigin + vec2(x, q.y);
    vec3 page = texture(uBackSheet, clamp(screen / uView, vec2(0.0), vec2(1.0))).rgb;
    return vec4(page * shade, 1.0);
  }
  vec3 ink = mix(sheetAt(q), uBack.rgb, uBack.a);
  return vec4(ink * shade, 1.0);
}

// 卷边阴影只落在实际有纸的区域。沿法线求纸边可卷起的弧长，
// 短弧的投影尚未达到整根圆柱的半径，阴影也要跟着纸边收回。
float castShade(vec2 p, vec2 n, float d, float r) {
  if (d <= 0.0 || d >= 1.45 * r) return 0.0;
  vec2 edge = mix(p, uSize - p, step(vec2(0.0), n));
  vec2 reach = edge / max(abs(n), vec2(0.00001));
  float arc = clamp((d + min(reach.x, reach.y)) / r, 0.0, PI * 0.5);
  float gap = max(0.0, d - r * sin(arc));
  float penumbra = r * (0.27 + 0.18 * n.y * n.y);
  float density = 1.0 - smoothstep(0.0, penumbra, gap);
  return 0.16 * density * smoothstep(0.0, 0.8, arc);
}

vec4 under(vec2 frag, float shadow) {
  // 双页：对面那一页还没被翻过来的纸盖住，保持翻页前的样子（带卷起的纸投下的阴影）。
  if (uSpread > 0.5 && frag.x >= uFacing.x && frag.x <= uFacing.z &&
      frag.y >= uFacing.y && frag.y <= uFacing.w) {
    vec4 f = texture(uSheet, clamp(frag / uView, vec2(0.0), vec2(1.0)));
    return vec4(f.rgb * (1.0 - shadow), 1.0);
  }
  if (uHasBase > 0.5) {
    vec4 b = texture(uBase, clamp(frag / uView, vec2(0.0), vec2(1.0)));
    return vec4(b.rgb * (1.0 - shadow), 1.0);
  }
  // 预乘输出：纯黑 × 阴影浓度，叠在活的 WebView 上。
  return vec4(0.0, 0.0, 0.0, shadow);
}

vec4 renderCurl(vec2 frag) {
  vec2 p = frag - uOrigin;
  if (uMirror > 0.5) {
    p.x = uSize.x - p.x;
  }
  vec2 v = uCorner - uPoint;
  float len = length(v);
  if (len < 0.5) {
    return outside(p) > 0.0 ? under(frag, 0.0) : vec4(sheetAt(p), 1.0);
  }
  vec2 n = v / len;
  float r = max(0.5, min(uRadius, len / PI));
  float a = (len - PI * r) * 0.5;
  vec2 axisPoint = uPoint + n * a;
  float d = dot(p - axisPoint, n);
  if (d <= r) {
    float k = max(0.0, d / r);
    float arc = d <= 0.0 ? d : r * asin(min(k, 1.0));
    vec2 reverse = p + n * (PI * r - d - arc);
    float margin = outside(reverse);
    if (margin <= 0.0) {
      // 纸背保持哑光，只有最靠近轮廓的窄带变暗。
      float k2 = k * k;
      return backAt(reverse, 1.0 - 0.04 * k2 * k2 * k2);
    }
    vec2 front = p + n * (arc - d);
    if (outside(front) <= 0.0) {
      // 背页在正面的接触阴影沿弧面逐渐收窄。
      float tilt = n.x * n.x;
      float width = max(0.5, 0.4 * r * tilt * sqrt(max(0.0, 1.0 - k * k)));
      float contact = 1.0 - smoothstep(0.0, width, margin);
      float shade = tilt * (0.15 * contact + 0.018 * k * k);
      return vec4(sheetAt(front) * (1.0 - shade), 1.0);
    }
  }
  return under(frag, castShade(p, n, d, r));
}

void main() {
  fragColor = renderCurl(FlutterFragCoord().xy);
}
