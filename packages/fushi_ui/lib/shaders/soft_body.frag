#version 460 core
// 软体：若干圆角块用平滑最小值融成一整块，再按有符号距离打光。
// 只用 vec4 数组、循环边界是常量、下标只用循环变量，SkSL 与 Impeller 都能编。
#include <flutter/runtime_effect.glsl>

precision highp float;

const int N = 12;

uniform vec4 uView;    // 设备像素比, 融合半径, 平面模式(0/1), 整体不透明度
uniform vec4 uDent;    // x, y, 深度（负数是鼓起）, 半径
uniform vec4 uWave;    // 波幅, 相位, 影子下移, 影子扩散
uniform vec4 uShade;   // 背光色 rgb, 0
uniform vec4 uRim;     // 受光边缘 rgb, 强度
uniform vec4 uShadow;  // 影子 rgb, 不透明度
uniform vec4 uInk;     // 平面模式的描边 rgb, 线宽
uniform vec4 uBox[N];  // 中心 x, y, 半宽, 半高（半宽 0 = 空位）
uniform vec4 uForm[N]; // 圆角, cos(旋转), sin(旋转), 0
uniform vec4 uTint[N]; // rgb, 0

out vec4 fragColor;

float block(vec2 p, vec4 box, vec4 form) {
  vec2 q = p - box.xy;
  q = vec2(form.y * q.x + form.z * q.y, -form.z * q.x + form.y * q.y);
  float r = min(form.x, min(box.z, box.w));
  vec2 d = abs(q) - box.zw + r;
  return length(max(d, vec2(0.0))) + min(max(d.x, d.y), 0.0) - r;
}

float blend(float a, float b, float k) {
  float h = max(k - abs(a - b), 0.0) / k;
  return min(a, b) - h * h * k * 0.25;
}

float field(vec2 p) {
  float d = 10000.0;
  for (int i = 0; i < N; i++) {
    if (uBox[i].z > 0.0) {
      d = blend(d, block(p, uBox[i], uForm[i]), uView.y);
    }
  }
  d += uWave.x * sin(p.x * 0.085 + p.y * 0.075 + uWave.y);
  vec2 e = p - uDent.xy;
  return d + uDent.z * exp(-dot(e, e) / (uDent.w * uDent.w));
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  float d = field(p);
  vec2 grad = vec2(field(p + vec2(0.8, 0.0)) - d, field(p + vec2(0.0, 0.8)) - d) / 0.8;
  // 距离场在融合处被压扁或拉长，边缘抗锯齿按真实梯度换算才一样宽。
  float aa = max(length(grad), 0.35) / uView.x;
  float cover = clamp(0.5 - d / aa, 0.0, 1.0);

  // 颜色按离每一块的远近混合，交界处自然过渡。
  vec3 color = vec3(0.0);
  float total = 0.0;
  for (int i = 0; i < N; i++) {
    if (uBox[i].z > 0.0) {
      float w = exp(-clamp(block(p, uBox[i], uForm[i]), -12.0, 40.0) / 3.6);
      color += uTint[i].rgb * w;
      total += w;
    }
  }
  color /= max(total, 0.00001);

  vec3 lit = color;
  float halo = 0.0;
  if (uView.z < 0.5) {
    // 当成一块有厚度的软东西：边缘 17 像素内是圆弧，手指按下去的地方是个坑。
    float inside = 1.0 - clamp(-d / 17.0, 0.03, 1.0);
    vec2 e = p - uDent.xy;
    float r2 = uDent.w * uDent.w;
    vec2 slope = grad * (-inside / sqrt(max(0.02, 1.0 - inside * inside)) * 0.6) +
        uDent.z * 3.0 * exp(-dot(e, e) / r2) * e / r2;
    vec3 n = normalize(vec3(-slope, 1.0));
    float diffuse = dot(n, normalize(vec3(-0.28, -0.72, 0.95)));
    lit = mix(mix(color, uShade.rgb, 0.72), color, smoothstep(0.12, 0.72, diffuse));
    float edge = smoothstep(0.0, 0.3, 1.0 - n.z);
    lit += uRim.rgb * uRim.w * edge *
        pow(clamp(dot(n, normalize(vec3(-0.2, -0.86, 0.62))), 0.0, 1.0), 26.0);
    float below = field(p - vec2(0.0, uWave.z));
    halo = (1.0 - cover) * (1.0 - smoothstep(-8.0, uWave.w, below)) * uShadow.w;
  } else {
    float line = clamp(0.5 - (abs(d + uInk.w * 0.5) - uInk.w * 0.5) / aa, 0.0, 1.0);
    lit = mix(color, uInk.rgb, line);
  }

  fragColor = vec4(lit * cover + uShadow.rgb * halo, cover + halo) * uView.w;
}
