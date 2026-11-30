// Petals: simple petal shapes drifting down and turning, on a soft gradient.
float hash(float n) { return fract(sin(n * 12.9898) * 43758.5453); }

void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = p / iResolution.xy;
    vec3 col = uDark > 0.5 ? mix(vec3(0.08, 0.06, 0.12), vec3(0.16, 0.10, 0.20), uv.y)
                           : mix(vec3(0.96, 0.90, 0.93), vec3(0.88, 0.92, 0.99), uv.y);
    float aspect = iResolution.x / iResolution.y;
    for (int i = 0; i < 28; i++) {
        float fi = float(i);
        float speed = 0.03 + 0.04 * hash(fi);
        vec2 at = vec2(fract(hash(fi + 1.0) + sin(iTime * 0.2 + fi) * 0.05), 1.1 - fract(iTime * speed + hash(fi + 2.0)) * 1.2);
        vec2 d = (uv - at) * vec2(aspect, 1.0);
        float a = iTime * (0.5 + hash(fi + 3.0)) + fi;
        d = mat2(cos(a), -sin(a), sin(a), cos(a)) * d;
        float size = 0.012 + 0.01 * hash(fi + 4.0);
        float petal = smoothstep(size, size * 0.6, length(d * vec2(1.0, 2.2)));
        vec3 tint = mix(vec3(1.0, 0.72, 0.80), uAccent, 0.25);
        col = mix(col, tint, petal * 0.85);
    }
    c = vec4(col, 1.0);
}
