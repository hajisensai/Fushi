#version 460 core

// 绘光的光场（folia `lumiere/light/lightFieldShader.ts` 的片元着色器逐行移植）：多束体积光 × 烟雾密度
// （丁达尔）、焦散、干涉条纹、烟雾底色、光源眩光，最后按最大通道做保持色相的压缩。
// 输出是预乘颜色、alpha = 三通道最大值（普通混合下近似 screen），画进透明的图形组离屏也成立。
//
// 与 folia 的不同只在坐标：folia 的网格顶点直接给场景坐标；这里在离屏图的像素上画一整块矩形，
// 用 uInvA / uInvB（运镜的逆变换，已含物理像素 → 逻辑像素）把像素换回场景坐标。
// 数组下标在 Flutter 的运行时着色器里不好用，六束光按分量展开。

#include <flutter/runtime_effect.glsl>

uniform vec4 uInvA;     // 像素 → 场景坐标：x = a·fx + b·fy + e，y = c·fx + d·fy + f（a, b, c, d）
uniform vec2 uInvB;     // (e, f)
uniform vec4 uFrame;    // width, height, time, beamCount
uniform vec4 uFogA;     // density, tyndallBase, scale, warp
uniform vec4 uFogB;     // driftX, driftY, ambient, octaves
uniform vec4 uFogColor;   // rgb, 0
uniform vec4 uGlare;    // x, y, radius, intensity
uniform vec4 uGlareB;   // streak, 0, 0, 0
uniform vec4 uGlareColor; // rgb, 0
uniform vec4 uCaustic;      // scale, speed, inBeam, enabled
uniform vec4 uCausticFloor; // cx, cy, rx, ry
uniform vec4 uCausticB;     // 池底亮度
uniform vec4 uWave;         // mode, frequency, speed, strength
uniform vec4 uWaveB;        // cx, cy, radius, separation
uniform vec4 uShield;       // cx, cy, rx, ry
uniform vec4 uShieldB;      // x：文字区里条纹压暗多少

// 每束光六组：A ox, oy, dx, dy；B halfWidth, tanSpread, softness, length；
// C intensity, streaks, streakFreq, streakPhase；D r, g, b, core；E 窗影 pattern, freq, duty, phase；F 色散, 射程。
uniform vec4 uA0;
uniform vec4 uB0;
uniform vec4 uC0;
uniform vec4 uD0;
uniform vec4 uE0;
uniform vec4 uF0;
uniform vec4 uA1;
uniform vec4 uB1;
uniform vec4 uC1;
uniform vec4 uD1;
uniform vec4 uE1;
uniform vec4 uF1;
uniform vec4 uA2;
uniform vec4 uB2;
uniform vec4 uC2;
uniform vec4 uD2;
uniform vec4 uE2;
uniform vec4 uF2;
uniform vec4 uA3;
uniform vec4 uB3;
uniform vec4 uC3;
uniform vec4 uD3;
uniform vec4 uE3;
uniform vec4 uF3;
uniform vec4 uA4;
uniform vec4 uB4;
uniform vec4 uC4;
uniform vec4 uD4;
uniform vec4 uE4;
uniform vec4 uF4;
uniform vec4 uA5;
uniform vec4 uB5;
uniform vec4 uC5;
uniform vec4 uD5;
uniform vec4 uE5;
uniform vec4 uF5;

out vec4 fragColor;

float hash11(float x) {
  float p = fract(x * 0.1031);
  p *= p + 33.33;
  p *= p + p;
  return fract(p);
}

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

float valueNoise1(float x) {
  float i = floor(x);
  float f = x - i;
  float u = f * f * (3.0 - 2.0 * f);
  return mix(hash11(i), hash11(i + 1.0), u);
}

float valueNoise2(vec2 p) {
  vec2 i = floor(p);
  vec2 f = p - i;
  vec2 u = f * f * (3.0 - 2.0 * f);
  float a = hash12(i);
  float b = hash12(i + vec2(1.0, 0.0));
  float c = hash12(i + vec2(0.0, 1.0));
  float d = hash12(i + vec2(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p, float octaves) {
  float sum = 0.0;
  float amp = 0.5;
  float norm = 0.0;
  mat2 rot = mat2(0.8, -0.6, 0.6, 0.8);
  for (int i = 0; i < 6; i++) {
    if (float(i) >= octaves) break;
    sum += amp * valueNoise2(p);
    norm += amp;
    p = rot * p * 2.03 + vec2(17.1, 9.2);
    amp *= 0.5;
  }
  return sum / max(norm, 1e-4);
}

float fogAt(vec2 p, float t) {
  vec2 drift = uFogB.xy * t;
  vec2 q = (p - drift) * uFogA.z;
  vec2 w = vec2(
    fbm(q + vec2(0.0, t * 0.07), 3.0),
    fbm(q + vec2(5.2, 1.3) - vec2(t * 0.05, 0.0), 3.0)
  );
  float n = fbm(q + uFogA.w * (w - 0.5) * 2.0, uFogB.w);
  return smoothstep(0.28, 0.82, n);
}

float band(float x, float duty) {
  float f = fract(x);
  return min(1.0, 1.0 - smoothstep(duty - 0.06, duty + 0.06, f) + smoothstep(0.94, 1.0, f));
}

float goboPattern(vec4 E, float u, float v) {
  float pattern = E.x;
  if (pattern < 1.5) return band(u * E.y * 0.5 + E.w, E.z);
  if (pattern < 2.5) return smoothstep(E.z * 0.5, E.z * 0.5 + 0.08, abs(u));
  if (pattern < 3.5) {
    return band(u * E.y * 0.5 + v * E.y * 0.8 + E.w, E.z) *
        band(u * E.y * 0.5 - v * E.y * 0.8 - E.w, E.z);
  }
  return smoothstep(E.z - 0.12, E.z + 0.12, valueNoise2(vec2(u * E.y, v * E.y * 0.6 + E.w)));
}

float goboMask(vec4 E, float u, float v) {
  if (E.x < 0.5) return 1.0;
  return 0.12 + 0.88 * goboPattern(E, u, v);
}

vec2 beamMask(vec4 A, vec4 B, vec4 C, float coreAmount, vec4 E, float reach, vec2 p) {
  vec2 d = p - A.xy;
  float along = dot(d, A.zw);
  if (along <= 0.0) return vec2(0.0);
  float signedPerp = d.x * -A.w + d.y * A.z;
  float half_ = abs(B.x + along * B.y) + 1e-4;
  float s = abs(signedPerp) / half_;
  float edge = smoothstep(1.0, 1.0 - max(B.z, 0.02), s);
  if (edge <= 0.0) return vec2(0.0);
  float signedS = s * sign(signedPerp);
  float streak = 1.0 - C.y + C.y * valueNoise1(signedS * C.z + C.w);
  float core = 1.0 - coreAmount + coreAmount * (1.0 - s * s);
  float falloff = exp(-along / max(B.w, 0.001));
  float reachMask = reach > 0.0 ? 1.0 - smoothstep(reach - max(0.04, half_ * 2.5), reach, along) : 1.0;
  float start = smoothstep(0.0, abs(B.x) * 2.0 + 0.01, along);
  return vec2(edge * streak * core * falloff * goboMask(E, signedS, along) * reachMask * start * C.x, signedS);
}

vec3 spectrumColor(float u) {
  float h = clamp(0.5 + 0.5 * u, 0.0, 1.0) * 0.8;
  vec3 k = clamp(abs(fract(vec3(h) + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
  return mix(vec3(1.0), k, 0.85);
}

vec3 beamLight(vec4 A, vec4 B, vec4 C, vec4 D, vec4 E, vec4 F, vec2 p) {
  vec2 m = beamMask(A, B, C, D.w, E, F.y, p);
  vec3 color = D.rgb;
  if (F.x > 0.0) {
    color = mix(color, spectrumColor(m.y) * max(max(color.r, color.g), color.b), F.x);
  }
  return color * m.x;
}

float causticField(vec2 p, float t) {
  vec2 q = p * uCaustic.x * 6.2831853 - 250.0;
  vec2 i = q;
  float c = 1.0;
  float inten = 0.005;
  for (int n = 0; n < 4; n++) {
    float tt = t * (1.0 - (3.5 / float(n + 1)));
    i = q + vec2(cos(tt - i.x) + sin(tt + i.y), sin(tt - i.y) + cos(tt + i.x));
    c += 1.0 / length(vec2(q.x / (sin(i.x + tt) / inten), q.y / (cos(i.y + tt) / inten)));
  }
  c /= 4.0;
  c = 1.17 - pow(c, 1.4);
  return clamp(pow(abs(c), 8.0), 0.0, 3.0);
}

float wavePattern(vec2 p, float t) {
  vec2 d = p - uWaveB.xy;
  float radius = max(uWaveB.z, 1e-3);
  float r = length(d) / radius;
  float mask = smoothstep(1.0, 0.55, r);
  float mode = uWave.x;
  float f = uWave.y;
  float phase = t * uWave.z;
  float v;
  if (mode < 1.5) {
    v = 0.5 + 0.5 * cos(r * r * f * 6.0 - phase);
  } else if (mode < 2.5) {
    float x = d.x / radius;
    float y = d.y / radius;
    float xc = x * (1.0 + 0.35 * y * y);
    v = pow(cos(xc * f * 3.0 - phase * 0.3), 2.0) * exp(-xc * xc * 2.5);
    mask = smoothstep(1.0, 0.25, length(vec2(x * 0.85, y * 1.5)));
  } else if (mode < 3.5) {
    vec2 s1 = vec2(-uWaveB.w * 0.5, 0.0);
    float d1 = length(d - s1);
    float d2 = length(d + s1);
    v = (0.5 + 0.5 * cos((d1 - d2) * f * 20.0)) * (0.5 + 0.5 * cos((d1 + d2) * f * 6.0 - phase));
  } else {
    float x = r * f * 4.0 + 1e-3;
    float sc = sin(x) / x;
    v = min(sc * sc * 4.0, 1.5);
  }
  vec2 q = (p - uShield.xy) / max(uShield.zw, vec2(1e-3));
  float shield = 1.0 - uShieldB.x * smoothstep(1.0, 0.35, length(q));
  return v * mask * shield * uWave.w;
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 local = vec2(
    uInvA.x * frag.x + uInvA.y * frag.y + uInvB.x,
    uInvA.z * frag.x + uInvA.w * frag.y + uInvB.y
  );
  float H = uFrame.y;
  float t = uFrame.z;
  vec2 p = local / H;

  float density = fogAt(p, t);
  float tyndall = uFogA.y + (1.0 - uFogA.y) * density * uFogA.x;

  float caustic = uCaustic.w > 0.5 ? causticField(p, t * uCaustic.y + 23.0) : 0.0;
  float causticLift = mix(1.0, 0.25 + 1.5 * caustic, uCaustic.w > 0.5 ? uCaustic.z : 0.0);

  vec3 light = vec3(0.0);
  float count = uFrame.w;
  if (count > 0.5) light += beamLight(uA0, uB0, uC0, uD0, uE0, uF0, p);
  if (count > 1.5) light += beamLight(uA1, uB1, uC1, uD1, uE1, uF1, p);
  if (count > 2.5) light += beamLight(uA2, uB2, uC2, uD2, uE2, uF2, p);
  if (count > 3.5) light += beamLight(uA3, uB3, uC3, uD3, uE3, uF3, p);
  if (count > 4.5) light += beamLight(uA4, uB4, uC4, uD4, uE4, uF4, p);
  if (count > 5.5) light += beamLight(uA5, uB5, uC5, uD5, uE5, uF5, p);
  light *= tyndall * causticLift;

  if (uCaustic.w > 0.5 && uCausticB.x > 0.0) {
    vec2 e = (p - uCausticFloor.xy) / max(uCausticFloor.zw, vec2(1e-3));
    light += uFogColor.rgb * caustic * uCausticB.x * smoothstep(1.0, 0.6, length(e));
  }
  if (uWave.x > 0.5) light += uFogColor.rgb * wavePattern(p, t);

  light += uFogColor.rgb * density * uFogB.z;

  if (uGlare.w > 0.0) {
    vec2 g = p - uGlare.xy;
    float r = max(uGlare.z, 1e-3);
    float dist = length(g);
    float glare = exp(-dist / r) * 0.55 + exp(-(dist * dist) / (r * r * 0.03));
    float streak = exp(-abs(g.y) / (r * 0.035)) * exp(-abs(g.x) / (r * 7.0)) * uGlareB.x;
    light += uGlareColor.rgb * (glare + streak) * uGlare.w;
  }

  float peak = max(max(light.r, light.g), light.b);
  float mapped = 1.0 - exp(-peak);
  vec3 c = peak > 1e-5 ? light / peak * mapped : vec3(0.0);
  c = mix(c, vec3(mapped), 0.3 * mapped * mapped * mapped);
  c += (hash12(frag) - 0.5) / 255.0;
  c = clamp(c, 0.0, 1.0);
  float a = max(max(c.r, c.g), c.b);
  fragColor = vec4(c, a);
}
