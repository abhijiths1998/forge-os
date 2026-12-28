/* Night Parcel: a courier in a guarded town at night. Pick up every parcel and
 * get out of the gate without being seen. Sneak, stay out of the lamp beams,
 * and throw a pebble to send a watchman the wrong way. */
#include "../../common/arcade.h"

#define GW 24
#define GH 15
#define T 40
#define NLEV 6
#define MAXG 6

/* # wall   s start   p parcel   x gate */
static const struct {
    const char *name, *map[GH];
    int nguard;
    struct { int n, wp[6][2]; } g[MAXG];
} LEV[NLEV] = {
    {"THE MILL YARD",
     {"########################", "#s.....................#", "#......................#", "#...####.......####....#", "#...####.......####....#",
      "#......................#", "#...........p..........#", "#......................#", "#......................#", "#...####.......####....#",
      "#...####.......####....#", "#......................#", "#..p...................#", "#.....................x#", "########################"},
     1, {{2, {{4, 7}, {19, 7}}}}},
    {"FISH MARKET",
     {"########################", "#s....#........#......p#", "#.....#........#.......#", "#.....#..####..#..###..#", "#........#.....#..###..#",
      "#..###...#.............#", "#..###...#......####...#", "#..............p#......#", "#####..#####....#..##..#", "#..........#.......##..#",
      "#..####....#...........#", "#..#p......#....#####..#", "#..####.........#......#", "#.....................x#", "########################"},
     2, {{2, {{8, 2}, {8, 7}}}, {4, {{12, 9}, {21, 9}, {21, 12}, {12, 12}}}}},
    {"TWO LANES",
     {"########################", "#s.....................#", "#.####.####.####.####..#", "#.#p...#........#....#.#", "#.#....#...##...#....#.#",
      "#.####.#...##...#.####.#", "#......................#", "#.####.####..####.####.#", "#......................#", "#.####.#...##...#.####.#",
      "#.#....#...##...#....#.#", "#.#..p.#........#..p.#.#", "#.####.####.####.#####.#", "#.....................x#", "########################"},
     3, {{2, {{2, 6}, {21, 6}}}, {2, {{21, 8}, {2, 8}}}, {2, {{9, 13}, {20, 13}}}}},
    {"THE GARDENS",
     {"########################", "#s.........#..........p#", "#..##..##..#..##..##...#", "#..##..##.....##..##...#", "#......................#",
      "#..##..##..p..##..##...#", "#..##..##.....##..##...#", "#..........#...........#", "#####..#########..######", "#..........#...........#",
      "#..##..##..#..##..##...#", "#p.##..##.....##..##...#", "#......................#", "#..........#..........x#", "########################"},
     4, {{2, {{5, 4}, {18, 4}}}, {2, {{14, 7}, {21, 7}}}, {4, {{13, 9}, {21, 9}, {21, 12}, {13, 12}}}, {2, {{6, 12}, {6, 9}}}}},
    {"BONDED STORE",
     {"########################", "#s....#....p....#.....p#", "#.....#.........#......#", "#.....#..#####..#..##..#", "#.....#..#...#.....##..#",
      "#........#...#..#......#", "###..###.##.##..####..##", "#......................#", "##..#####.##.#####..####", "#.....#......#.........#",
      "#..#..#..##..#..#####..#", "#..#.....#p.....#......#", "#..####..##..#..#..###.#", "#p...........#.....#x..#", "########################"},
     5, {{2, {{2, 7}, {21, 7}}}, {2, {{11, 1}, {11, 2}}}, {4, {{7, 2}, {15, 2}, {15, 5}, {7, 5}}}, {2, {{17, 9}, {22, 9}}}, {2, {{6, 13}, {12, 13}}}}},
    {"THE TOWN HALL",
     {"########################", "#s...........#........p#", "#.##.##.##...#..##.##..#", "#.#.....##......#...#..#", "#.#..p..##...#..#...#..#",
      "#.##.##.##...#..##.##..#", "#......................#", "####..####.##.####..####", "#......................#", "#..##.##..#..#..##.##..#",
      "#..#...#..#..#..#...#..#", "#..#.p.#..........#p#..#", "#..##.##..####..##.##..#", "#p........#..x.........#", "########################"},
     6, {{2, {{2, 6}, {21, 6}}}, {2, {{21, 8}, {2, 8}}}, {2, {{10, 1}, {10, 6}}}, {2, {{14, 13}, {22, 13}}}, {2, {{12, 8}, {12, 11}}}, {2, {{22, 2}, {22, 10}}}}},
};
static struct { float x, y, dir, see, wait, look; int wp; float tx, ty; bool curious; } G[MAXG];
static struct { float x, y, fx, fy; } me;
static char map[GH][GW + 1];
static int level, lives, parcels, total, pebbles, nguard;
static float done_t, caught_t, noise_t, noise_x, noise_y, step_t, heat, level_t;

static char at(int x, int y) { return x < 0 || y < 0 || x >= GW || y >= GH ? '#' : map[y][x]; }
static bool solid(float x, float y) { return at((int)(x / T), (int)(y / T)) == '#'; }
/* the walls stop sight */
static float sight(float x, float y, float ang, float range) {
    float c = cosf(ang), s = sinf(ang);
    for (float d = 4; d < range; d += 4)
        if (solid(x + c * d, y + s * d)) return d;
    return range;
}
static float wrap(float a) {
    while (a > 3.14159265f) a -= TAU;
    while (a < -3.14159265f) a += TAU;
    return a;
}
static void places(void) {
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (LEV[level].map[y][x] == 's') { me.x = x * T + T / 2.0f; me.y = y * T + T / 2.0f; }
    me.fx = 1; me.fy = 0;
    for (int i = 0; i < nguard; i++) {
        G[i] = (__typeof__(G[0])){.x = LEV[level].g[i].wp[0][0] * T + T / 2.0f, .y = LEV[level].g[i].wp[0][1] * T + T / 2.0f, .wp = 1};
        G[i].dir = atan2f((float)(LEV[level].g[i].wp[1][1] - LEV[level].g[i].wp[0][1]), (float)(LEV[level].g[i].wp[1][0] - LEV[level].g[i].wp[0][0]));
    }
}
static void begin(int n) {
    level = n;
    A.level = n + 1;
    nguard = LEV[n].nguard;
    total = 0;
    for (int y = 0; y < GH; y++) {
        memcpy(map[y], LEV[n].map[y], GW + 1);
        for (int x = 0; x < GW; x++) total += map[y][x] == 'p';
    }
    parcels = 0;
    pebbles = 3;
    done_t = caught_t = noise_t = level_t = 0;
    places();
    banner(LEV[n].name);
}
static void reset(int mode) {
    lives = mode ? 1 : 4;
    begin(0);
}
/* a body of radius r moving, kept out of the walls */
static void slide(float *x, float *y, float dx, float dy, float r) {
    float nx = *x + dx;
    if (!solid(nx + (dx > 0 ? r : -r), *y - r * 0.8f) && !solid(nx + (dx > 0 ? r : -r), *y + r * 0.8f)) *x = nx;
    float ny = *y + dy;
    if (!solid(*x - r * 0.8f, ny + (dy > 0 ? r : -r)) && !solid(*x + r * 0.8f, ny + (dy > 0 ? r : -r))) *y = ny;
}
/* the next tile towards a place, round the walls */
static bool toward(int sx, int sy, int tx, int ty, int *ox, int *oy) {
    static int from[GW * GH], q[GW * GH];
    memset(from, -1, sizeof from);
    int head = 0, tail = 0, goal = ty * GW + tx, start = sy * GW + sx;
    q[tail++] = goal;
    from[goal] = goal;
    static const int D[4][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};
    while (head < tail) {
        int s = q[head++];
        if (s == start) { *ox = from[s] % GW; *oy = from[s] / GW; return true; }
        for (int d = 0; d < 4; d++) {
            int x = s % GW + D[d][0], y = s / GW + D[d][1];
            if (at(x, y) != '#' && from[y * GW + x] < 0) { from[y * GW + x] = s; q[tail++] = y * GW + x; }
        }
    }
    return false;
}
static float range_now(void) { return (4.6f + level * 0.25f) * T; }
static void guard(int i, float dt, bool sneaking) {
    float speed = 48 + level * 5.0f;
    float dx = me.x - G[i].x, dy = me.y - G[i].y, d = hypotf(dx, dy), ang = atan2f(dy, dx);
    float range = range_now() * (sneaking ? 0.8f : 1);
    bool seen = d < range && fabsf(wrap(ang - G[i].dir)) < 0.56f && sight(G[i].x, G[i].y, ang, d) >= d - 6;
    seen = seen || d < 24;
    if (seen) {
        G[i].see += dt * (d < 90 ? 4.0f : 1.6f + level * 0.15f);
        G[i].dir += wrap(ang - G[i].dir) * clampf(dt * 8, 0, 1);
        return;
    }
    G[i].see = fmaxf(0, G[i].see - dt * 0.7f);
    if (G[i].wait > 0) {
        G[i].wait -= dt;
        G[i].dir += sinf(level_t * 3 + i) * dt * 1.6f;
        return;
    }
    int n = LEV[level].g[i].n;
    float gx = G[i].curious ? G[i].tx : LEV[level].g[i].wp[G[i].wp][0] * T + T / 2.0f;
    float gy = G[i].curious ? G[i].ty : LEV[level].g[i].wp[G[i].wp][1] * T + T / 2.0f;
    if (hypotf(gx - G[i].x, gy - G[i].y) < 3) {
        if (G[i].curious) { G[i].curious = false; G[i].wait = 2.2f; }
        else { G[i].wp = (G[i].wp + 1) % n; G[i].wait = 0.8f; }
        return;
    }
    int cx = (int)(G[i].x / T), cy = (int)(G[i].y / T), nx = cx, ny = cy;
    float px = gx, py = gy;
    if (toward(cx, cy, (int)(gx / T), (int)(gy / T), &nx, &ny) && (nx != (int)(gx / T) || ny != (int)(gy / T))) {
        px = nx * T + T / 2.0f;
        py = ny * T + T / 2.0f;
    }
    float want = atan2f(py - G[i].y, px - G[i].x);
    G[i].dir += wrap(want - G[i].dir) * clampf(dt * 7, 0, 1);
    float m = fminf(speed * (G[i].curious ? 1.4f : 1) * dt, hypotf(px - G[i].x, py - G[i].y));
    G[i].x += cosf(want) * m;
    G[i].y += sinf(want) * m;
}
static void noise(float x, float y, float reach) {
    noise_x = x;
    noise_y = y;
    noise_t = 0.7f;
    for (int i = 0; i < nguard; i++)
        if (hypotf(G[i].x - x, G[i].y - y) < reach) {
            G[i].curious = true;
            G[i].tx = (int)(x / T) * T + T / 2.0f;
            G[i].ty = (int)(y / T) * T + T / 2.0f;
            G[i].wait = 0.5f;
        }
}
static void step(float dt, const In in[2]) {
    if (noise_t > 0) noise_t -= dt;
    if (done_t > 0) {
        done_t -= dt;
        if (done_t > 0) return;
        if (level + 1 >= NLEV) game_over("EVERY PARCEL DELIVERED");
        else begin(level + 1);
        return;
    }
    if (caught_t > 0) {
        caught_t -= dt;
        if (caught_t > 0) return;
        if (--lives <= 0) game_over("CAUGHT");
        else places();
        return;
    }
    level_t += dt;
    const In *c = &in[0];
    bool sneaking = c->b || c->x || c->lb;
    float mx = c->mx, my = c->my, l = hypotf(mx, my);
    if (l > 1) { mx /= l; my /= l; l = 1; }
    if (l > 0.2f) {
        me.fx = mx / l;
        me.fy = my / l;
        float sp = sneaking ? 62 : 132;
        slide(&me.x, &me.y, mx * sp * dt, my * sp * dt, 11);
        step_t += dt;
        if (step_t > (sneaking ? 0.55f : 0.28f)) {
            step_t = 0;
            tone(sneaking ? 90 : 150, 60, 40, WV_NOISE, sneaking ? 0.03f : 0.08f, 0);
            /* running feet are heard close by */
            if (!sneaking) noise(me.x, me.y, 1.7f * T);
        }
    }
    if ((c->a_hit || c->rb_hit) && pebbles > 0) {
        pebbles--;
        float ang = atan2f(me.fy, me.fx), d = sight(me.x, me.y, ang, 5 * T) - 14;
        float x = me.x + cosf(ang) * d, y = me.y + sinf(ang) * d;
        noise(x, y, 7 * T);
        tone(1800, 500, 90, WV_SQUARE, 0.15f, 220);
        burst(x, y, 10, 90, RGB(190, 200, 220));
    }
    heat = 0;
    for (int i = 0; i < nguard; i++) {
        guard(i, dt, sneaking);
        heat = fmaxf(heat, G[i].see);
    }
    if (heat > 0.05f) gp_rumble_to(0, clampf(heat * 0.35f, 0, 0.35f), 60);
    if (heat >= 1) {
        caught_t = 1.4f;
        A.shake = 0.3f;
        banner("SEEN!");
        tone(300, 80, 500, WV_SQUARE, 0.25f, 0);
        gp_rumble_to(0, 1, 400);
        return;
    }
    int tx = (int)(me.x / T), ty = (int)(me.y / T);
    if (at(tx, ty) == 'p') {
        map[ty][tx] = '.';
        parcels++;
        A.score += 300;
        tone(660, 1320, 160, WV_TRI, 0.3f, 0);
        burst(me.x, me.y, 24, 160, RGB(255, 214, 110));
    }
    if (at(tx, ty) == 'x' && parcels == total) {
        A.score += 1000 + (int)fmaxf(0, 90 - level_t) * 10 + pebbles * 100;
        done_t = 1.4f;
        banner("AWAY CLEAN");
        tone(523, 1046, 400, WV_TRI, 0.3f, 0);
    }
}
static void cone(float x, float y, float dir, float range, Col c, int a) {
    SDL_FPoint p[26];
    p[0] = (SDL_FPoint){x, y};
    for (int k = 0; k <= 24; k++) {
        float ang = dir - 0.56f + 1.12f * k / 24, d = sight(x, y, ang, range);
        p[k + 1] = (SDL_FPoint){x + cosf(ang) * d, y + sinf(ang) * d};
    }
    poly(p, 26, c, a);
}
static void draw(void) {
    backdrop(RGB(16, 22, 42), RGB(20, 26, 48));
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            float px = x * T, py = y * T;
            char c = map[y][x];
            if (c != '#' && (x * 7 + y * 13) % 5 == 0) rect(px + 8, py + 12, 9, 4, RGB(60, 72, 110), 90);
            if (c == '#') {
                rect(px, py, T, T, RGB(46, 52, 84), 255);
                if (at(x, y + 1) != '#') {
                    rect(px, py + T - 14, T, 14, RGB(30, 34, 58), 255);
                    if ((x * 5 + y * 3) % 7 == 0) rect(px + 14, py + T - 11, 9, 8, RGB(255, 200, 110), 220);
                }
                rect(px, py, T, 3, RGB(84, 94, 140), 180);
            } else if (c == 'p') {
                glow(px + 20, py + 20, 26, RGB(255, 200, 100), 130 + (int)(60 * sinf(A.t * 4)));
                rect(px + 11, py + 13, 18, 15, RGB(190, 130, 70), 255);
                rect(px + 18, py + 13, 4, 15, RGB(240, 220, 170), 255);
                rect(px + 11, py + 19, 18, 3, RGB(240, 220, 170), 255);
            } else if (c == 'x') {
                Col k = parcels == total ? RGB(110, 250, 150) : RGB(150, 90, 90);
                glow(px + 20, py + 20, 34, k, parcels == total ? 200 : 80);
                for (int i = 0; i < 4; i++) rect(px + 7 + i * 8, py + 6, 4, 28, k, 255);
                rect(px + 5, py + 10, 30, 4, k, 255);
            }
        }
    for (int i = 0; i < nguard; i++) {
        Col k = G[i].see > 0.02f ? RGB(255, 90, 60) : G[i].curious ? RGB(255, 170, 60) : RGB(255, 236, 160);
        cone(G[i].x, G[i].y, G[i].dir, range_now(), k, 46 + (int)(G[i].see * 110));
        disc(G[i].x, G[i].y, 13, RGB(200, 80, 90), 255);
        disc(G[i].x + cosf(G[i].dir) * 4, G[i].y + sinf(G[i].dir) * 4, 8, RGB(245, 208, 170), 255);
        box_at(G[i].x - cosf(G[i].dir) * 3, G[i].y - sinf(G[i].dir) * 3, 8, 20, G[i].dir, RGB(70, 34, 50), 255);
        disc(G[i].x + cosf(G[i].dir + 1.1f) * 16, G[i].y + sinf(G[i].dir + 1.1f) * 16, 4, k, 255);
        if (G[i].see > 0.02f) {
            rect(G[i].x - 14, G[i].y - 26, 28, 5, RGB(30, 20, 30), 230);
            rect(G[i].x - 14, G[i].y - 26, 28 * clampf(G[i].see, 0, 1), 5, RGB(255, 80, 60), 255);
        } else if (G[i].curious) text("?", G[i].x - 4, G[i].y - 34, 2.4f, RGB(255, 200, 90), 255);
    }
    if (noise_t > 0) ring(noise_x, noise_y, (0.7f - noise_t) * 70 + 6, RGB(180, 200, 255), (int)(noise_t * 240));
    float ang = atan2f(me.fy, me.fx);
    glow(me.x, me.y, 30, RGB(90, 220, 210), 120);
    box_at(me.x - me.fx * 7, me.y - me.fy * 7, 11, 17, ang, RGB(150, 100, 60), 255);
    disc(me.x, me.y, 11, RGB(40, 140, 150), 255);
    disc(me.x + me.fx * 4, me.y + me.fy * 4, 6, RGB(130, 240, 225), 255);
    if (A.state == A_TITLE) return;
    char b[96];
    rect(0, 0, W, 30, RGB(8, 10, 22), 215);
    snprintf(b, sizeof b, "%d/%d %s    PARCELS %d/%d    PEBBLES %d    LIVES %d", level + 1, NLEV, LEV[level].name, parcels, total, pebbles, lives);
    text(b, 14, 9, 1.8f, RGB(225, 230, 255), 255);
    snprintf(b, sizeof b, "SCORE %d", A.score);
    text(b, W - 14 - gp_text_w(b, 2), 8, 2, RGB(255, 214, 110), 255);
    rect(0, H - 22, W, 22, RGB(8, 10, 22), 200);
    textc(gp_prompt("WASD MOVE     SHIFT SNEAK     SPACE THROW A PEBBLE", "STICK MOVES     {B} SNEAK     {A} THROW A PEBBLE"), W / 2.0f, H - 17, 1.6f, RGB(190, 200, 235), 230);
}
static void bot(In in[2]) {
    static int tick;
    tick++;
    int sx = (int)(me.x / T), sy = (int)(me.y / T), gx = sx, gy = sy, best = 1000, nx, ny;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (map[y][x] == (parcels == total ? 'x' : 'p') && abs(x - sx) + abs(y - sy) < best) { best = abs(x - sx) + abs(y - sy); gx = x; gy = y; }
    if (!toward(sx, sy, gx, gy, &nx, &ny)) return;
    float dx = nx * T + T / 2.0f - me.x, dy = ny * T + T / 2.0f - me.y;
    in[0].mx = clampf(dx / 8, -1, 1);
    in[0].my = clampf(dy / 8, -1, 1);
    in[0].b = tick % 240 > 120;
    in[0].a = tick % 200 < 3;
}
static int check(void) {
    int fails = 0;
    for (level = 0; level < NLEV; level++) {
        for (int y = 0; y < GH; y++) {
            if (strlen(LEV[level].map[y]) != GW) { printf("check: town %d row %d is %zu wide\n", level + 1, y, strlen(LEV[level].map[y])); fails++; }
            memcpy(map[y], LEV[level].map[y], GW);
            map[y][GW] = 0;
        }
        nguard = LEV[level].nguard;
        places();
        int sx = (int)(me.x / T), sy = (int)(me.y / T), nx, ny, gates = 0;
        for (int y = 0; y < GH; y++)
            for (int x = 0; x < GW; x++) {
                gates += map[y][x] == 'x';
                if ((map[y][x] == 'p' || map[y][x] == 'x') && !toward(sx, sy, x, y, &nx, &ny)) { printf("check: town %d: %c at %d,%d cannot be reached\n", level + 1, map[y][x], x, y); fails++; }
            }
        if (gates != 1) { printf("check: town %d has %d gates\n", level + 1, gates); fails++; }
        for (int i = 0; i < nguard; i++)
            for (int k = 0; k < LEV[level].g[i].n; k++) {
                const int *w = LEV[level].g[i].wp[k];
                if (at(w[0], w[1]) == '#' || !toward(sx, sy, w[0], w[1], &nx, &ny)) { printf("check: town %d guard %d point %d,%d is walled\n", level + 1, i, w[0], w[1]); fails++; }
                if (!k && abs(w[0] - sx) + abs(w[1] - sy) < 5) { printf("check: town %d guard %d starts on the player\n", level + 1, i); fails++; }
            }
    }
    A.headless = true;
    a_start(0);
    In none[2] = {0};
    G[0].x = me.x + 60; G[0].y = me.y; G[0].dir = 3.14159f;
    for (int i = 0; i < 90 && caught_t <= 0; i++) step(1.0f / 60, none);
    if (caught_t <= 0) { printf("check: a guard looking at you does not see you\n"); fails++; }
    for (int i = 0; i < 100; i++) step(1.0f / 60, none);
    if (lives != 3) { printf("check: being seen does not cost a life (%d)\n", lives); fails++; }
    return fails;
}
static void where(float xy[4]) { xy[0] = me.x; xy[1] = me.y; xy[2] = (float)pebbles; }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "night-parcel", .title = "NIGHT PARCEL", .tagline = "DELIVER UNSEEN",
        .help_keys = "WASD/ARROWS MOVE   SHIFT SNEAK   SPACE PEBBLE",
        .help_pad = "STICK MOVES   {B} SNEAK   {A} PEBBLE",
        .modes = {"THE ROUNDS", "ONE LIFE ONLY"}, .accent = {100, 200, 220}, .tune = 17, .banner_y = 44, .cover_at = 10,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
