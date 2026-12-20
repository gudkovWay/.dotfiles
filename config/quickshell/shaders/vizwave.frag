#version 440

// Smooth filled audio-spectrum wave with anti-aliased stroke and bass halo.
// Replaces the per-frame 860-vertex Shape.CurveRenderer + MultiEffect FBO chain
// in VisualizerWidget.qml with a single GPU pass and zero CPU/heap churn.

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float waveW;
    float waveH;
    float fromTop;
    float fillAlpha;
    float thickness;
    float glowStrength;
    float pad0;
    vec4 ink;
    vec4 b0;
    vec4 b1;
    vec4 b2;
    vec4 b3;
    vec4 b4;
    vec4 b5;
    vec4 b6;
    vec4 b7;
    vec4 b8;
    vec4 b9;
    vec4 b10;
    vec4 b11;
};

float bandAt(float idx) {
    float c = clamp(idx, 0.0, 47.0);
    float vf = floor(c * 0.25);
    float kf = c - vf * 4.0;
    vec4 q = vf < 0.5 ? b0
           : vf < 1.5 ? b1
           : vf < 2.5 ? b2
           : vf < 3.5 ? b3
           : vf < 4.5 ? b4
           : vf < 5.5 ? b5
           : vf < 6.5 ? b6
           : vf < 7.5 ? b7
           : vf < 8.5 ? b8
           : vf < 9.5 ? b9
           : vf < 10.5 ? b10 : b11;
    return kf < 0.5 ? q.x : kf < 1.5 ? q.y : kf < 2.5 ? q.z : q.w;
}

// Catmull-Rom through the 48 smoothed spectrum bands, matching VisualizerWidget.spline()
float sampleWave(float t) {
    float m = abs(t * 2.0 - 1.0) * 47.0;
    float i = floor(m);
    float f = m - i;
    float p0 = bandAt(abs(min(i - 1.0, 47.0)));
    float p1 = bandAt(min(i, 47.0));
    float p2 = bandAt(min(i + 1.0, 47.0));
    float p3 = bandAt(min(i + 2.0, 47.0));
    float f2 = f * f;
    float f3 = f2 * f;
    float v = 0.5 * (2.0 * p1
        + (p2 - p0) * f
        + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * f2
        + (3.0 * p1 - p0 - 3.0 * p2 + p3) * f3);
    v = min(1.0, v);
    return 0.5 * (v + sqrt(v * v + 0.0004));
}

void main() {
    float w = max(1.0, waveW);
    float h = max(1.0, waveH);
    float peak = max(1.0, h - 4.0);

    float u = qt_TexCoord0.x;
    float py = fromTop > 0.5 ? qt_TexCoord0.y * h : (1.0 - qt_TexCoord0.y) * h;

    float dt = 1.0 / w;
    float yC = 4.0 + sampleWave(u) * peak;
    float yL = 4.0 + sampleWave(max(0.0, u - dt)) * peak;
    float yR = 4.0 + sampleWave(min(1.0, u + dt)) * peak;
    float slope = (yR - yL) * 0.5;
    float invLen = inversesqrt(1.0 + slope * slope);

    // Signed perpendicular distance from curve (positive outside/above, negative inside fill)
    float signedDist = (py - yC) * invLen;
    float absDist = abs(signedDist);

    // Filled gradient beneath the curve (alpha from fillAlpha at peak down to fillAlpha/9 at baseline)
    float fillCov = 1.0 - smoothstep(-0.75, 0.75, signedDist);
    float gradT = clamp(py / peak, 0.0, 1.0);
    float fillA = fillCov * mix(fillAlpha / 9.0, fillAlpha, gradT);

    // Anti-aliased stroke along the top edge
    float strokeA = 0.0;
    if (thickness > 0.0) {
        float halfW = thickness * 0.5;
        strokeA = 1.0 - smoothstep(max(0.0, halfW - 0.65), halfW + 0.65, absDist);
    }

    // Soft neon halo matching MultiEffect(shadowBlur: 1) around the wave without an offscreen FBO
    float glowA = 0.0;
    if (glowStrength > 0.001) {
        float outerDist = max(0.0, signedDist);
        float tight = exp(-absDist / 8.0) * 0.34;
        float wide = exp(-outerDist / 26.0) * 0.28 * (1.0 - smoothstep(0.0, 90.0, outerDist));
        float inner = fillCov * gradT * 0.14;
        glowA = clamp((tight + wide + inner) * glowStrength, 0.0, 0.85);
    }

    // Porter-Duff src-over of same-color layers: glow <- fill <- stroke
    float a = glowA + fillA * (1.0 - glowA);
    a = strokeA + a * (1.0 - strokeA);
    a = clamp(a, 0.0, 1.0);

    // Qt ShaderEffect expects premultiplied RGBA
    fragColor = vec4(ink.rgb * a, a) * qt_Opacity;
}
