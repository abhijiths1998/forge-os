// Aurora: soft curtains of light over a night sky, tinted by the accent.
float n(vec2 p) { return sin(p.x * 1.7 + sin(p.y * 0.9)) * 0.5 + 0.5; }

void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = p / iResolution.xy;
    float t = iTime * 0.05;
    vec3 sky = mix(vec3(0.02, 0.03, 0.08), vec3(0.06, 0.08, 0.18), uv.y);
    if (uDark < 0.5) sky = mix(vec3(0.75, 0.80, 0.92), vec3(0.92, 0.94, 0.99), uv.y);
    vec3 col = sky;
    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float wave = uv.x * (2.0 + fi) + t * (1.0 + fi * 0.3) + sin(uv.x * 3.0 + t * 2.0 + fi) * 0.6;
        float band = 0.55 + 0.12 * fi + 0.08 * sin(wave);
        float d = abs(uv.y - band);
        float glow = exp(-d * d * 180.0) * (0.35 + 0.65 * n(vec2(wave, fi)));
        vec3 tint = mix(uAccent, vec3(0.3, 0.9, 0.7), fi / 4.0);
        col += tint * glow * 0.55;
    }
    c = vec4(col, 1.0);
}
