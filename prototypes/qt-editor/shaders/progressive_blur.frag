#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float visibleRatio;
    float tintStrength;
    vec4 tintColor;
};

layout(binding = 1) uniform sampler2D src0;
layout(binding = 2) uniform sampler2D blur1;
layout(binding = 3) uniform sampler2D blur2;
layout(binding = 4) uniform sampler2D blur3;
layout(binding = 5) uniform sampler2D blur4;
layout(binding = 6) uniform sampler2D blur5;

void main() {
    float v = clamp(qt_TexCoord0.y, 0.0, 1.0);
    vec2 sampleUv = vec2(qt_TexCoord0.x, v * visibleRatio);

    // Smooth progressive falloff: strong blur across the top navigation bar,
    // easing continuously to 0 (completely clear) at the bottom edge.
    float falloff = 1.0 - smoothstep(0.0, 1.0, v);
    float level = pow(falloff, 1.15) * 5.0;

    vec4 blurred;
    if (level <= 1.0) {
        blurred = mix(texture(src0, sampleUv), texture(blur1, sampleUv), level);
    } else if (level <= 2.0) {
        blurred = mix(texture(blur1, sampleUv), texture(blur2, sampleUv), level - 1.0);
    } else if (level <= 3.0) {
        blurred = mix(texture(blur2, sampleUv), texture(blur3, sampleUv), level - 2.0);
    } else if (level <= 4.0) {
        blurred = mix(texture(blur3, sampleUv), texture(blur4, sampleUv), level - 3.0);
    } else {
        blurred = mix(texture(blur4, sampleUv), texture(blur5, sampleUv), min(level - 4.0, 1.0));
    }

    // Composite premultiplied sample over tintColor in case any source pixel is transparent.
    vec3 baseRgb = blurred.rgb + tintColor.rgb * (1.0 - blurred.a);

    // Subtle theme-matched tint fading from top to transparent at bottom so
    // navigation controls remain legible over bright headings or media without
    // showing a visible solid bar when content is idle.
    float tintAlpha = clamp(tintStrength, 0.0, 1.0) * pow(falloff, 1.35);
    vec3 rgb = mix(baseRgb, tintColor.rgb, tintAlpha);

    // Feather opacity cleanly to 0 at the bottom tail (where blur is already near-zero)
    // to guarantee zero visible seam against the live content underneath.
    float edgeAlpha = 1.0 - smoothstep(0.84, 1.0, v);
    float outAlpha = edgeAlpha * qt_Opacity;
    fragColor = vec4(rgb * outAlpha, outAlpha);
}
