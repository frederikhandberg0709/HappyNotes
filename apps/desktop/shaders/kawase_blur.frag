#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float spread;
    vec2 texelSize;
};

layout(binding = 1) uniform sampler2D source;

void main() {
    vec2 stepUv = texelSize * spread;
    vec2 minUv = min(texelSize * 0.5, vec2(0.5));
    vec2 maxUv = vec2(1.0) - minUv;

    // Isotropic 9-tap Gaussian/binomial kernel ([1, 2, 1] x [1, 2, 1] / 16)
    // with edge clamping so borders never darken or bleed transparent pixels.
    vec4 c  = texture(source, clamp(qt_TexCoord0, minUv, maxUv)) * 4.0;
    vec4 n  = texture(source, clamp(qt_TexCoord0 + vec2( 0.0,      -stepUv.y), minUv, maxUv)) * 2.0;
    vec4 s  = texture(source, clamp(qt_TexCoord0 + vec2( 0.0,       stepUv.y), minUv, maxUv)) * 2.0;
    vec4 e  = texture(source, clamp(qt_TexCoord0 + vec2( stepUv.x,  0.0     ), minUv, maxUv)) * 2.0;
    vec4 w  = texture(source, clamp(qt_TexCoord0 + vec2(-stepUv.x,  0.0     ), minUv, maxUv)) * 2.0;
    vec4 ne = texture(source, clamp(qt_TexCoord0 + vec2( stepUv.x, -stepUv.y), minUv, maxUv));
    vec4 nw = texture(source, clamp(qt_TexCoord0 + vec2(-stepUv.x, -stepUv.y), minUv, maxUv));
    vec4 se = texture(source, clamp(qt_TexCoord0 + vec2( stepUv.x,  stepUv.y), minUv, maxUv));
    vec4 sw = texture(source, clamp(qt_TexCoord0 + vec2(-stepUv.x,  stepUv.y), minUv, maxUv));

    fragColor = ((c + n + s + e + w + ne + nw + se + sw) / 16.0) * qt_Opacity;
}
