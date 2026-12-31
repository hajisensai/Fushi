#version 460 core

// 强度滑条过半后的蓝紫光场：十二团色块缓慢漂移，取明度叠到一条蓝紫横向渐变上，再从右往左揭开。
// 移植自 mochi-compose（Apache-2.0，https://github.com/feice11/mochi-compose）
// MochiIntensitySlider 的 HIGH_FIELD_AGSL。
// 装配见 lib/src/utils/components/fushi_intensity_slider.dart。

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uOrigin;
uniform vec2 uSize;
uniform float uTime;
uniform float uAlpha;
uniform float uReveal;
uniform float uFeather;
uniform vec3 uPurple;
uniform vec3 uStop0;
uniform vec3 uStop2;
uniform vec3 uTint;
uniform vec4 uC01;
uniform vec4 uC23;
uniform vec4 uC45;
uniform vec4 uC67;
uniform vec4 uC89;
uniform vec4 uC1011;
uniform vec4 uW0;
uniform vec4 uW1;
uniform vec4 uW2;

out vec4 fragColor;

const vec3 COLOR_1 = vec3(0.592, 0.388, 0.945);
const vec3 COLOR_2 = vec3(0.831, 0.710, 0.953);
const vec3 COLOR_3 = vec3(0.286, 0.000, 0.404);
const vec3 COLOR_4 = vec3(0.145, 0.055, 0.478);
const vec3 COLOR_5 = vec3(0.592, 0.000, 0.996);
const vec3 COLOR_6 = vec3(0.780, 0.459, 0.914);
const vec3 COLOR_7 = vec3(0.725, 0.576, 1.000);
const vec3 COLOR_8 = vec3(0.400, 0.212, 0.820);
const vec3 COLOR_9 = vec3(0.882, 0.690, 1.000);
const vec3 COLOR_10 = vec3(0.498, 0.345, 0.957);
const vec3 COLOR_11 = vec3(0.659, 0.275, 0.910);
const vec3 COLOR_12 = vec3(0.212, 0.063, 0.400);

float grain(vec2 uv) {
    vec2 grainUv = uv * uSize * 0.5;
    return fract(sin(dot(grainUv + uTime, vec2(12.9898, 78.233))) * 43758.5453) * 2.0 - 1.0;
}

float fieldWeight(vec2 point, vec2 center) {
    vec2 d = point - center;
    return exp(-dot(d, d) * 12.0);
}

vec3 fieldColor(vec2 rawUv) {
    vec2 point = vec2(rawUv.x * 1.55, 0.40 + rawUv.y * 0.18);
    float w1 = fieldWeight(point, uC01.xy) * uW0.x;
    float w2 = fieldWeight(point, uC01.zw) * uW0.y;
    float w3 = fieldWeight(point, uC23.xy) * uW0.z;
    float w4 = fieldWeight(point, uC23.zw) * uW0.w;
    float w5 = fieldWeight(point, uC45.xy) * uW1.x;
    float w6 = fieldWeight(point, uC45.zw) * uW1.y;
    float w7 = fieldWeight(point, uC67.xy) * uW1.z;
    float w8 = fieldWeight(point, uC67.zw) * uW1.w;
    float w9 = fieldWeight(point, uC89.xy) * uW2.x;
    float w10 = fieldWeight(point, uC89.zw) * uW2.y;
    float w11 = fieldWeight(point, uC1011.xy) * uW2.z;
    float w12 = fieldWeight(point, uC1011.zw) * uW2.w;
    float total = max(w1 + w2 + w3 + w4 + w5 + w6 + w7 + w8 + w9 + w10 + w11 + w12, 0.0001);
    vec3 color = (COLOR_1 * w1 + COLOR_2 * w2 + COLOR_3 * w3 + COLOR_4 * w4 + COLOR_5 * w5 + COLOR_6 * w6 +
        COLOR_7 * w7 + COLOR_8 * w8 + COLOR_9 * w9 + COLOR_10 * w10 + COLOR_11 * w11 + COLOR_12 * w12) / total;
    color = mix(COLOR_4, color, 0.96);
    return pow(clamp(color, vec3(0.0), vec3(1.0)), vec3(0.9));
}

// W3C 合成规范里 luminosity 混合用的 Lum / ClipColor / SetLum
float lum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }

vec3 clipColor(vec3 c) {
    float l = lum(c);
    float n = min(min(c.r, c.g), c.b);
    float x = max(max(c.r, c.g), c.b);
    if (n < 0.0) c = l + (c - l) * l / (l - n);
    if (x > 1.0) c = l + (c - l) * (1.0 - l) / (x - l);
    return c;
}

vec3 setLum(vec3 c, float l) { return clipColor(c + (l - lum(c))); }

void main() {
    vec2 local = FlutterFragCoord().xy - uOrigin;
    // WebGL 的 vUv 原点在左下
    vec2 uv = vec2(local.x / uSize.x, 1.0 - local.y / uSize.y);
    vec3 color = fieldColor(uv);
    color += grain(uv) * 0.012 + uTint;
    color = pow(max(color, vec3(0.0)), vec3(0.92));

    // 底下那条横向渐变：蓝 60% + 紫 → 紫（55%）→ 紫 72% + 蓝
    float x = clamp(uv.x, 0.0, 1.0);
    vec3 base = x < 0.55 ? mix(uStop0, uPurple, x / 0.55) : mix(uPurple, uStop2, (x - 0.55) / 0.45);
    vec3 outC = setLum(base, lum(color));

    // 揭开：遮罩位置从右往左扫，前沿 uFeather 宽的羽化
    float edge = uReveal * uSize.x;
    float m = clamp((local.x - (edge - uFeather)) / uFeather, 0.0, 1.0);
    float a = uAlpha * m;
    fragColor = vec4(outC * a, a);
}
