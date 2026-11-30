// Glass blobs: soft coloured shapes drifting behind frosted glass.
void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = (p - 0.5 * iResolution.xy) / iResolution.y;
    float t = iTime * 0.12;
    vec3 base = uDark > 0.5 ? vec3(0.06, 0.07, 0.12) : vec3(0.90, 0.91, 0.96);
    vec3 col = base;
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        vec2 at = vec2(sin(t * (0.7 + fi * 0.13) + fi * 2.1), cos(t * (0.5 + fi * 0.11) + fi * 1.3)) * vec2(0.75, 0.42);
        float r = 0.28 + 0.06 * sin(t + fi);
        float f = smoothstep(r, 0.0, length(uv - at));
        vec3 tint = mix(uAccent, vec3(0.95, 0.55, 0.65), fract(fi * 0.37));
        tint = mix(tint, vec3(0.45, 0.75, 0.95), fract(fi * 0.61) * 0.6);
        col = mix(col, tint, f * 0.55);
    }
    c = vec4(col, 1.0);
}
