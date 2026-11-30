#version 460 core

#include <flutter/runtime_effect.glsl>

// 0..1: Logical destination rect size
uniform vec2 uDstSize;
// 2..3: Source image pixel dimensions
uniform vec2 uSrcSize;
// 4..7: Normalized source UV rect (x, y, width, height)
uniform vec4 uSrcRect;
// 8: Mode: 1.0 = Sharp (Bicubic + CAS), 2.0 = Line Art (Anime4K-Lite + CAS)
uniform float uMode;
// 9: Effect strength (0.0..1.0)
uniform float uStrength;

uniform sampler2D uImage;

out vec4 fragColor;

float luma(vec3 c) {
  return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

vec4 sampleClamped(vec2 uv, vec2 minUv, vec2 maxUv) {
  return texture(uImage, clamp(uv, minUv, maxUv));
}

// 5-tap Catmull-Rom bicubic interpolation using hardware bilinear filtering.
vec4 sampleCatmullRom5(vec2 uv, vec2 texSize, vec2 invTexSize, vec2 minUv, vec2 maxUv) {
  vec2 samplePos = uv * texSize;
  vec2 texPos1 = floor(samplePos - 0.5) + 0.5;
  vec2 f = samplePos - texPos1;

  vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
  vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
  vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
  vec2 w3 = f * f * (-0.5 + 0.5 * f);

  vec2 w12 = w1 + w2;
  vec2 offset12 = w2 / max(w12, vec2(1e-5));

  vec2 texPos0 = (texPos1 - 1.0) * invTexSize;
  vec2 texPos3 = (texPos1 + 2.0) * invTexSize;
  vec2 texPos12 = (texPos1 + offset12) * invTexSize;

  float kTop = w12.x * w0.y;
  float kLeft = w0.x * w12.y;
  float kCenter = w12.x * w12.y;
  float kRight = w3.x * w12.y;
  float kBottom = w12.x * w3.y;

  vec4 result = vec4(0.0);
  result += sampleClamped(vec2(texPos12.x, texPos0.y), minUv, maxUv) * kTop;
  result += sampleClamped(vec2(texPos0.x, texPos12.y), minUv, maxUv) * kLeft;
  result += sampleClamped(vec2(texPos12.x, texPos12.y), minUv, maxUv) * kCenter;
  result += sampleClamped(vec2(texPos3.x, texPos12.y), minUv, maxUv) * kRight;
  result += sampleClamped(vec2(texPos12.x, texPos3.y), minUv, maxUv) * kBottom;

  float weightSum = kTop + kLeft + kCenter + kRight + kBottom;
  return clamp(result / max(weightSum, 1e-5), 0.0, 1.0);
}

// Contrast-Adaptive Sharpening with soft 3x3 bounds and strict deringing clamp.
vec3 applyDeringedCAS(
  vec3 e,
  vec3 b, vec3 d, vec3 f, vec3 h,
  vec3 a, vec3 c, vec3 g, vec3 i,
  float strength
) {
  vec3 mn1 = min(min(min(d, e), min(f, b)), h);
  vec3 mx1 = max(max(max(d, e), max(f, b)), h);

  vec3 mn2 = min(mn1, min(min(a, c), min(g, i)));
  vec3 mx2 = max(mx1, max(max(a, c), max(g, i)));

  vec3 mn = 0.5 * (mn1 + mn2);
  vec3 mx = 0.5 * (mx1 + mx2);

  // Suppress sharpening on flat/noisy paper; engage smoothly on real edges.
  vec3 diff = mx1 - mn1;
  float localContrast = max(diff.r, max(diff.g, diff.b));
  float contrastGate = smoothstep(0.018, 0.085, localContrast);

  // Small headroom keeps high-contrast B&W manga edges active without clipping.
  vec3 amp = clamp(min(mn + 0.08, 1.08 - mx) / max(mx, vec3(1e-4)), 0.0, 1.0);
  amp = sqrt(amp) * contrastGate;

  float peak = -1.0 / mix(8.0, 4.4, clamp(strength, 0.0, 1.0));
  vec3 w = amp * peak;

  vec3 sharp = ((b + d + f + h) * w + e) / (1.0 + 4.0 * w);
  // Strict deringing clamp eliminates white/black ringing halos around ink lines.
  return clamp(sharp, mn1, mx1);
}

void main() {
  vec2 dstSize = max(uDstSize, vec2(1.0));
  vec2 srcSize = max(uSrcSize, vec2(1.0));
  vec2 invSrc = 1.0 / srcSize;
  vec2 minUv = 0.5 * invSrc;
  vec2 maxUv = 1.0 - minUv;

  vec2 localUv = clamp(FlutterFragCoord().xy / dstSize, vec2(0.0), vec2(1.0));
  vec2 uv = uSrcRect.xy + localUv * uSrcRect.zw;

  // Bicubic base sample eliminates bilinear blur when zoomed in Guided Mode.
  vec4 base = sampleCatmullRom5(uv, srcSize, invSrc, minUv, maxUv);

  // 3x3 neighborhood around uv in source texel space.
  vec3 a = sampleClamped(uv + vec2(-invSrc.x, -invSrc.y), minUv, maxUv).rgb;
  vec3 b = sampleClamped(uv + vec2(0.0,       -invSrc.y), minUv, maxUv).rgb;
  vec3 c = sampleClamped(uv + vec2(invSrc.x,  -invSrc.y), minUv, maxUv).rgb;
  vec3 d = sampleClamped(uv + vec2(-invSrc.x,  0.0),      minUv, maxUv).rgb;
  vec3 f = sampleClamped(uv + vec2(invSrc.x,   0.0),      minUv, maxUv).rgb;
  vec3 g = sampleClamped(uv + vec2(-invSrc.x,  invSrc.y), minUv, maxUv).rgb;
  vec3 h = sampleClamped(uv + vec2(0.0,        invSrc.y), minUv, maxUv).rgb;
  vec3 i = sampleClamped(uv + vec2(invSrc.x,   invSrc.y), minUv, maxUv).rgb;

  vec3 rgb = base.rgb;

  if (uMode > 1.5) {
    // Mode 2: Anime4K-Lite — edge-directed 2D manga line restoration + CAS.
    float la = luma(a);
    float lb = luma(b);
    float lc = luma(c);
    float ld = luma(d);
    float le = luma(rgb);
    float lf = luma(f);
    float lg = luma(g);
    float lh = luma(h);
    float li = luma(i);

    // Sobel luminance gradient points perpendicularly across ink strokes (dark -> light).
    // Halftone dots largely cancel out across 3x3 Sobel, keeping screentones intact.
    float gx = (-la + lc) + 2.0 * (-ld + lf) + (-lg + li);
    float gy = (-la - 2.0 * lb - lc) + (lg + 2.0 * lh + li);
    float gradMag = length(vec2(gx, gy));
    float edgeGate = smoothstep(0.14, 0.58, gradMag);

    if (edgeGate > 0.001) {
      vec2 normal = vec2(gx, gy) / max(gradMag, 1e-4);
      vec2 tangent = vec2(-normal.y, normal.x);

      // 1) Gentle tangent smoothing reduces diagonal stair-stepping (jaggies)
      //    without blurring across lines or corners.
      vec3 tPos = sampleClamped(uv + tangent * invSrc * 0.45, minUv, maxUv).rgb;
      vec3 tNeg = sampleClamped(uv - tangent * invSrc * 0.45, minUv, maxUv).rgb;
      float tDiff = abs(luma(tPos) - le) + abs(luma(tNeg) - le);
      float smoothWeight = (1.0 - smoothstep(0.08, 0.32, tDiff)) * edgeGate * 0.24;
      vec3 smoothed = mix(rgb, 0.5 * (rgb + 0.5 * (tPos + tNeg)), smoothWeight);

      // 2) Symmetric shock-filter push-pull along the edge normal:
      //    pulls the dark side of blurry fringes toward ink and the bright side
      //    toward paper, tightening soft lines while preserving line thickness.
      vec3 sDark = sampleClamped(uv - normal * invSrc * 0.58, minUv, maxUv).rgb;
      vec3 sLight = sampleClamped(uv + normal * invSrc * 0.58, minUv, maxUv).rgb;
      float lDark = luma(sDark);
      float lLight = luma(sLight);
      float midLuma = 0.5 * (lDark + lLight);
      float span = max(lLight - lDark, 1e-4);
      float signedPos = clamp((luma(smoothed) - midLuma) / (0.5 * span), -1.0, 1.0);

      // Smoothly select dark or light target based on which side of the edge we sit on.
      float towardLight = smoothstep(-0.25, 0.25, signedPos);
      vec3 target = mix(sDark, sLight, towardLight);
      float pushAmount = edgeGate * (0.48 * clamp(uStrength, 0.0, 1.0));
      rgb = mix(smoothed, target, pushAmount);
    }

    // 3) Finish with deringed CAS for crisp speech-bubble lettering.
    rgb = applyDeringedCAS(rgb, b, d, f, h, a, c, g, i, uStrength * 0.72);
  } else {
    // Mode 1: Sharp — Catmull-Rom bicubic + deringed AMD FidelityFX CAS.
    rgb = applyDeringedCAS(rgb, b, d, f, h, a, c, g, i, uStrength);
  }

  // Clamp rgb <= alpha to maintain valid premultiplied alpha output.
  fragColor = vec4(clamp(rgb, vec3(0.0), vec3(base.a)), base.a);
}
