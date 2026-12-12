#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float cornerRadius;
    vec2 rectSize;
};

// Coverage of a rounded rectangle. The pipeline blends with (Zero, OneMinusSrcAlpha),
// so whatever was drawn under the covered area is erased back to transparent.
void main() {
    vec2 halfSize = rectSize * 0.5;
    float radius = min(cornerRadius, min(halfSize.x, halfSize.y));
    vec2 q = abs(qt_TexCoord0 * rectSize - halfSize) - halfSize + radius;
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float coverage = clamp(0.5 - distance / max(fwidth(distance), 1e-4), 0.0, 1.0);
    fragColor = vec4(0.0, 0.0, 0.0, coverage * qt_Opacity);
}
