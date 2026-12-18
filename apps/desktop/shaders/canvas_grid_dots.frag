#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    // Item size in logical pixels.
    vec2 itemSize;
    // Where a coarse dot sits, in item pixels, reduced to one coarse cell.
    vec2 origin;
    // Distance between neighbouring dots, in logical pixels. Every other dot
    // (in both directions) is a coarse dot; the rest fade in with fineOpacity.
    float spacing;
    float fineOpacity;
    float dotRadius;
    float dotOpacity;
    vec4 dotColor;
};

// Infinite dot grid behind the canvas, anchored to the canvas origin so it pans
// and zooms with the objects.
void main() {
    vec2 p = qt_TexCoord0 * itemSize - origin;
    vec2 index = floor(p / spacing + 0.5);
    vec2 local = p - index * spacing;
    float pixel = max(fwidth(p.x), 1e-4);
    float coverage = clamp((dotRadius - length(local)) / pixel + 0.5, 0.0, 1.0);
    bool coarse = mod(index.x, 2.0) < 0.5 && mod(index.y, 2.0) < 0.5;
    float alpha = coverage * dotOpacity * (coarse ? 1.0 : fineOpacity) * qt_Opacity;
    fragColor = vec4(dotColor.rgb, 1.0) * alpha;
}
