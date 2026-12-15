#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float visibleRatio;
    float tintStrength;
    float replacesContent;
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

    // Subtle theme-matched tint fading from top to transparent at bottom so
    // navigation controls remain legible over bright headings or media without
    // showing a visible solid bar when content is idle. tintColor is
    // premultiplied, so composite it "over" the blurred sample; transparent
    // content stays transparent and translucent window materials show through.
    float tintAlpha = clamp(tintStrength, 0.0, 1.0) * pow(falloff, 1.35);
    vec4 tinted = tintColor * tintAlpha + blurred * (1.0 - tintColor.a * tintAlpha);

    // When the content underneath is masked out (translucent window styles),
    // this overlay replaces it and the blur reaches exactly the sharp source at
    // the bottom edge, so no feather is needed. Otherwise it is drawn over the
    // opaque live content: feather opacity to 0 at the bottom tail (where blur
    // is already near-zero) to guarantee zero visible seam.
    if (replacesContent > 0.5) {
        // The content under the strip is hidden entirely, so fading this overlay's
        // alpha would let the window behind show through. Fade by blending toward
        // the sharp capture instead, which keeps the strip as opaque as the content.
        fragColor = mix(texture(src0, sampleUv), tinted, clamp(qt_Opacity, 0.0, 1.0));
        return;
    }
    float edgeAlpha = 1.0 - smoothstep(0.84, 1.0, v);
    fragColor = tinted * (edgeAlpha * qt_Opacity);
}
