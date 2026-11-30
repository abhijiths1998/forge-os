// Rain on glass: drops running down a misty window, city light behind.
float hash(vec2 p) { vec3 q = fract(vec3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }

void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = p / iResolution.xy;
    vec3 back = mix(vec3(0.05, 0.06, 0.12), uAccent * 0.45 + vec3(0.05), uv.y * 0.8);
    if (uDark < 0.5) back = mix(vec3(0.70, 0.74, 0.82), mix(uAccent, vec3(1.0), 0.6), uv.y);
    // Blurred lights.
    for (int i = 0; i < 6; i++) {
        vec2 l = vec2(hash(vec2(float(i), 1.0)), hash(vec2(float(i), 7.0)) * 0.6);
        back += vec3(1.0, 0.8, 0.6) * 0.06 * exp(-length((uv - l) * vec2(1.0, 1.6)) * 9.0);
    }
    // Drops: columns of cells, each with a drop sliding down.
    vec2 grid = vec2(36.0, 12.0);
    vec2 cell = floor(uv * grid);
    float h = hash(cell);
    float speed = 0.05 + 0.1 * h;
    float y = fract(uv.y * grid.y + iTime * speed * grid.y * 0.2 + h);
    float x = fract(uv.x * grid.x) - 0.5;
    float drop = smoothstep(0.12, 0.0, length(vec2(x * 1.6, (y - 0.5) * 0.9))) * step(0.55, h);
    float trail = smoothstep(0.05, 0.0, abs(x)) * smoothstep(0.5, 1.0, y) * step(0.55, h) * 0.3;
    vec3 col = back + (drop + trail) * 0.35;
    c = vec4(col, 1.0);
}
