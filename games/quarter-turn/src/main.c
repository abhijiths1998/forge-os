/* Quarter Turn: a puzzle. Turn any 2x2 block a quarter; four or more stones of
 * one colour that touch are cleared, the rest fall, and chains pay more. Every
 * clear buys time back. */
#include "../../common/arcade.h"

#define GW 8
#define GH 8
#define CELL 58
#define OX ((W - GW * CELL) / 2)
#define OY 92

static int b[GH][GW], colours;
static float fall[GH][GW], pop[GH][GW];
static int cx, cy, chain, moves, cleared;
static float left, spin, settle_t;
static int spin_dir, sx, sy;
static const Col PAL[6] = {{255, 92, 108}, {70, 190, 255}, {255, 205, 70}, {110, 230, 140}, {190, 130, 255}, {255, 150, 60}};

static int flood(int x, int y, int c, bool seen[GH][GW], int *xs, int *ys, int n) {
    if (x < 0 || y < 0 || x >= GW || y >= GH || seen[y][x] || b[y][x] != c) return n;
    seen[y][x] = true;
    xs[n] = x; ys[n] = y; n++;
    n = flood(x + 1, y, c, seen, xs, ys, n);
    n = flood(x - 1, y, c, seen, xs, ys, n);
    n = flood(x, y + 1, c, seen, xs, ys, n);
    return flood(x, y - 1, c, seen, xs, ys, n);
}
/* marks every group of four or more; returns how many stones */
static int find(bool mark[GH][GW]) {
    bool seen[GH][GW] = {0};
    int total = 0;
    memset(mark, 0, sizeof(bool) * GH * GW);
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (seen[y][x] || b[y][x] < 0) continue;
            int xs[GW * GH], ys[GW * GH], n = flood(x, y, b[y][x], seen, xs, ys, 0);
            if (n >= 4) {
                for (int i = 0; i < n; i++) mark[ys[i]][xs[i]] = true;
                total += n;
            }
        }
    return total;
}
static void collapse(void) {
    for (int x = 0; x < GW; x++) {
        int to = GH - 1;
        for (int y = GH - 1; y >= 0; y--)
            if (b[y][x] >= 0) {
                int c = b[y][x];
                b[y][x] = -1;
                b[to][x] = c;
                fall[to][x] = (float)(to - y);
                to--;
            }
        int gap = to + 1;
        for (; to >= 0; to--) {
            b[to][x] = (int)(rnd() % (unsigned)colours);
            fall[to][x] = (float)gap;
        }
    }
}
static void fill_quiet(void) {
    bool m[GH][GW];
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) b[y][x] = (int)(rnd() % (unsigned)colours);
    for (int tries = 0; tries < 500 && find(m); tries++)
        for (int y = 0; y < GH; y++)
            for (int x = 0; x < GW; x++)
                if (m[y][x]) b[y][x] = (int)(rnd() % (unsigned)colours);
    memset(fall, 0, sizeof fall);
    memset(pop, 0, sizeof pop);
}
static int mode_now;
static void reset(int mode) {
    mode_now = mode;
    colours = 5;
    fill_quiet();
    cx = 3; cy = 3; chain = 0; cleared = 0;
    left = 60;
    moves = 30;
    spin = settle_t = 0;
}
static void turn(int x, int y, int dir) {
    int a = b[y][x], c = b[y][x + 1], d = b[y + 1][x + 1], e = b[y + 1][x];
    if (dir > 0) { b[y][x] = e; b[y][x + 1] = a; b[y + 1][x + 1] = c; b[y + 1][x] = d; }
    else { b[y][x] = c; b[y][x + 1] = d; b[y + 1][x + 1] = e; b[y + 1][x] = a; }
}
static void rotate(int dir) {
    if (spin > 0 || settle_t > 0 || (mode_now == 1 && moves <= 0)) return;
    turn(cx, cy, dir);
    sx = cx; sy = cy; spin_dir = dir;
    spin = 1;
    chain = 0;
    moves--;
    tone(500, 700, 60, WV_TRI, 0.2f, 0);
}
/* clears what matches now; returns the stones taken */
static int clear_step(void) {
    bool m[GH][GW];
    int n = find(m);
    if (!n) return 0;
    chain++;
    cleared += n;
    int pts = n * n * 5 * chain;
    A.score += pts;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (m[y][x]) {
                burst(OX + x * CELL + CELL / 2.0f, OY + y * CELL + CELL / 2.0f, 7, 240, PAL[b[y][x]]);
                b[y][x] = -1;
            }
    collapse();
    for (int i = 0; i < 3; i++) tone(note(24 + chain * 3 + i * 4), note(24 + chain * 3 + i * 4), 140, WV_SQUARE, 0.1f, i * 50);
    gp_rumble(fminf(1, 0.2f + chain * 0.2f), 90 + chain * 30);
    if (chain > 1) { char s[24]; snprintf(s, sizeof s, "CHAIN X%d", chain); banner(s); A.shake = 0.12f; }
    left = fminf(90, left + n * 0.45f + chain);
    if (mode_now == 1 && n >= 6) moves++;
    A.level = 1 + cleared / 60;
    if (A.level >= 3 && colours == 5) { colours = 6; banner("A SIXTH COLOUR"); }
    return n;
}
static void step(float dt, const In in[2]) {
    const In *c = &in[0];
    static float rep;
    int dx = 0, dy = 0;
    rep -= dt;
    if (c->left || c->right || c->up || c->down) rep = 0.28f;
    bool held = fabsf(c->mx) > 0.55f || fabsf(c->my) > 0.55f;
    bool again = held && rep <= 0;
    if (again) rep = 0.11f;
    if (c->left || (again && c->mx < -0.55f)) dx = -1;
    if (c->right || (again && c->mx > 0.55f)) dx = 1;
    if (c->up || (again && c->my < -0.55f)) dy = -1;
    if (c->down || (again && c->my > 0.55f)) dy = 1;
    if (dx || dy) {
        cx = (int)clampf(cx + dx, 0, GW - 2);
        cy = (int)clampf(cy + dy, 0, GH - 2);
        tone(1200, 1200, 20, WV_SQUARE, 0.05f, 0);
    }
    if (c->mouse_moved || c->mouse_hit) {
        cx = (int)clampf((c->mouse_x - OX) / CELL - 0.5f, 0, GW - 2);
        cy = (int)clampf((c->mouse_y - OY) / CELL - 0.5f, 0, GH - 2);
    }
    if (c->a_hit || c->rb_hit || c->mouse_hit) rotate(1);
    else if (c->b_hit || c->lb_hit || c->x_hit) rotate(-1);

    bool moving = false;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (fall[y][x] > 0) { fall[y][x] = fmaxf(0, fall[y][x] - dt * 11); moving = true; }
    if (spin > 0) {
        spin -= dt * 7;
        if (spin <= 0) { spin = 0; settle_t = 0.02f; }
    } else if (settle_t > 0 && !moving) {
        settle_t -= dt;
        if (settle_t <= 0) settle_t = clear_step() ? 0.12f : 0;
    }
    if (mode_now == 0) {
        float before = left;
        left -= dt * (1 + (A.level - 1) * 0.12f);
        if (left < 10 && (int)left != (int)before) tone(900, 900, 70, WV_SQUARE, 0.15f, 0);
        if (left <= 0) game_over("TIME");
    } else if (moves <= 0 && spin <= 0 && settle_t <= 0 && !moving) game_over("NO TURNS LEFT");
}
static void stone(float x, float y, int c, float s) {
    Col k = PAL[c];
    float r = s * CELL * 0.43f;
    rect(x - r, y - r, 2 * r, 2 * r, RGB(k.r / 2, k.g / 2, k.b / 2), 255);
    rect(x - r, y - r, 2 * r - 4, 2 * r - 4, k, 255);
    rect(x - r + 4, y - r + 4, r * 0.9f, 4, RGB(255, 255, 255), 120);
    /* a shape per colour, so colour is not the only clue */
    Col ink = RGB(k.r / 3, k.g / 3, k.b / 3);
    if (c == 0) disc(x, y, r * 0.34f, ink, 220);
    else if (c == 1) ngon(x, y, r * 0.44f, 3, -1.5708f, ink, 220);
    else if (c == 2) ngon(x, y, r * 0.44f, 4, 0, ink, 220);
    else if (c == 3) box_at(x, y, r * 0.62f, r * 0.62f, 0, ink, 220);
    else if (c == 4) ngon(x, y, r * 0.4f, 6, 0, ink, 220);
    else { box_at(x, y, r * 0.8f, r * 0.24f, 0, ink, 220); box_at(x, y, r * 0.24f, r * 0.8f, 0, ink, 220); }
}
static void draw(void) {
    backdrop(RGB(28, 18, 52), RGB(10, 10, 24));
    for (int i = 0; i < 6; i++) glow(100 + i * 160, 300 + sinf(A.t * 0.3f + i) * 180, 150, PAL[i], 26);
    rect(OX - 12, OY - 12, GW * CELL + 24, GH * CELL + 24, RGB(8, 8, 20), 210);
    frame_rect(OX - 12, OY - 12, GW * CELL + 24, GH * CELL + 24, A.g->accent, 200);
    SDL_Rect clip = {OX - 4, OY - 4, GW * CELL + 8, GH * CELL + 8};
    SDL_RenderSetClipRect(A.ren, &clip);
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (b[y][x] < 0) continue;
            float px = OX + x * CELL + CELL / 2.0f, py = OY + (y - fall[y][x]) * CELL + CELL / 2.0f;
            if (spin > 0 && x >= sx && x <= sx + 1 && y >= sy && y <= sy + 1) {
                float mx = OX + (sx + 1) * CELL, my = OY + (sy + 1) * CELL, a = -spin * spin_dir * 1.5708f;
                float ddx = px - mx, ddy = py - my;
                px = mx + ddx * cosf(a) - ddy * sinf(a);
                py = my + ddx * sinf(a) + ddy * cosf(a);
            }
            stone(px, py, b[y][x], 1);
        }
    SDL_RenderSetClipRect(A.ren, NULL);
    if (A.state == A_TITLE) return;
    float x = OX + cx * CELL, y = OY + cy * CELL, pulse = 2 + sinf(A.t * 6) * 1.5f;
    for (int i = 0; i < 3; i++) frame_rect(x - i - pulse, y - i - pulse, CELL * 2 + 2 * (i + pulse), CELL * 2 + 2 * (i + pulse), RGB(255, 255, 255), 240);
    char s[48];
    text("SCORE", 40, 110, 2, A.g->accent, 255);
    snprintf(s, sizeof s, "%d", A.score);
    text(s, 40, 136, 3.4f, RGB(245, 245, 255), 255);
    text("LEVEL", 40, 200, 2, A.g->accent, 255);
    snprintf(s, sizeof s, "%d", A.level);
    text(s, 40, 226, 3.4f, RGB(245, 245, 255), 255);
    text(mode_now ? "TURNS" : "TIME", W - 190, 110, 2, A.g->accent, 255);
    snprintf(s, sizeof s, "%d", mode_now ? (moves < 0 ? 0 : moves) : (int)ceilf(left));
    text(s, W - 190, 136, 5, !mode_now && left < 10 ? RGB(255, 100, 100) : RGB(245, 245, 255), 255);
    if (!mode_now) { rect(W - 190, 190, 150, 10, RGB(60, 56, 90), 255); rect(W - 190, 190, 150 * fminf(1, left / 90), 10, A.g->accent, 255); }
    textc(gp_prompt("ARROWS OR MOUSE CHOOSE   SPACE/CLICK TURN RIGHT   SHIFT TURN LEFT", "STICK CHOOSES   {A} TURN RIGHT   {B} TURN LEFT"), W / 2.0f, H - 18, 1.6f, RGB(200, 200, 235), 200);
}
/* the best turn there is, by what it would clear at once */
static int best_turn(int *bx, int *by) {
    bool m[GH][GW];
    int best = 0;
    for (int y = 0; y < GH - 1; y++)
        for (int x = 0; x < GW - 1; x++) {
            turn(x, y, 1);
            int n = find(m);
            turn(x, y, -1);
            if (n > best) { best = n; *bx = x; *by = y; }
        }
    return best;
}
static void bot(In in[2]) {
    static int wait;
    if (spin > 0 || settle_t > 0 || ++wait < 18) return;
    wait = 0;
    int x = (int)(rnd() % (GW - 1)), y = (int)(rnd() % (GH - 1));
    best_turn(&x, &y);
    cx = x; cy = y;
    in[0].a = true;
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    a_start(0);
    bool m[GH][GW];
    if (find(m)) { printf("check: a new board already matches\n"); fails++; }
    int before[GH][GW];
    memcpy(before, b, sizeof b);
    turn(2, 2, 1); turn(2, 2, -1);
    if (memcmp(before, b, sizeof b)) { printf("check: turn and turn back\n"); fails++; }
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) b[y][x] = (x + y * 2) % 5;
    b[7][0] = b[7][1] = b[7][2] = b[7][3] = 5;
    colours = 5;
    if (find(m) != 4) { printf("check: four in a row is not found (%d)\n", find(m)); fails++; }
    int score = A.score;
    chain = 0;
    clear_step();
    if (A.score != score + 80) { printf("check: score for four (%d)\n", A.score - score); fails++; }
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (b[y][x] < 0) { printf("check: a hole after falling\n"); return fails + 1; }
    return fails;
}
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "quarter-turn", .title = "QUARTER TURN", .tagline = "TURN FOUR, CLEAR FOUR",
        .help_keys = "ARROWS OR MOUSE CHOOSE   SPACE/CLICK TURN   SHIFT TURN BACK",
        .help_pad = "STICK CHOOSES   {A} TURN RIGHT   {B} TURN LEFT",
        .modes = {"AGAINST THE CLOCK", "THIRTY TURNS"}, .accent = {180, 140, 255}, .tune = 11, .banner_y = 40,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check};
    return arcade_main(argc, argv, &g);
}
