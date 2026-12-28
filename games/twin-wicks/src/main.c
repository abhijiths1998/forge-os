/* Twin Wicks: two flames, one way out. Each has walls of its own colour it can
 * pass, plates hold gates open, and both must reach their lamps. Two pads, or
 * one player switching between them. */
#include "../../common/arcade.h"

#define GW 14
#define GH 9
#define T 58
#define OX ((W - GW * T) / 2)
#define OY 62
#define NLEV 8

/* # wall   1 2 the flames   ! ? their lamps   x passes only the red flame,
 * o only the blue one   a b c plates, A B C the gates they hold open */
static const char *LEV[NLEV][GH] = {
    {"##############",
     "#1...#.......#",
     "#....x......!#",
     "#....#.......#",
     "######.......#",
     "#....#.......#",
     "#....o......?#",
     "#2...#.......#",
     "##############"},
    {"##############",
     "#1.....#.....#",
     "#......A....!#",
     "#..a...#.....#",
     "########.....#",
     "#......#.....#",
     "#......#....?#",
     "#2.....o..a..#",
     "##############"},
    {"##############",
     "#1..#....#..!#",
     "#...#.a..A...#",
     "#...x....#...#",
     "#...######a..#",
     "#...o....#...#",
     "#.a.#....A...#",
     "#2..#....#..?#",
     "##############"},
    {"##############",
     "#1....A.....!#",
     "#.....#......#",
     "#..b..#..a...#",
     "###x#####o####",
     "#.....#......#",
     "#..a..#..b...#",
     "#2....B.....?#",
     "##############"},
    {"##############",
     "#1.#.....#...#",
     "#..#..a..A.!.#",
     "#..x.....#a..#",
     "#..#######B###",
     "#..o...b.#...#",
     "#..#.....A.?.#",
     "#2.#..a..#...#",
     "##############"},
    {"##############",
     "#!.A....#...?#",
     "#..#..b.B....#",
     "####....#.####",
     "#1.x....#..o2#",
     "####....#.####",
     "#..#..c.#....#",
     "#a.C....o..a.#",
     "##############"},
    {"##############",
     "#1..x...#....#",
     "#...#.a.#..b.#",
     "#####...A....#",
     "#...B...#..###",
     "#...#####....#",
     "#...#...o..#!#",
     "#2..o......#?#",
     "##############"},
    {"##############",
     "#1.#..b.#..!.#",
     "#..x....A....#",
     "#a.#....#.a..#",
     "##C#########B#",
     "#..#....#....#",
     "#..o....A..c.#",
     "#2.#..a.#..?.#",
     "##############"},
};
static char map[GH][GW + 1];
static struct { int x, y, fx, fy; float t, wait; } f[2];
static int level, humans, sel, moves_made, par;
static float done_t;
static const Col FC[2] = {{255, 140, 80}, {90, 180, 255}};
static const Col PC[3] = {{120, 240, 140}, {235, 130, 255}, {255, 225, 90}};

static char at(int x, int y) { return x < 0 || y < 0 || x >= GW || y >= GH ? '#' : map[y][x]; }
/* is the gate for plate p held open with the flames at these places? */
static bool held(char p, int ax, int ay, int bx, int by) { return at(ax, ay) == p || at(bx, by) == p; }
/* may flame `who` step onto (x, y)? (ox, oy) is the other one */
static bool can(int who, int cx, int cy, int x, int y, int ox, int oy) {
    char c = at(x, y);
    if (c == '#' || (x == ox && y == oy)) return false;
    if ((c == 'x' && who != 0) || (c == 'o' && who != 1)) return false;
    if (c >= 'A' && c <= 'C' && !held((char)(c + 32), cx, cy, ox, oy)) return false;
    return true;
}
static bool home(int who, int x, int y) { return at(x, y) == (who ? '?' : '!'); }
static void load(int n) {
    for (int y = 0; y < GH; y++) {
        memcpy(map[y], LEV[n][y], GW + 1);
        for (int x = 0; x < GW; x++)
            if (map[y][x] == '1' || map[y][x] == '2') {
                int i = map[y][x] - '1';
                f[i] = (__typeof__(f[0])){.x = x, .y = y, .fx = x, .fy = y};
                map[y][x] = '.';
            }
    }
}
/* The shortest solution, in steps, over both flames' places; -1 if none. */
static int solve(int n) {
    static short dist[GW * GH * GW * GH];
    static int queue[GW * GH * GW * GH];
    load(n);
    memset(dist, -1, sizeof dist);
    int start = (f[0].y * GW + f[0].x) * GW * GH + f[1].y * GW + f[1].x, head = 0, tail = 0;
    queue[tail++] = start;
    dist[start] = 0;
    static const int D[4][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};
    while (head < tail) {
        int s = queue[head++], p[2] = {s / (GW * GH), s % (GW * GH)};
        if (home(0, p[0] % GW, p[0] / GW) && home(1, p[1] % GW, p[1] / GW)) return dist[s];
        for (int who = 0; who < 2; who++)
            for (int d = 0; d < 4; d++) {
                int cx = p[who] % GW, cy = p[who] / GW, ox = p[!who] % GW, oy = p[!who] / GW, x = cx + D[d][0], y = cy + D[d][1];
                if (!can(who, cx, cy, x, y, ox, oy)) continue;
                int q[2] = {p[0], p[1]};
                q[who] = y * GW + x;
                int k = q[0] * GW * GH + q[1];
                if (dist[k] < 0) { dist[k] = (short)(dist[s] + 1); queue[tail++] = k; }
            }
    }
    return -1;
}
static void begin(int n) {
    level = n;
    A.level = n + 1;
    par = solve(n);
    load(n);
    moves_made = 0;
    done_t = 0;
    sel = 0;
    char b[24];
    snprintf(b, sizeof b, "CAVE %d OF %d", n + 1, NLEV);
    banner(b);
}
static void reset(int mode) {
    humans = mode == 1 ? 2 : 1;
    begin(0);
}
static bool walk(int who, int dx, int dy) {
    int x = f[who].x + dx, y = f[who].y + dy;
    if (!can(who, f[who].x, f[who].y, x, y, f[!who].x, f[!who].y)) return false;
    f[who].fx = f[who].x;
    f[who].fy = f[who].y;
    f[who].x = x;
    f[who].y = y;
    f[who].t = 1;
    moves_made++;
    tone(who ? 392 : 523, who ? 440 : 587, 50, WV_TRI, 0.12f, 0);
    char c = at(x, y);
    if (c >= 'a' && c <= 'c') {
        tone(660, 990, 160, WV_SQUARE, 0.1f, 40);
        if (who < humans) gp_rumble_to(who, 0.3f, 100);
    }
    return true;
}
static void step(float dt, const In in[2]) {
    if (done_t > 0) {
        done_t -= dt;
        if (done_t > 0) return;
        if (level + 1 >= NLEV) game_over("BOTH LAMPS ARE LIT");
        else begin(level + 1);
        return;
    }
    if (humans == 1) {
        if (in[0].y_hit || in[0].a_hit || in[0].lb_hit || in[0].rb_hit) { sel = !sel; tone(700, 900, 60, WV_SINE, 0.2f, 0); }
    }
    for (int p = 0; p < 2; p++) {
        if (f[p].t > 0) f[p].t -= dt * 8;
        if (f[p].wait > 0) f[p].wait -= dt;
    }
    for (int p = 0; p < humans; p++) {
        int who = humans == 1 ? sel : p;
        const In *c = &in[p];
        int dx = c->mx > 0.55f ? 1 : c->mx < -0.55f ? -1 : 0, dy = c->my > 0.55f ? 1 : c->my < -0.55f ? -1 : 0;
        if (dx && dy) { if (fabsf(c->mx) > fabsf(c->my)) dy = 0; else dx = 0; }
        bool pushed = c->left || c->right || c->up || c->down;
        if ((dx || dy) && f[who].t <= 0 && (pushed || f[who].wait <= 0)) {
            if (walk(who, dx, dy)) f[who].wait = pushed ? 0.25f : 0.14f;
        }
    }
    /* X starts the cave again */
    if (in[0].x_hit || in[1].x_hit) { int s = sel; begin(level); sel = s; return; }
    if (home(0, f[0].x, f[0].y) && home(1, f[1].x, f[1].y)) {
        int spare = moves_made - par;
        A.score += 1000 + (spare < 100 ? (100 - (spare < 0 ? 0 : spare)) * 5 : 0);
        done_t = 1.3f;
        tone(523, 523, 120, WV_TRI, 0.3f, 0);
        tone(659, 659, 120, WV_TRI, 0.3f, 120);
        tone(784, 1046, 300, WV_TRI, 0.3f, 240);
        for (int i = 0; i < 2; i++) burst(OX + f[i].x * T + T / 2.0f, OY + f[i].y * T + T / 2.0f, 40, 260, FC[i]);
    }
}
static void draw(void) {
    backdrop(RGB(10, 14, 30), RGB(28, 16, 34));
    bool menu = A.state == A_TITLE;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            float px = OX + x * T, py = OY + y * T, cx = px + T / 2.0f, cy = py + T / 2.0f;
            char c = map[y][x];
            if (c == '#') {
                rect(px, py, T - 1, T - 1, RGB(58, 56, 88), 255);
                rect(px, py, T - 1, 7, RGB(92, 88, 132), 255);
                continue;
            }
            rect(px, py, T - 1, T - 1, (x + y) % 2 ? RGB(24, 26, 46) : RGB(28, 30, 52), 255);
            if (c == 'x' || c == 'o') {
                Col k = FC[c == 'o'];
                rect(px + 3, py + 3, T - 7, T - 7, k, 70);
                for (int i = 0; i < 4; i++) {
                    float wob = sinf(A.t * 4 + i * 1.7f + x) * 5;
                    line(px + 10 + i * 12, py + 6, px + 10 + i * 12 + wob, py + T - 8, k, 220);
                }
            } else if (c >= 'a' && c <= 'c') {
                Col k = PC[c - 'a'];
                bool on = held(c, f[0].x, f[0].y, f[1].x, f[1].y);
                disc(cx, cy, 20, k, on ? 230 : 90);
                ring(cx, cy, 22, k, 255);
                char s[2] = {(char)(c - 32), 0};
                textc(s, cx, cy - 7, 2, RGB(10, 12, 24), 255);
            } else if (c >= 'A' && c <= 'C') {
                Col k = PC[c - 'A'];
                if (held((char)(c + 32), f[0].x, f[0].y, f[1].x, f[1].y)) frame_rect(px + 3, py + 3, T - 7, T - 7, k, 130);
                else {
                    for (int i = 0; i < 5; i++) rect(px + 5 + i * 11, py + 3, 5, T - 7, k, 235);
                    rect(px + 3, cy - 10, T - 7, 20, RGB(20, 20, 36), 255);
                    char s[2] = {c, 0};
                    textc(s, cx, cy - 7, 2, k, 255);
                }
            } else if (c == '!' || c == '?') {
                Col k = FC[c == '?'];
                glow(cx, cy, 40, k, 120);
                frame_rect(cx - 13, cy - 17, 26, 34, k, 255);
                frame_rect(cx - 11, cy - 15, 22, 30, k, 255);
                rect(cx - 17, cy + 17, 34, 5, k, 255);
                rect(cx - 8, cy - 23, 16, 5, k, 255);
            }
        }
    for (int i = 0; i < 2; i++) {
        float k = f[i].t > 0 ? f[i].t : 0;
        float x = OX + (f[i].x + (f[i].fx - f[i].x) * k) * T + T / 2.0f, y = OY + (f[i].y + (f[i].fy - f[i].y) * k) * T + T / 2.0f;
        float fl = sinf(A.t * 11 + i * 2) * 3;
        glow(x, y, 56, FC[i], 150);
        SDL_FPoint tip[3] = {{x - 12, y - 4}, {x + fl, y - 27 - fl}, {x + 12, y - 4}};
        poly(tip, 3, FC[i], 255);
        disc(x, y + 3, 15, FC[i], 255);
        disc(x, y + 7, 9, RGB(255, 244, 214), 255);
        disc(x - 5, y + 1, 2.5f, RGB(20, 16, 26), 255);
        disc(x + 5, y + 1, 2.5f, RGB(20, 16, 26), 255);
        if (!menu && humans == 1 && sel == i) {
            float b = sinf(A.t * 5) * 3;
            SDL_FPoint arrow[3] = {{x - 9, y - 40 + b}, {x + 9, y - 40 + b}, {x, y - 30 + b}};
            poly(arrow, 3, RGB(255, 255, 255), 255);
        }
    }
    if (menu) return;
    char b[64];
    snprintf(b, sizeof b, "CAVE %d/%d", level + 1, NLEV);
    text(b, OX, 24, 2.6f, RGB(220, 214, 240), 255);
    snprintf(b, sizeof b, "STEPS %d  (BEST %d)", moves_made, par);
    textc(b, W / 2.0f, 24, 2.2f, RGB(170, 166, 200), 255);
    snprintf(b, sizeof b, "SCORE %d", A.score);
    text(b, W - OX - gp_text_w(b, 2.6f), 24, 2.6f, RGB(220, 214, 240), 255);
    textc(humans == 1 ? gp_prompt("WASD/ARROWS MOVE     E SWITCH FLAME     Q START THE CAVE AGAIN", "STICK MOVES     {Y} SWITCH FLAME     {X} START THE CAVE AGAIN")
                      : gp_prompt("P1: WASD    P2: ARROWS    Q START THE CAVE AGAIN", "A PAD EACH     {X} START THE CAVE AGAIN"),
          W / 2.0f, H - 12 - 8, 1.7f, RGB(200, 196, 225), 230);
}
/* The bot walks the solver's way: it looks ahead one step of the shortest
 * solution each time. */
static void bot(In in[2]) {
    static int tick;
    if (++tick % 10 || done_t > 0) return;
    static const int D[4][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};
    static short togo[GW * GH * GW * GH];
    static int queue[GW * GH * GW * GH], made = -1;
    const int N = GW * GH;
    if (made != level) { /* distances to the lamps, searched backwards */
        made = level;
        memset(togo, -1, sizeof togo);
        int head = 0, tail = 0;
        for (int a = 0; a < N; a++)
            for (int b = 0; b < N; b++)
                if (a != b && home(0, a % GW, a / GW) && home(1, b % GW, b / GW)) { togo[a * N + b] = 0; queue[tail++] = a * N + b; }
        while (head < tail) {
            int s = queue[head++], p[2] = {s / N, s % N};
            for (int who = 0; who < 2; who++)
                for (int d = 0; d < 4; d++) {
                    int x = p[who] % GW - D[d][0], y = p[who] / GW - D[d][1], ox = p[!who] % GW, oy = p[!who] / GW;
                    if (at(x, y) == '#' || y * GW + x == p[!who]) continue;
                    if ((at(x, y) == 'x' && who) || (at(x, y) == 'o' && !who)) continue;
                    if (!can(who, x, y, p[who] % GW, p[who] / GW, ox, oy)) continue;
                    int q[2] = {p[0], p[1]};
                    q[who] = y * GW + x;
                    int k = q[0] * N + q[1];
                    if (togo[k] < 0) { togo[k] = (short)(togo[s] + 1); queue[tail++] = k; }
                }
        }
    }
    int now = (f[0].y * GW + f[0].x) * N + f[1].y * GW + f[1].x;
    for (int who = 0; who < 2; who++)
        for (int d = 0; d < 4; d++) {
            int x = f[who].x + D[d][0], y = f[who].y + D[d][1];
            if (!can(who, f[who].x, f[who].y, x, y, f[!who].x, f[!who].y)) continue;
            int k = who ? now / N * N + y * GW + x : (y * GW + x) * N + now % N;
            if (togo[k] >= 0 && togo[k] == togo[now] - 1) {
                if (humans == 1 && sel != who) { in[0].y = true; return; }
                int p = humans == 1 ? 0 : who;
                in[p].mx = (float)D[d][0];
                in[p].my = (float)D[d][1];
                return;
            }
        }
}
static int check(void) {
    int fails = 0;
    for (int n = 0; n < NLEV; n++) {
        int s = solve(n);
        printf("check: cave %d solves in %d steps\n", n + 1, s);
        if (s < 0) fails++;
        for (int y = 0; y < GH; y++)
            if (strlen(LEV[n][y]) != GW) { printf("check: cave %d row %d is %zu wide\n", n + 1, y, strlen(LEV[n][y])); fails++; }
        for (int y = 0; y < GH; y++)
            for (int x = 0; x < GW; x++)
                if ((!x || !y || x == GW - 1 || y == GH - 1) && LEV[n][y][x] != '#') { printf("check: cave %d is open at %d,%d\n", n + 1, x, y); fails++; }
    }
    A.headless = true;
    a_start(0);
    In none[2] = {0};
    if (walk(0, -1, 0)) { printf("check: a flame walks into a wall\n"); fails++; }
    f[0].x = 4; f[0].y = 2; f[1].x = 4; f[1].y = 6;
    if (!can(0, 4, 2, 5, 2, 4, 6) || can(1, 4, 6, 5, 2, 4, 2)) { printf("check: coloured walls\n"); fails++; }
    step(1.0f / 60, none);
    return fails;
}
static void where(float xy[4]) { for (int i = 0; i < 2; i++) { xy[i * 2] = (float)f[i].x; xy[i * 2 + 1] = (float)f[i].y; } }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "twin-wicks", .title = "TWIN WICKS", .tagline = "TWO FLAMES, ONE WAY OUT",
        .help_keys = "WASD/ARROWS MOVE   E SWITCH   Q AGAIN",
        .help_pad = "STICK MOVES   {Y} SWITCH   {X} AGAIN",
        .modes = {"1 PLAYER", "2 PLAYERS TOGETHER"}, .accent = {190, 140, 255}, .tune = 33, .banner_y = 100, .cover_at = 16,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
