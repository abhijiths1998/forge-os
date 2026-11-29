// Starfield: slow drifting stars in three depths, a faint nebula in the accent.
float hash(vec2 p) { vec3 q = fract(vec3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }

void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = (p - 0.5 * iResolution.xy) / iResolution.y;
    vec3 col = uDark > 0.5 ? vec3(0.01, 0.01, 0.03) : vec3(0.08, 0.09, 0.16);
    col += uAccent * 0.12 * exp(-length(uv - vec2(0.3, 0.1)) * 2.5);
    for (int layer = 0; layer < 3; layer++) {
        float depth = 1.0 + float(layer);
        vec2 q = uv * (18.0 * depth) + vec2(iTime * 0.04 / depth, 0.0);
        vec2 cell = floor(q);
        vec2 f = fract(q) - 0.5;
        float h = hash(cell + float(layer) * 17.0);
        vec2 off = vec2(hash(cell + 3.1), hash(cell + 9.7)) - 0.5;
        float star = smoothstep(0.08 / depth, 0.0, length(f - off * 0.6)) * step(0.82, h);
        float twinkle = 0.6 + 0.4 * sin(iTime * (1.0 + h * 3.0) + h * 40.0);
        col += vec3(0.9, 0.92, 1.0) * star * twinkle / depth;
    }
    c = vec4(col, 1.0);
}
