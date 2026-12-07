#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float cornerRadius;
    vec2 rectSize;
    vec4 sourceRect;
};

layout(binding = 1) uniform sampler2D source;

void main() {
    vec4 tex = texture(source, sourceRect.xy + qt_TexCoord0 * sourceRect.zw);
    float mask = 1.0;
    if (cornerRadius > 0.0) {
        vec2 halfSize = rectSize * 0.5;
        vec2 pos = (qt_TexCoord0 - 0.5) * rectSize;
        float r = clamp(cornerRadius, 0.0, min(halfSize.x, halfSize.y));
        vec2 q = abs(pos) - (halfSize - vec2(r));
        float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
        vec2 dx = dFdx(pos);
        vec2 dy = dFdy(pos);
        float aa = max(sqrt(0.5 * (dot(dx, dx) + dot(dy, dy))), 1e-5);
        // Rotated edges fade out inside the quad. Level edges line up with the pixels already.
        float inset = 0.5 * aa * smoothstep(0.0, 0.05, min(abs(dx.x), abs(dx.y)) / aa);
        mask = 1.0 - smoothstep(-0.5 * aa - inset, 0.5 * aa - inset, dist);
    }
    fragColor = tex * (mask * qt_Opacity);
}
