#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    // Height of the masked top strip, as a fraction of the item height.
    float maskHeight;
    // How much of the strip to hide (0 = fully visible, 1 = hidden).
    float maskStrength;
};

layout(binding = 1) uniform sampler2D source;

// Draws captured content with its top strip hidden, so an overlay can replace
// that strip (instead of being stacked over translucent content).
void main() {
    float visibility = qt_TexCoord0.y < maskHeight ? 1.0 - clamp(maskStrength, 0.0, 1.0) : 1.0;
    fragColor = texture(source, qt_TexCoord0) * (visibility * qt_Opacity);
}
