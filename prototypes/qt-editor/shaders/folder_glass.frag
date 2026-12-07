#version 440

// The frosted front of a canvas folder. Edges are computed per pixel, so they stay sharp
// at any canvas zoom and while the front is tilted.

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float cornerRadius;
    vec2 rectSize;
    vec4 backdropColor;
    vec4 topTint;
    vec4 bottomTint;
    vec4 borderColor;
    float borderWidth;
};

layout(binding = 1) uniform sampler2D source;

void main() {
    vec2 halfSize = rectSize * 0.5;
    vec2 pos = (qt_TexCoord0 - 0.5) * rectSize;
    float r = clamp(cornerRadius, 0.0, min(halfSize.x, halfSize.y));
    vec2 q = abs(pos) - (halfSize - vec2(r));
    float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
    vec2 dx = dFdx(pos);
    vec2 dy = dFdy(pos);
    float aa = max(sqrt(0.5 * (dot(dx, dx) + dot(dy, dy))), 1e-5);
    // Keep the antialiased edge inside the item's geometry.
    float mask = 1.0 - smoothstep(-aa, 0.0, dist);

    vec4 behind = texture(source, qt_TexCoord0);
    vec3 color = behind.rgb + backdropColor.rgb * (1.0 - behind.a);
    // Qt passes premultiplied colors.
    vec4 tint = mix(topTint, bottomTint, qt_TexCoord0.y);
    color = color * (1.0 - tint.a) + tint.rgb;
    float border = smoothstep(-borderWidth - aa, -borderWidth, dist);
    color = color * (1.0 - borderColor.a * border) + borderColor.rgb * border;
    fragColor = vec4(color, 1.0) * (mask * qt_Opacity);
}
