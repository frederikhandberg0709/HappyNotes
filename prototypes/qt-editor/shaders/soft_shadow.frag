#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float cornerRadius;
    vec2 itemSize;
    vec4 color;
    float spread;
};

// A rounded rectangle inset by `spread` on every side, fading out to the item's edges.
void main() {
    vec2 halfSize = itemSize * 0.5 - vec2(spread);
    vec2 pos = (qt_TexCoord0 - 0.5) * itemSize;
    float r = clamp(cornerRadius, 0.0, max(0.0, min(halfSize.x, halfSize.y)));
    vec2 q = abs(pos) - (halfSize - vec2(r));
    float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
    float fade = 1.0 - smoothstep(-spread, spread, dist);
    fragColor = color * (fade * fade * qt_Opacity);
}
