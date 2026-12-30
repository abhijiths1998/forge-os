// Still Valley: Still Water's lake and hills, painted like a summer film, with
// the real sun and moon of your timezone crossing the sky.
// forge: fps=15 scale=2.0 max=3840 layer=5 height=0.625
//
// Two passes: the far scene (sky, clouds, hills, cottage) moves slowly and is
// painted into a layer over several frames; water, people, boat, tree and
// grass are drawn over it at every frame.

// ---- noise ------------------------------------------------------------
float h11(float n) { n = fract(n * .1031); n *= n + 33.33; n *= n + n; return fract(n); }
float h21(vec2 p) { vec3 q = fract(vec3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
vec2 h22(vec2 p) { vec3 q = fract(vec3(p.xyx) * vec3(.1031, .1030, .0973)); q += dot(q, q.yzx + 33.33); return fract((q.xx + q.yz) * q.zy); }
float vn(vec2 p) {
    vec2 i = floor(p), f = fract(p); f = f * f * (3. - 2. * f);
    return mix(mix(h21(i), h21(i + vec2(1, 0)), f.x), mix(h21(i + vec2(0, 1)), h21(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) { return .5 * vn(p) + .27 * vn(p * 2.1 + 7.3) + .15 * vn(p * 4.3 + 3.1) + .08 * vn(p * 8.7 + 1.7); }
// Round tufts side by side: tree crowns, cloud puffs. 1 in a tuft's middle.
float puff(vec2 p) {
    vec2 i = floor(p), f = fract(p); float d = 8.;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        vec2 g = vec2(x, y), r = g + .15 + .7 * h22(i + g) - f; d = min(d, dot(r, r));
    }
    return 1. - min(d, 1.);
}

// A wood seen from afar: crowns in rows, the nearer over the farther.
// x: light on this crown (0-1), y: a number of its own.
vec2 crowns(vec2 p, float side) {
    vec2 i = floor(p), f = fract(p); vec2 o = vec2(.12, .5); float low = 9.;
    f += .16 * (vec2(vn(p * 4.3), vn(p * 4.3 + 9.)) - .5);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        vec2 g = vec2(x, y), h = h22(i + g), r = f - g - vec2(.5 * mod(i.y + g.y, 2.), 0.) - .2 - .6 * h;
        float R = .62 + .22 * h.x, at = g.y + .6 * h.y;
        if (dot(r, r) < R * R && at < low) { low = at; o = vec2(.5 + .5 * dot(r / R, vec2(.42 * side, .90)), h.y); }
    }
    return o;
}

// ---- the light, from the sun's height ----------------------------------
float E, AM, PX, NIGHT, ASP, MOONLIT;
vec3 skyT, skyM, skyH, cLit, cShade, sunCol, shCol;
vec2 SUN, MOON, LDIR;
vec3 key(vec3 n, vec3 t, vec3 ham, vec3 hpm, vec3 g, vec3 d) {
    vec3 c = mix(n, t, smoothstep(-15., -6., E));
    c = mix(c, mix(hpm, ham, AM), smoothstep(-6., 1., E));
    c = mix(c, g, smoothstep(2., 13., E));
    return mix(c, d, smoothstep(12., 27., E));
}
float skyY(float e) { return e > 0. ? .602 + .328 * (1. - exp(-e / 25.)) : .602 + .017 * e; }
void light() {
    E = uSun.y; AM = 1. - smoothstep(.42, .58, uSun.x);
    NIGHT = 1. - smoothstep(-13., -5., E);
    SUN = vec2((.17 + .58 * clamp(uSun.x, -.3, 1.3)) * ASP, skyY(E));
    MOON = vec2((.17 + .58 * clamp(uMoon.x, -.3, 1.3)) * ASP, skyY(uMoon.y));
    MOONLIT = (.5 - .5 * cos(6.2832 * uMoon.z)) * smoothstep(-1., 9., uMoon.y);
    skyT  = key(vec3(.030,.055,.165), vec3(.15,.21,.44), vec3(.29,.43,.67), vec3(.23,.29,.56), vec3(.24,.49,.80), vec3(.10,.40,.80));
    skyM  = key(vec3(.065,.125,.300), vec3(.37,.34,.58), vec3(.70,.62,.78), vec3(.78,.49,.57), vec3(.55,.74,.89), vec3(.35,.67,.93));
    skyH  = key(vec3(.130,.225,.430), vec3(.80,.52,.56), vec3(.99,.81,.72), vec3(1.0,.68,.40), vec3(.98,.91,.76), vec3(.78,.91,.95));
    cLit  = key(vec3(.230,.300,.480), vec3(.70,.50,.62), vec3(1.0,.85,.80), vec3(1.0,.73,.50), vec3(1.0,.965,.87), vec3(1.0,1.0,.985));
    cShade= key(vec3(.085,.130,.270), vec3(.31,.30,.50), vec3(.63,.55,.72), vec3(.56,.40,.56), vec3(.64,.72,.85), vec3(.58,.75,.91));
    sunCol= key(vec3(.190,.290,.520), vec3(.46,.43,.62), vec3(.98,.79,.73), vec3(1.08,.74,.50), vec3(1.10,1.02,.82), vec3(1.10,1.10,1.0));
    shCol = key(vec3(.090,.150,.330), vec3(.25,.27,.45), vec3(.47,.46,.62), vec3(.46,.37,.53), vec3(.50,.63,.70), vec3(.42,.61,.70));
    float lift = 1. + NIGHT * (.45 * MOONLIT - .1);
    sunCol *= lift; shCol *= lift; cLit *= lift; cShade *= lift; skyM *= lift; skyH *= mix(1., lift, .6);
}

// ---- sky ----------------------------------------------------------------
// Height of the heaped clouds at p: what is above 0 is cloud.
// The heaps stay low under the sun and the moon (`sun`, `moon`, in the
// cloud's own space), so they are never hidden for long.
float under(float x, vec2 s) { float d = max(abs(x - s.x) - .05, 0.); return max(s.y, .03) + d * d * 5. + d * .35; }
float smin(float a, float b, float k) { float h = clamp(.5 + .5 * (b - a) / k, 0., 1.); return mix(b, a, h) - k * h * (1. - h); }
float heap(vec2 p, float seed, float cover, float drift, vec2 sun, vec2 moon) {
    float x = p.x + drift;
    float base = vn(vec2(x * 1.55 + seed, seed * 3.7)) * .8 + .2 * vn(vec2(x * 4.3 + seed, 2.));
    float tower = smoothstep(cover, .95, base) * .35 + .05 * smoothstep(cover - .15, cover, base);
    tower = smin(smin(tower, under(p.x, sun), .06), under(p.x, moon), .06);
    float body = clamp((tower - p.y) * 5., -1.2, .34) - .10;
    if (body < -.55) return -1.;
    p.x = x;
    p += .018 * (vec2(vn(p * 11.), vn(p * 11. + 7.)) - .5);
    float b = puff(p * 5.2 + seed) * .50 + puff(p * 12. + seed * 2.) * .32 + puff(p * 29.) * .18;
    return body + (b - .58) * .95 * smoothstep(-.55, -.12, body);
}
vec4 heaps(vec2 p, float y0, float scale, float seed, float cover, float speed, vec2 L) {
    vec2 o = vec2(0., y0), q = (p - o) / scale; float drift = iTime * speed / scale;
    if (q.y < -.05 || q.y > .56) return vec4(0.);
    vec2 sun = E > -4. ? (SUN - o - vec2(0., .085)) / scale : vec2(0., 9.);
    float show = smoothstep(.05, .4, MOONLIT) * smoothstep(5., -3., E);
    vec2 moon = show > 0. ? (MOON - o - vec2(0., .075)) / scale : vec2(0., 9.);
    moon.y = mix(1., moon.y, show);
    float d = heap(q, seed, cover, drift, sun, moon);
    float a = smoothstep(.0, .06, d) * smoothstep(-.03, .04, q.y + .03 * vn(q * 9.));
    if (a <= 0.) return vec4(0.);
    float lit = (d - max(heap(q + L * .042, seed, cover, drift, sun, moon), -.6)) * 1.5;
    q.x += drift;
    // Three gouache tones: shadow, body, sunlit rim.
    float v = .34 + lit * .95 + q.y * 1.05 + .25 * (vn(q * 3.1 + seed) - .5) + .22 * smoothstep(.30, .0, d);
    float k = .55 * smoothstep(.30, .48, v) + .45 * smoothstep(.58, .80, v);
    vec3 c = mix(cShade, cLit, k);
    c = mix(c, mix(skyH, cShade, .4), .60 * smoothstep(.15, .0, q.y));
    return vec4(c, a);
}
vec3 sky(vec2 p) {
    float g = clamp((p.y - .50) / .50, 0., 1.);
    g = clamp(g + .035 * (fbm(vec2(p.x * 1.3, p.y * 7.)) - .5), 0., 1.);
    vec3 c = mix(skyH, skyM, smoothstep(0., .42, g)); c = mix(c, skyT, smoothstep(.30, 1., g));
    vec2 ds = p - SUN; float r = length(ds);
    // Stars
    if (NIGHT > 0.) {
        vec2 u = p * 46., i = floor(u); vec2 o = h22(i); float m = h21(i + 9.);
        float st = smoothstep(.10, .0, length(u - i - .2 - .6 * o) - .025 * m) * step(.62, m);
        st *= .55 + .45 * sin(iTime * (.6 + 2. * o.x) + 40. * o.y);
        float band = smoothstep(.22, .0, abs(p.y - .52 - .27 * p.x + .06 * vn(p * 5.)));
        c += NIGHT * (1. - .6 * MOONLIT) * band * vec3(.10, .11, .20) * fbm(p * 9.);
        c += NIGHT * st * (m - .45) * 1.7 * vec3(.9, .94, 1.) * smoothstep(.02, .3, g);
    }
    // Glow, wide when the sun is low
    float low = 1. - smoothstep(4., 30., E), up = smoothstep(-9., 0., E);
    c = mix(c, mix(vec3(1., .97, .86), vec3(1., .80, .56), low), up * (.62 * exp(-r * mix(7., 4.2, low))));
    // Moon
    float day = 1. - smoothstep(-8., 6., E);
    vec2 m = (p - MOON) / .031; float mr = length(m), cs = cos(6.2832 * uMoon.z);
    if (uMoon.y > -4.) {
        c += day * MOONLIT * vec3(.30, .36, .50) * exp(-max(mr - 1., 0.) * .33) * .75;
        float lim = cs * sqrt(max(1. - m.y * m.y, 0.)), aa = PX / .031;
        float on = uMoon.z < .5 ? smoothstep(-.04, .04, m.x - lim) : smoothstep(-.04, .04, -m.x - lim);
        float disc = smoothstep(aa, -aa, mr - 1.);
        vec3 mc = vec3(.97, .96, .88) - .10 * smoothstep(.45, .62, fbm(m * 1.4 + 4.));
        c = mix(c, mix(c, mix(c * 1.08, mc, on), mix(.42, 1., day)), disc);
    }
    // Sun: a flat warm disc with a soft edge
    vec3 sc = mix(vec3(1., .995, .93), mix(vec3(1., .83, .52), vec3(1., .94, .82), AM), low);
    c = mix(c, sc, smoothstep(PX * 1.5, -PX * 1.5, r - .040) * smoothstep(-7., -3., E));
    // High brushed wisps, then two banks of heaped cloud
    float w = fbm(vec2(p.x * 1.6 + iTime * .0016, p.y * 13. - p.x * 1.5));
    c = mix(c, mix(cLit, c, .25), .50 * smoothstep(.52, .78, w) * smoothstep(.66, .82, p.y));
    vec2 L = normalize((E > -5. ? SUN : MOON) - p + vec2(0., .22));
    vec4 k = heaps(p, .565, .55, 11.3, .30, .0011, L); c = mix(c, mix(k.rgb, skyH, .30), k.a * .95);
    k = heaps(p, .575, .80, 4.6, .40, .0021, L); c = mix(c, k.rgb, k.a);
    // The sun shines through thin edges
    c += up * .10 * exp(-r * 9.) * sunCol;
    return c;
}

// ---- land -----------------------------------------------------------------
const float WL = .40; // the waterline
float bump(float x, float c, float w) { x = (x - c) / w; return exp(-x * x); }
// A hillside: woods and meadows, lit from the sun, cloud shadows crossing.
vec3 hill(vec2 p, float top, float size, float haze, float wood, float seed) {
    vec2 q = p * size; q.y *= 1.35;
    float woods = smoothstep(.40, .56, fbm(p * vec2(4., 9.) + seed) + wood);
    vec2 cr = crowns(q + seed, clamp((SUN.x - p.x) * 4., -1., 1.));
    float lit = cr.x + .20 * (vn(q * 5.) - .5) + .16 * (cr.y - .5);
    float open = .30 + .55 * smoothstep(.10, .0, top - p.y) + .30 * vn(p * vec2(26., 80.));
    lit = mix(lit, open, 1. - woods);
    lit = .5 * smoothstep(.30, .50, lit) + .5 * smoothstep(.62, .86, lit);
    float cs = smoothstep(.42, .60, vn(vec2(p.x * 2.1 + iTime * .010, p.y * 3. + seed)));
    lit *= 1. - .55 * cs * smoothstep(8., 25., E);
    vec3 alb = mix(vec3(.60, .78, .34), mix(vec3(.17, .40, .25), vec3(.36, .60, .27), lit) * (.88 + .24 * cr.y), woods);
    alb *= .92 + .16 * vn(p * 7. + seed);
    vec3 c = alb * mix(shCol, sunCol, lit);
    vec3 air = mix(skyM, skyH, .55);
    // Mist lies at the foot of the hills when the sun is low.
    float mist = smoothstep(WL + .13, WL, p.y) * mix(.62, .20, smoothstep(6., 24., E));
    return mix(c, air, clamp(haze + mist * (.35 + haze), 0., .93));
}
float box(vec2 p, vec2 b) { p = abs(p) - b; return max(p.x, p.y); }
float cov(float d) { return smoothstep(PX, -PX, d); }
float seg(vec2 p, vec2 a, vec2 b) { p -= a; b -= a; return length(p - b * clamp(dot(p, b) / dot(b, b), 0., 1.)); }
void cottage(inout vec3 c, vec2 p) {
    vec2 h = (p - vec2(.335 * ASP, WL + .012)) / .92;
    if (abs(h.x) > .12 || h.y > .2 || h.y < -.02) return;
    float side = SUN.x > .335 * ASP ? 1. : -1.;
    float lamps = 1. - smoothstep(-4., 3., E);
    c = mix(c, vec3(.55, .36, .30) * mix(shCol, sunCol, .6), cov(box(h - vec2(.017, .052), vec2(.0036, .012))));
    float wall = box(h - vec2(0., .013), vec2(.030, .016));
    vec3 wc = vec3(.98, .92, .80) * mix(shCol, sunCol, .62 + .3 * side * sign(h.x + .004));
    c = mix(c, wc, cov(wall));
    // the lean-to
    c = mix(c, vec3(.90, .82, .68) * mix(shCol, sunCol, .55), cov(box(h - vec2(-.040, .006), vec2(.013, .010))));
    c = mix(c, vec3(.62, .30, .22) * mix(shCol, sunCol, .6), cov(max(abs(h.x + .040) - .016, abs(h.y - .0175 - (h.x + .040) * .22) - .0035)));
    // roof
    float slope = .058 - abs(h.x) * .02 - .0;
    float rf = max(max(h.y - .056, .025 - h.y), abs(h.x) - .038 + (h.y - .025) * .45);
    float tile = .90 + .16 * step(.5, fract(h.y * 190.)) * step(.3, vn(h * vec2(420., 190.)));
    c = mix(c, vec3(.86, .38, .25) * tile * mix(shCol, sunCol, .68 + .25 * smoothstep(.03, .055, h.y)), cov(rf));
    // door and windows, lit from dusk to dawn
    c = mix(c, vec3(.42, .28, .20) * mix(shCol, sunCol, .4), cov(box(h - vec2(.004, .0065), vec2(.0048, .0095))));
    float win = min(box(h - vec2(-.016, .0125), vec2(.0052, .0052)), box(h - vec2(.020, .0125), vec2(.0052, .0052)));
    vec3 lamp = mix(vec3(.36, .48, .56) * sunCol, vec3(1., .80, .42), lamps);
    c = mix(c, lamp, cov(win));
    vec2 wb = min(abs(h - vec2(-.016, .0125)), abs(h - vec2(.020, .0125)));
    c = mix(c, wc * .8, cov(win) * cov(min(wb.x, wb.y) - .0004));
    c += lamps * vec3(.55, .33, .10) * (exp(-length(h - vec2(-.016, .012)) * 60.) + exp(-length(h - vec2(.020, .012)) * 60.)) * .55;
}
// Round trees along the shore.
void shoreTrees(inout vec3 c, vec2 p) {
    float side;
    for (int i = 0; i < 9; i++) {
        float f = float(i), r = .016 + .017 * h11(f + 3.);
        float x = (i < 5 ? .245 + .028 * f + (i > 2 ? .055 : 0.) : .69 + .034 * (f - 5.) + .02 * h11(f)) * ASP;
        vec2 q = p - vec2(x, WL + r * 1.25 + .004);
        if (abs(q.x) > .06 || abs(q.y) > .08) continue;
        c = mix(c, vec3(.32, .24, .20) * shCol, cov(box(q + vec2(0., r), vec2(.0016, r * .7))));
        vec2 n = q / r; n.y *= i % 3 == 0 ? .62 : .92;
        side = clamp((SUN.x - x) * 5., -1., 1.);
        float b = puff(p * 62. + f) * .58 + puff(p * 150. + f) * .42;
        float d = length(n) - 1. - (b - .55) * .5;
        float v = .12 + dot(n, vec2(.45 * side, .75)) * .52 + b * .72;
        vec3 g = mix(vec3(.13, .34, .22), vec3(.45, .68, .28), .5 * smoothstep(.40, .50, v) + .5 * smoothstep(.72, .84, v));
        c = mix(c, g * mix(shCol, sunCol, .5 * smoothstep(.36, .46, v) + .5 * smoothstep(.70, .82, v)), smoothstep(PX * 2. / r, -PX * 2. / r, d));
    }
}
#if FORGE_LAYER
vec3 scene(vec2 p) {
    float u = p.x / ASP, n2 = vn(vec2(p.x * 30., 5.));
    vec3 c;
    // The ridges, far to near; only the nearest at this spot is painted.
    float y0 = .585 + .062 * bump(u, .50, .14) + .040 * bump(u, 1.02, .16) + .040 * bump(u, .06, .12) + .035 * (fbm(vec2(p.x * 3., 1.)) - .5) + .003 * n2;
    float y1 = .515 + .085 * bump(u, .86, .20) + .055 * bump(u, .18, .16) + .03 * bump(u, .45, .09) + .03 * (vn(vec2(p.x * 4., 9.)) - .5);
    float y2 = .395 + .115 * smoothstep(.52, 1., u) + .07 * bump(u, .98, .16) + .030 * bump(u, .24, .14) + .018 * (vn(vec2(p.x * 5., 19.)) - .5) + .012 * bump(u, .5, .2);
    float y3 = .385 + .33 * pow(max(1. - u / .40, 0.), 1.55) + .012 * (vn(vec2(p.x * 7., 29.)) - .5);
    if (p.y < y3 + .013 * puff(vec2(p.x * 30., 7.)) * smoothstep(.34, .2, u)) c = hill(p, y3, 34., .07, -.02, 23.);
    else if (p.y < y2 + .009 * puff(vec2(p.x * 44., 4.))) c = hill(p, y2, 50., .24, .02, 13.);
    else if (p.y < y1 + .006 * puff(vec2(p.x * 62., 1.))) c = hill(p, y1, 74., .50, .05, 3.);
    else if (p.y < y0) c = mix(mix(skyM, shCol * vec3(.62, .86, 1.05), .52), skyH, .15 + .5 * smoothstep(y0, y0 - .16, p.y)) + .02 * (fbm(p * vec2(26., 12.)) - .5);
    else c = sky(p);
    if (p.y > WL + .11) return c;
    // The strip of shore
    float y = WL + .014 * smoothstep(.47, .36, u) + .012 * smoothstep(.62, .74, u) + .002 * n2;
    if (p.y < y) c = mix(vec3(.66, .80, .38), vec3(.86, .78, .58), smoothstep(WL + .006, WL, p.y)) * mix(shCol, sunCol, .8);
    shoreTrees(c, p);
    cottage(c, p);
    return c;
}

void mainImage(out vec4 o, in vec2 f) {
    PX = .625 / iResolution.y; ASP = iResolution.x * PX;
    light();
    o = vec4(clamp(scene(vec2(f.x * PX, .375 + f.y * PX)), 0., 1.), 1.);
}
#else
const float LY = .375;                            // the layer shows from here up
vec3 scene(vec2 p) {
    vec2 u = vec2(p.x / ASP, (p.y - LY) / (1. - LY));
    return mix(texture(uLayerA, u).rgb, texture(uLayerB, u).rgb, uLayerMix);
}
// What moves too fast for the layer: smoke and birds.
void lively(inout vec3 c, vec2 p) {
    vec2 h = (p - vec2(.335 * ASP, WL + .012)) / .92;
    if (abs(h.x) < .12 && h.y > .0635 && h.y < .2) {
        float y = h.y - .062, x = h.x - .017 - .018 * sin(y * 34. - iTime * .5) * y * 9. - y * .28;
        c = mix(c, mix(cLit, skyH, .3), .42 * smoothstep(.004 + y * .10, .0, abs(x)) * smoothstep(.13, .0, y));
    }
    // Birds, by day
    if (E > 0. && abs(p.y - .75) < .07) for (int i = 0; i < 5; i++) {
        float f = float(i), t = iTime * .011 + .23;
        vec2 b = vec2(fract(t + f * .017) * 1.3 - .15, .73 + .018 * sin(f * 2.4) + .02 * sin(iTime * .13 + f)) * vec2(ASP, 1.);
        b = (p - b) / (.0085 + .002 * h11(f));
        float fl = .5 + .4 * sin(iTime * 5.5 + f * 1.9), ax = abs(b.x);
        c = mix(c, mix(shCol * .45, c, .25), smoothstep(.16, .04, abs(b.y - ax * fl + ax * ax * .45)) * step(ax, 1.));
    }
}
float bankY(float x) { float u = x / ASP; return .085 + .085 * smoothstep(.45, 1., u) + .045 * smoothstep(.32, .0, u) + .008 * sin(x * 7.); }
float gust(float x) { return .5 + .5 * sin(x * 2.3 - iTime * .55 + 1.5 * sin(x * .9 + iTime * .17)); }
// ---- people ---------------------------------------------------------------------
float tap(vec2 p, vec2 a, vec2 b, float ra, float rb) { p -= a; b -= a; float h = clamp(dot(p, b) / dot(b, b), 0., 1.); return length(p - b * h) - mix(ra, rb, h); }
float ell(vec2 p, vec2 r) { float k = length(p / r); return (k - 1.) * min(r.x, r.y) * mix(1., k, .3); }
vec2 rot(vec2 p, float a) { float s = sin(a), c = cos(a); return vec2(c * p.x + s * p.y, c * p.y - s * p.x); }
float ALPHA, SIZE;                                // of the figure being painted
void put(inout vec3 c, float d, vec3 col) { c = mix(c, col, ALPHA * smoothstep(PX / SIZE, -PX / SIZE, d)); }
vec3 paint(vec3 alb, float k) { return alb * mix(shCol, sunCol, k); }
// Two flat tones with a soft step, as cel paint; x runs over the shape, -1 to 1.
float cel(float x, float side) { return .42 + .52 * smoothstep(-.62, -.28, x * side); }
const vec3 SKIN = vec3(.98, .78, .62), HAIR = vec3(.30, .18, .13), STRAW = vec3(.97, .83, .50), CREAM = vec3(1., .97, .90);

// Hat in one hand, looking out over the lake; the wind has her skirt and hair.
void girl(inout vec3 c, vec2 q, float side) {
    if (q.x < -.5 || q.x > .62 || q.y < -.05 || q.y > 1.05) return;
    float w = gust(.45) , t = iTime;
    for (int i = 0; i < 2; i++) {
        float s = i == 0 ? -1. : 1.;
        put(c, tap(q, vec2(.034 * s, .30), vec2(.032 * s, .05), .026, .017), paint(SKIN * .96, cel(q.x - .034 * s, side)));
        put(c, tap(q, vec2(.032 * s, .055), vec2(.032 * s, .030), .021, .022), paint(CREAM, .6));
        put(c, ell(q - vec2(.036 * s, .010), vec2(.030, .020)), paint(vec3(.45, .26, .20), .5));
    }
    // the arm that hangs
    put(c, min(tap(q, vec2(-.068, .725), vec2(-.105, .60), .021, .017), tap(q, vec2(-.105, .60), vec2(-.092, .475), .017, .012)), paint(SKIN, cel(-.3, side)));
    // skirt
    float k = clamp((.60 - q.y) / .37, 0., 1.);
    float cx = (.03 + .125 * w) * pow(k, 1.5) + .013 * sin(q.y * 26. + t * 2.6) * k, hw = .054 + .098 * k + .018 * w * k;
    float hem = .235 + .016 * sin((q.x - cx) * 38. + t * 2.2) + .10 * w * max(q.x - cx, 0.);
    float d = max(abs(q.x - cx) - hw, max(q.y - .605, hem - q.y)) * .92, x = (q.x - cx) / hw;
    float fold = sin(x * 8. + 2. * k + .8 * sin(t * 1.4 + k * 3.));
    vec3 cloth = vec3(.90, .40, .30);
    put(c, d, paint(cloth, clamp(cel(x, side) + .13 * smoothstep(.1, .5, fold) - .20 * smoothstep(-.2, -.7, fold) * k, 0., 1.)));
    put(c, max(d, abs(q.y - hem - .035) - .006), paint(CREAM, cel(x, side)));
    // blouse
    hw = mix(.052, .070, smoothstep(.60, .74, q.y));
    d = max(abs(q.x) - hw, max(q.y - .755 + abs(q.x) * .30, .592 - q.y));
    put(c, d, paint(CREAM, cel(q.x / .07 + .12 * sin(q.y * 60.), side)));
    put(c, max(d, abs(q.y - .604) - .012), paint(vec3(.55, .26, .24), .6));
    // the arm that holds the hat
    put(c, min(tap(q, vec2(.066, .725), vec2(.150, .785), .022, .018), tap(q, vec2(.150, .785), vec2(.112, .890), .017, .013)), paint(SKIN, cel(.2, side)));
    put(c, tap(q, vec2(.058, .725), vec2(.098, .752), .032, .031), paint(CREAM, cel(.3, side)));
    put(c, tap(q, vec2(-.058, .725), vec2(-.082, .682), .031, .030), paint(CREAM, cel(-.3, side)));
    put(c, tap(q, vec2(0., .74), vec2(0., .80), .023, .023), paint(SKIN * .9, .3));
    // hair, down the back and off on the wind
    d = ell(q - vec2(0., .848), vec2(.076, .080));
    float tone = 0.;
    for (int k = 0; k < 4; k++) {
        float f = float(k), len = 1. - .10 * f, r0 = .048; vec2 a = vec2(-.026 + .017 * f, .82);
        for (int i = 1; i <= 7; i++) {
            float s = float(i) / 7.;
            vec2 b = vec2(-.030 + .021 * f + (.04 + (.17 + .030 * f) * w) * s * s, .82 - (.33 - .022 * f - .11 * w) * len * s + .015 * sin(s * 5. - t * 2.6 + f * .7) * s);
            float r1 = .048 * sqrt(1. - s * .985), e = tap(q, a, b, r0, r1);
            if (e < 0. && e < d + .02) tone = f;
            d = min(d, e); a = b; r0 = r1;
        }
    }
    float gl = smoothstep(.03, .0, abs(q.y - .775 + .25 * q.x + .005 * sin(q.x * 130.)));
    put(c, d, paint(HAIR * (.92 + .07 * tone + .55 * gl), cel(q.x * 8. + .2, side)));
    // straw hat
    vec2 h = rot(q - vec2(.004, .888), .10);
    // ribbon tails
    vec2 r0 = vec2(.07, .012);
    for (int i = 0; i < 2; i++) {
        float f = float(i); vec2 r1 = r0 + vec2(.07 + .05 * w, -.045 + .014 * sin(t * 3.2 + f)), r2 = r1 + vec2(.06 + .05 * w, -.012 - .03 * f + .024 * sin(t * 3.2 - 1.3 + f));
        put(c, min(tap(h, r0, r1, .008, .009), tap(h, r1, r2, .009, .011)), paint(vec3(.20, .36, .62), .75));
    }
    put(c, ell(h, vec2(.150, .036)), paint(STRAW * (.94 + .08 * sin(length(h * vec2(1., 4.)) * 190.)), cel(h.x * 5. + .3, side)));
    put(c, max(ell(h - vec2(0., .012), vec2(.082, .080)), -h.y - .004), paint(STRAW * (.95 + .07 * sin(h.y * 260.)), cel(h.x * 9., side)));
    put(c, max(ell(h - vec2(0., .012), vec2(.084, .082)), abs(h.y - .014 + h.x * h.x * 1.2) - .011), paint(vec3(.20, .36, .62), cel(h.x * 9., side)));
    put(c, ell(q - vec2(.110, .898), vec2(.017, .015)), paint(SKIN, .8));
}
void dog(inout vec3 c, vec2 q, float side) {
    if (abs(q.x) > .22 || q.y < -.03 || q.y > .42) return;
    vec3 fur = vec3(.93, .66, .38), pale = vec3(1., .94, .84);
    float wag = sin(iTime * 6.) * smoothstep(-.2, .6, sin(iTime * .5)), look = .012 * sin(iTime * .37);
    vec2 a = vec2(.05, .035), b = vec2(.115 + .010 * wag, .075), e = vec2(.120 + .035 * wag, .150);
    put(c, min(tap(q, a, b, .020, .022), tap(q, b, e, .022, .010)), paint(fur * 1.03, .75));
    float d = min(ell(q - vec2(0., .080), vec2(.078, .092)), ell(q - vec2(0., .150), vec2(.055, .085)));
    put(c, d, paint(fur, cel(q.x * 12., side)));
    put(c, ell(q - vec2(-.052, .012), vec2(.034, .015)), paint(pale, .6)); put(c, ell(q - vec2(.052, .012), vec2(.034, .015)), paint(pale, .6));
    vec2 h = q - vec2(look, .262);
    for (int i = 0; i < 2; i++) { float s = i == 0 ? -1. : 1.; vec2 u = h - vec2(.036 * s, .042); put(c, max(abs(u.x + .10 * s * u.y) * 1.0 + u.y * .48 - .027, -u.y - .02), paint(fur * .82, .55)); }
    put(c, ell(h, vec2(.061, .054)), paint(fur, cel(h.x * 14., side)));
    put(c, tap(q, vec2(-.040, .205), vec2(.040, .205), .010, .010), paint(vec3(.80, .22, .20), .7));
}
// Back against the old tree, deep in a book.
void reader(inout vec3 c, vec2 q) {
    if (q.x < -.55 || q.x > .28 || q.y < -.05 || q.y > .68) return;
    float t = iTime, nod = .010 * sin(t * .6);
    vec3 trou = vec3(.33, .40, .52), shirt = vec3(.96, .95, .90), vest = vec3(.36, .55, .42);
    // far leg stretched out, near knee up
    put(c, min(tap(q, vec2(0., .065), vec2(-.20, .075), .052, .040), tap(q, vec2(-.20, .075), vec2(-.375, .040), .038, .027)), paint(trou * .85, .30));
    put(c, min(ell(q - vec2(-.405, .055), vec2(.026, .044)), 9.), paint(vec3(.48, .29, .20), .4));
    put(c, max(tap(q, vec2(.005, .080), vec2(.075, .330), .076, .066), .16 - q.y), paint(shirt, .52 + .3 * smoothstep(.03, -.03, q.x - .03)));
    put(c, max(tap(q, vec2(.012, .085), vec2(.080, .325), .077, .067), -(q.x + .012 - q.y * .26) * step(.12, q.y)), paint(vest, .42));
    put(c, min(tap(q, vec2(.0, .070), vec2(-.150, .245), .056, .042), tap(q, vec2(-.150, .245), vec2(-.205, .045), .040, .028)), paint(trou, .45 + .4 * smoothstep(.0, .05, q.y - .10 + q.x * .9)));
    put(c, tap(q, vec2(-.205, .022), vec2(-.258, .016), .026, .020), paint(vec3(.48, .29, .20), .5));
    // the book on his knee, a page now and then
    vec2 b = rot(q - vec2(-.168, .335), -.30);
    put(c, max(abs(b.x) - .070, abs(b.y - abs(b.x) * .32) - .013), paint(vec3(.66, .24, .22), .6));
    put(c, max(abs(b.x) - .064, abs(b.y - .012 - abs(b.x) * .32) - .009), paint(CREAM, .85));
    float turn = fract(t / 11.), pg = smoothstep(.90, 1., turn);
    if (pg > 0.) { float an = mix(.4, 2.75, pg); put(c, tap(b, vec2(0., .014), vec2(cos(an), sin(an)) * .058 + vec2(0., .014), .003, .003), paint(CREAM, .95)); }
    // arm
    put(c, min(tap(q, vec2(.060, .325), vec2(-.020, .205), .036, .030), tap(q, vec2(-.020, .205), vec2(-.100, .285), .029, .021)), paint(shirt, .62));
    put(c, ell(q - vec2(-.116, .305), vec2(.021, .019)), paint(SKIN, .7));
    // head
    vec2 h = rot(q - vec2(.062, .478), -.18 + nod);
    put(c, tap(q, vec2(.072, .37), vec2(.066, .43), .027, .027), paint(SKIN * .9, .3));
    float face = min(ell(h, vec2(.074, .080)), ell(h - vec2(-.072, -.012), vec2(.014, .011)));
    put(c, face, paint(SKIN, .72));
    put(c, tap(h, vec2(-.052, .004), vec2(-.036, .001), .0035, .0035), paint(HAIR, .3));              // eyes down
    put(c, ell(h - vec2(-.040, -.022), vec2(.013, .007)), paint(vec3(1., .62, .52), .75));             // cheek
    put(c, tap(h, vec2(-.058, -.046), vec2(-.046, -.047), .003, .002), paint(vec3(.70, .35, .30), .5));
    float hair = max(ell(h - vec2(.012, .014), vec2(.086, .088)), -(h.x + .012 + .55 * (h.y - .046) * step(h.y, .046) - .75 * max(h.y - .046, 0.)));
    hair = min(hair, tap(h, vec2(-.022, .066), vec2(-.066, .030), .026, .007)); hair = min(hair, tap(h, vec2(-.006, .060), vec2(-.036, .022), .034, .008));
    hair = min(hair, tap(h, vec2(.02, .09), vec2(.055 + .006 * sin(t * 2.), .112), .014, .004));
    put(c, hair, paint(vec3(.22, .16, .16) * (1. + .5 * smoothstep(.6, .9, sin(h.x * 60. + h.y * 45.))), .5));
    put(c, ell(h - vec2(.012, -.008), vec2(.012, .017)), paint(SKIN * .95, .55));
}
// After dark: two of them on the grass by a lantern, looking at the stars.
void evening(inout vec3 c, vec2 q) {
    float fl = .92 + .08 * vn(vec2(iTime * 5., 3.)); vec2 lp = q - vec2(-.33, .085);
    c += ALPHA * fl * vec3(1., .56, .20) * (.36 * exp(-length(lp) * 5.5) + .5 * exp(-length(lp) * 26.));
    if (abs(q.x) > .5 || q.y < -.05 || q.y > .75) return;
    for (int i = 0; i < 2; i++) {
        float s = i == 0 ? -1. : 1.; vec2 u = q - vec2(.115 * s, 0.); float big = i == 0 ? 1. : 1.12; u /= big;
        vec3 cloth = i == 0 ? vec3(.90, .40, .30) : vec3(.36, .52, .60);
        float warm = (i == 0 ? .62 : .26) * fl;
        #define DARK(col, x) ((col) * (mix(shCol, sunCol, .5) + vec3(1., .55, .24) * warm * smoothstep(.05, -.10, x)))
        put(c, ell(u - vec2(.0, .055), vec2(i == 0 ? .145 : .115, .062)), DARK(i == 0 ? cloth : vec3(.30, .32, .40), u.x));
        put(c, tap(u, vec2(.0, .10), vec2(-.012 * s, .315), .076, .066), DARK(i == 0 ? CREAM : cloth, u.x));
        put(c, min(tap(u, vec2(.074 * s, .315), vec2(.128 * s, .19), .028, .022), tap(u, vec2(.128 * s, .19), vec2(.135 * s, .05), .021, .016)), DARK(i == 0 ? CREAM : cloth, u.x));
        vec2 h = u - vec2(-.030 * s, .465 + .004 * sin(iTime * .8 + s));
        put(c, tap(u, vec2(-.012 * s, .36), vec2(-.026 * s, .42), .026, .026), DARK(SKIN * .8, u.x));
        float hd = ell(h, vec2(.080, .083));
        if (i == 0) hd = min(hd, tap(u, vec2(.030, .45), vec2(.004 + .010 * sin(iTime * .7), .20), .068, .030));
        else hd = min(hd, tap(h, vec2(.01, .075), vec2(.045, .10), .016, .004));
        put(c, hd, DARK((i == 0 ? HAIR : vec3(.24, .18, .18)) * (1. + .5 * smoothstep(.6, .95, sin(u.x * 75. + 2. * sin(u.y * 12.)))), h.x));
    }
    put(c, max(abs(lp.x) - .030, abs(lp.y) - .042), vec3(1., .80, .42) * fl);
    put(c, max(abs(lp.x) - .036, abs(abs(lp.y) - .046) - .008), vec3(.16, .13, .14));
    put(c, max(abs(abs(lp.x) - .028) - .004, abs(lp.y) - .046), vec3(.16, .13, .14));
    put(c, abs(length(lp - vec2(0., .054)) - .026) - .004 + 9. * step(lp.y, .052), vec3(.16, .13, .14));
}
// Far figures on the other shore; called again for their reflection.
void stroller(inout vec3 c, vec2 q, float dir, vec3 cloth, float phase) {
    if (abs(q.x) > .7 || q.y < -.05 || q.y > 1.5) return;
    float st = phase < 0. ? .45 : sin(iTime * 3.4 + phase); q.y -= .015 * abs(st);
    put(c, tap(q, vec2(.0, .40), vec2(.10 * st, .03), .045, .035), paint(vec3(.35, .26, .26), .5));
    put(c, tap(q, vec2(.0, .40), vec2(-.10 * st, .03), .045, .035), paint(vec3(.35, .26, .26), .3));
    float k = clamp((.72 - q.y) / .46, 0., 1.);
    put(c, max(abs(q.x + .03 * k * dir) - .07 - .10 * k, max(q.y - .74, .25 - q.y)), paint(cloth, .55 + .35 * step(0., q.x * (SUN.x - .5 * ASP))));
    put(c, tap(q, vec2(.0, .70), vec2(.13 * dir, .52 + .03 * st), .035, .030), paint(SKIN, .7));
    put(c, ell(q - vec2(.0, .86), vec2(.095, .105)), paint(SKIN, .75));
    put(c, max(ell(q - vec2(-.015 * dir, .885), vec2(.108, .108)), .5 * (q.x * dir - .035)), paint(HAIR, .6));
}
void farFolk(inout vec3 c, vec2 p) {
    float day = smoothstep(-1., -.85, E);
    if (day <= 0. || p.y > .62 || p.x < .40 * ASP || p.x > .72 * ASP) return;
    // A woman with a parasol and a small one, along the water and back
    float t = iTime * .012, tri = abs(fract(t) * 2. - 1.), dir = fract(t) < .5 ? -1. : 1.;
    vec2 at = vec2(mix(.435, .560, smoothstep(.02, .98, tri)) * ASP, WL + .0035);
    ALPHA = day; SIZE = .034; vec2 q = (p - at) / SIZE;
    stroller(c, q, dir, vec3(.93, .90, .98), 0.);
    put(c, tap(q, vec2(.10 * dir, .55), vec2(.02 * dir, 1.22), .014, .014), paint(vec3(.4, .3, .25), .5));
    vec2 u = rot(q - vec2(.02 * dir, 1.10), .12 * dir);
    put(c, max(ell(u, vec2(.36, .24)), -u.y + .03 * cos(u.x * 26.)), paint(mix(vec3(.96, .55, .55), CREAM, step(.0, sin(u.x * 17.))), .60 + .35 * smoothstep(0., .2, u.y)));
    SIZE = .021; stroller(c, (p - at + vec2(.022 * dir, 0.)) / SIZE, dir, vec3(.98, .80, .34), 1.6);
    // A child with a kite
    vec2 k = vec2(.622 * ASP, WL + .004);
    vec2 kite = vec2(.652 * ASP + .020 * sin(iTime * .31) + .006 * sin(iTime * 1.1), .545 + .018 * sin(iTime * .43 + 1.));
    SIZE = .024; q = (p - k) / SIZE;
    if (abs(q.x) < .7 && q.y < 1.3) {
        stroller(c, vec2(q.x, q.y), 1., vec3(.34, .60, .82), -1.);
        put(c, tap(q, vec2(.02, .68), vec2(.22, .92), .035, .028), paint(SKIN, .8));
    }
    SIZE = 1.;
    vec2 h = k + vec2(.0053, .022), l = p - h, dv = kite - h; float s = clamp(dot(l, dv) / dot(dv, dv), 0., 1.);
    ALPHA = day * .75; put(c, length(l - dv * s + vec2(0., .012 * s * (1. - s) * 4.)) - .00055, paint(CREAM, .8)); ALPHA = day;
    u = rot(p - kite, -.45 + .16 * sin(iTime * .9));
    for (int i = 0; i < 4; i++) { float f = float(i) + 1.; vec2 b = u + vec2(.0030 * sin(iTime * 3. - f * 1.1) * f * .6, .013 + f * .0068); put(c, max(abs(b.x) - .0030, abs(b.y) - .0014 - abs(b.x) * .5), paint(i % 2 == 0 ? vec3(.98, .80, .34) : vec3(.95, .95, .92), .9)); }
    float d = abs(u.x) * 1.35 + abs(u.y - (u.y > 0. ? 0. : 0.)) * (u.y > 0. ? 1.35 : .85) - .0125;
    put(c, d * .7, paint(u.x * u.y > 0. ? vec3(.93, .30, .24) : vec3(.98, .62, .28), .95));
}
void nearFolk(inout vec3 c, vec2 p) {
    float day = smoothstep(-5.15, -5., E), eve = smoothstep(-6., -6.15, E) * smoothstep(12., 12.1, uHour) * smoothstep(23.01, 23., uHour);
    float side = clamp((SUN.x / ASP - .24) * 9., -1., 1.);
    vec2 at = vec2(.232 * ASP, 0.); at.y = bankY(at.x) - .034;
    if (day > 0.) {
        SIZE = .205; ALPHA = day; vec2 q = (p - at) / SIZE;
        dog(c, q + vec2(.27, .0), side); girl(c, q, side);
    }
    if (eve > 0.) { SIZE = .185; ALPHA = eve; evening(c, (p - at) / SIZE); }
    float rd = smoothstep(3., 3.15, E);
    vec2 r0 = vec2(ASP - 1.7778 + 1.676, 0.); r0.y = bankY(r0.x) - .024;
    if (rd > 0.) { SIZE = .190; ALPHA = rd; reader(c, (p - r0) / SIZE); }
}

// ---- water ------------------------------------------------------------------
vec3 water(vec2 p) {
    float d = WL - p.y, z = .035 / (d + .02);        // z: how far away
    float t = iTime * .35;
    vec2 q = vec2(p.x * (1.2 + z * 1.2), z * 26.);
    float r = vn(q * vec2(3., 1.) + vec2(t * .5, t)) + .5 * vn(q * vec2(7., 2.3) - vec2(t * .8, -t * 1.3)) - .75;
    vec2 m = vec2(p.x + r * .030 * smoothstep(0., .12, d), WL + d * 1.04 + r * .035 * smoothstep(0., .10, d) + .001);
    vec3 c = scene(m);
    farFolk(c, m);
    vec3 deep = mix(skyT, vec3(.10, .42, .46) * sunCol, .42);
    c = mix(c, deep, .16 + .40 * smoothstep(.0, .34, d));
    // Painted streaks of sky light
    float s = vn(vec2(p.x * 5. + t * .25, z * 60. + t * .6)) * vn(vec2(p.x * 17. - t * .2, z * 95.));
    c = mix(c, mix(skyH, skyM, .35), .42 * smoothstep(.46, .62, s) * smoothstep(.01, .06, d));
    float zl = 34. * log(d + .05);
    // Glitter under the sun, and the moon
    float gl = smoothstep(.56, .70, vn(vec2(p.x * 46., zl + iTime * .9)) * .6 + .4 * vn(vec2(p.x * 95. + iTime, zl * 1.9)) + .06);
    float w = .025 + d * .26;
    c += sunCol * gl * .55 * exp(-pow((p.x - SUN.x) / w, 2.)) * smoothstep(-2., 3., E);
    c += vec3(.55, .62, .78) * gl * .55 * MOONLIT * NIGHT * exp(-pow((p.x - MOON.x) / w, 2.));
    c = mix(c, mix(skyH, cLit, .5), .55 * smoothstep(.0035, .0, abs(d - .0012)));
    return c;
}
void boat(inout vec3 c, vec2 p) {
    vec2 b = p - vec2(.565 * ASP + .006 * sin(iTime * .10), .335 + .0012 * sin(iTime * .7));
    if (abs(b.x) > .08 || abs(b.y) > .10) return;
    b = mat2(1., .018 * sin(iTime * .6), -.018 * sin(iTime * .6), 1.) * b;
    float side = SUN.x > .565 * ASP ? 1. : -1.;
    for (int k = 0; k < 2; k++) {
        vec2 q = b; float a = 1.;
        if (k == 0) { q.y = -q.y - .004; q.x += .0022 * sin(q.y * 240. + iTime * 1.6); a = .42 * smoothstep(.085, .01, q.y); }
        float hull = max(max(q.y - .0065 - q.x * q.x * 3., -q.y - .005), abs(q.x) - .030 - q.y * .7);
        float jib = max(max(-(q.x - .003), .014 - q.y), (q.x - .003) * 2.7 + q.y - .062);
        float mainS = max(max(q.x + .001, .012 - q.y), -q.x * 2.25 + q.y - .080);
        vec3 hc = mix(vec3(.55, .30, .20), vec3(.96, .92, .84), step(.0035, q.y)) * mix(shCol, sunCol, .7);
        c = mix(c, vec3(.35, .24, .18) * shCol, a * cov(box(q - vec2(.001, .042), vec2(.0009, .042))));
        c = mix(c, vec3(1., .97, .90) * mix(shCol, sunCol, .75 + .25 * side), a * cov(jib));
        c = mix(c, vec3(1., .97, .90) * mix(shCol, sunCol, .75 - .20 * side), a * cov(mainS));
        ALPHA = a; SIZE = 1.;
        put(c, tap(q, vec2(-.0185, .006), vec2(-.0175, .0185), .0052, .0040), paint(vec3(.24, .40, .66), .75));
        put(c, tap(q, vec2(-.0165, .0170), vec2(-.0085, .0095), .0019, .0015), paint(SKIN, .8));
        put(c, length(q - vec2(-.0172, .0258)) - .0043, paint(SKIN, .8));
        put(c, max(ell(q - vec2(-.0174, .0275), vec2(.0078, .0016)), -9.), paint(STRAW, .85));
        put(c, max(ell(q - vec2(-.0174, .0278), vec2(.0044, .0042)), .0274 - q.y), paint(STRAW, .85));
        c = mix(c, hc, a * cov(hull));
        if (E < 0.) c += a * smoothstep(0., -6., E) * vec3(1., .60, .24) * (.8 * exp(-length(q - vec2(.020, .013)) * 420.) + .22 * exp(-length(q - vec2(.020, .013)) * 60.));
    }
}

// ---- the near bank ------------------------------------------------------------
void meadow(inout vec3 c, vec2 p, int from, int to) {
    float top = bankY(p.x);
    if (p.y > top + .085) return;
    for (int l = from; l < to; l++) {
        float f = float(l), k = f / 5.;
        float dens = mix(105., 38., k), hgt = mix(.030, .070, k), y0 = top - k * (top + .045) + .016 * (vn(vec2(p.x * 7., f * 9.)) - .5) * step(.5, f);
        // The turf the blades stand in
        float body = y0 + .004 * vn(vec2(p.x * 40., f));
        vec3 dark = mix(vec3(.30, .54, .24), vec3(.10, .31, .19), k), lite = mix(vec3(.72, .86, .38), vec3(.42, .66, .27), k);
        float wind = gust(p.x + f * .13);
        if (p.y < body) c = mix(dark, lite, .30 * vn(p * 20.) + .25 * wind * (1. - k)) * mix(shCol, sunCol, .45);
        if (p.y > y0 + hgt * 1.3 || p.y < y0 - .02) continue;
        float cx = p.x * dens + f * 17.3, id = floor(cx);
        for (int j = -2; j <= 2; j++) {
            float i = id + float(j), h = h11(i + f * 91.7), hh = hgt * (.45 + .75 * h);
            float v = (p.y - y0 + .012) / hh;
            if (v < 0. || v > 1.) continue;
            float lean = (h11(i * 1.7 + f) - .5) * 1.5 + (.35 + 1.25 * wind) + .18 * sin(iTime * 2.1 + i);
            float x = (cx - i - .5 - lean * v * v * dens * hh * .55) / dens;
            float w = mix(.0024, .0052, k) * (1. - v * v);
            float a = smoothstep(PX * .8, -PX * .8, abs(x) - w * .5) * smoothstep(.0, .45, v);
            float s = clamp(v * .85 + .45 * (wind - .4) * v, 0., 1.);
            c = mix(c, mix(dark, lite * (.85 + .3 * h), s) * mix(shCol, sunCol, .25 + .75 * s), a);
        }
        // Flowers
        if (l > 0 && l < 5) {
            float fd = dens * .16, fx = p.x * fd + f * 5.1, i = floor(fx), h = h11(i * 3.1 + f * 7.7);
            if (h > .42) {
                float hh = hgt * (.55 + .6 * h11(i + f)), sway = (.012 + .020 * wind) * hh / .06;
                vec2 q = p - vec2((i + .25 + .5 * h) / fd - f * 5.1 / fd + sway, y0 + hh);
                float r = mix(.0032, .0068, k), an = atan(q.y, q.x);
                float dd = length(q * vec2(1., 1.25)) - r * (.80 + .22 * cos(an * 5. + h * 9.));
                vec3 fc = h > .80 ? vec3(.98, .55, .60) : h > .64 ? vec3(1., .84, .32) : vec3(1., .98, .94);
                c = mix(c, fc * mix(shCol, sunCol, .85), smoothstep(PX, -PX, dd));
                c = mix(c, vec3(.95, .68, .20) * mix(shCol, sunCol, .8), smoothstep(PX, -PX, length(q) - r * .30));
            }
        }
    }
}
// The old tree leaning in from the right.
vec4 tree(vec2 p) {
    vec2 q = p - vec2(ASP - 1.7778, 0.);          // hangs on the right edge of any screen
    if (q.x < 1.36) return vec4(0.);
    q.x += .004 * sin(iTime * .5 + p.y * 3.) * smoothstep(.2, .9, p.y);
    vec2 L = normalize((E > -4. ? SUN : uMoon.y > 0. ? MOON : vec2(.4 * ASP, 1.2)) - p + vec2(0., .5));
    vec4 o4 = vec4(0.);
    for (int i = 8; i >= 0; i--) {
        float f = float(i);
        vec2 o = i == 0 ? vec2(1.80, .97) : i == 1 ? vec2(1.62, .955) : i == 2 ? vec2(1.75, .84) : i == 3 ? vec2(1.60, .80) : i == 4 ? vec2(1.50, .885)
               : i == 5 ? vec2(1.70, .715) : i == 6 ? vec2(1.555, .685) : i == 7 ? vec2(1.80, .66) : vec2(1.47, .79);
        float r = i < 3 ? .125 : i == 8 ? .042 : i == 6 ? .055 : .085;
        vec2 s = q - o - .003 * vec2(sin(iTime * .8 + f), cos(iTime * .6 + f * 2.)), n = s / r; n.y *= 1.25;
        if (dot(n, n) > 1.8) continue;
        vec2 lp = q * 34. + f * 3.7 + .10 * sin(iTime * .9 + q.yx * 20.);
        float b = puff(lp) * .54 + puff(lp * 2.6) * .30 + puff(lp * 6.1) * .16;
        float a = smoothstep(PX / r, -PX / r, length(n) - 1. - (b - .55) * .75);
        if (a <= 0.) continue;
        float v = .42 + .42 * dot(n, L) + (b - .5) * .85;
        float k = .5 * smoothstep(.28, .44, v) + .5 * smoothstep(.62, .84, v);
        vec3 g = mix(vec3(.09, .27, .19), vec3(.50, .73, .29), k) * mix(shCol, sunCol, k);
        o4 += (1. - o4.a) * vec4(g * a, a);
        if (o4.a > .99) return o4;
    }
    float d = seg(q, vec2(1.745, .08), vec2(1.732, .34)) - mix(.036, .026, smoothstep(.1, .34, q.y)) - .035 * smoothstep(.22, .09, q.y) - .004 * vn(q * vec2(30., 9.));
    d = min(d, seg(q, vec2(1.732, .34), vec2(1.715, .55)) - mix(.026, .018, smoothstep(.34, .55, q.y)));
    d = min(d, seg(q, vec2(1.727, .44), vec2(1.665, .575)) - .011);
    d = min(d, seg(q, vec2(1.665, .575), vec2(1.60, .70)) - .008);
    d = min(d, seg(q, vec2(1.727, .52), vec2(1.74, .8)) - .016);
    d = min(d, seg(q, vec2(1.672, .56), vec2(1.55, .66)) - .005);
    float a = cov(d) * (1. - o4.a);
    float bark = .72 + .5 * vn(vec2(q.x * 150. + 6. * vn(q * 9.), q.y * 12.)), rim = smoothstep(-.012, -.002, d) * step(q.x, 1.735);
    vec3 b = vec3(.42, .31, .25) * bark * mix(shCol, sunCol, .30 + .5 * rim);
    b = mix(b, vec3(.24, .36, .18) * shCol, .45 * smoothstep(.55, .7, vn(q * vec2(40., 22.))) * smoothstep(.4, .15, q.y));
    return o4 + vec4(b * a, a);
}

void mainImage(out vec4 o, in vec2 f) {
    PX = 1. / iResolution.y; ASP = iResolution.x / iResolution.y;
    vec2 p = f * PX;
    light();
    vec3 c; vec4 tr = tree(p);
    if (p.y < bankY(p.x) - .004 || tr.a > .99) c = vec3(0.);     // the meadow or the tree covers it
    else if (p.y > WL) { c = scene(p); lively(c, p); farFolk(c, p); }
    else { c = water(p); boat(c, p); }
    c = c * (1. - tr.a) + tr.rgb;
    meadow(c, p, 0, 2);
    nearFolk(c, p);
    meadow(c, p, 2, 6);
    // Fireflies, on dark evenings
    if (NIGHT > .01 && p.y < .42) for (int i = 0; i < 16; i++) {
        float n = float(i), t = iTime * .07 + n * 7.;
        vec2 b = vec2((h11(n) + .05 * sin(t * 1.7 + n)) * ASP, .06 + .24 * h11(n + 40.) + .025 * sin(t * 2.9));
        float e = length(p - b), on = smoothstep(.1, .8, sin(iTime * (.5 + .5 * h11(n + 9.)) + n * 2.));
        c += NIGHT * on * (vec3(.95, 1., .50) * exp(-e * 420.) + vec3(.30, .38, .10) * exp(-e * 60.) * .5);
    }
    // Paper, and a breath of warm air from the sun
    c *= .985 + .030 * vn(f * .55) * vn(f * .11 + 3.);
    c = mix(vec3(dot(c, vec3(.3, .59, .11))), c, 1.06);
    o = vec4(clamp(c, 0., 1.), 1.);
}
#endif
