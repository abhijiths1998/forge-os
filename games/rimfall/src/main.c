/* Rimfall: a versus game for two (or one against the machine). Shove the other
 * off a floor that keeps shrinking. Dash hits hard, then needs a moment; brace
 * to hold your ground. First to five rounds. */
#include "../../common/arcade.h"

#define CX 480
#define CY 318
#define PR 20.0f
#define WINS 5

static struct { float x, y, vx, vy, fx, fy, dash, cool, brace, fall, stun; int wins; } f[2];
static struct { float x, y, r; } hole[3];
static float radius, round_t, pause_t;
static int humans, rounds, nholes;
static const Col FC[2] = {{255, 110, 90}, {80, 200, 255}};

static void new_round(void) {
    for (int i = 0; i < 2; i++) {
        int w = f[i].wins;
        f[i] = (__typeof__(f[0])){.x = CX + (i ? 130 : -130), .y = CY, .fx = i ? -1 : 1, .wins = w};
    }
    radius = 260;
    round_t = 0;
    pause_t = 1.4f;
    rounds++;
    A.level = rounds;
    nholes = rounds > 2 ? (rounds > 4 ? 3 : 1) : 0;
    for (int i = 0; i < nholes; i++) {
        float a = TAU * i / nholes + 1.57f + rounds;
        hole[i].x = CX + cosf(a) * (nholes == 1 ? 0 : 90);
        hole[i].y = CY + sinf(a) * (nholes == 1 ? 0 : 90);
        hole[i].r = 34;
    }
    char b[24];
    snprintf(b, sizeof b, "ROUND %d", rounds);
    banner(b);
}
static void reset(int mode) {
    humans = mode == 1 ? 2 : 1;
    memset(f, 0, sizeof f);
    rounds = 0;
    new_round();
}
static void machine(int me, In *in, float skill) {
    int you = !me;
    float dx = f[you].x - f[me].x, dy = f[you].y - f[me].y, d = hypotf(dx, dy) + 0.01f;
    float cx = CX - f[me].x, cy = CY - f[me].y, edge = hypotf(cx, cy);
    float gx = dx / d, gy = dy / d;
    /* stay away from the rim and the holes */
    if (edge > radius - 80) { gx = gx * 0.4f + cx / edge * 1.3f; gy = gy * 0.4f + cy / edge * 1.3f; }
    for (int i = 0; i < nholes; i++) {
        float hx = f[me].x - hole[i].x, hy = f[me].y - hole[i].y, hd = hypotf(hx, hy) + 0.01f;
        if (hd < hole[i].r + 60) { gx += hx / hd * 1.8f; gy += hy / hd * 1.8f; }
    }
    float l = hypotf(gx, gy) + 0.01f;
    in->mx = gx / l * skill;
    in->my = gy / l * skill;
    in->a = d < 95 && f[me].cool <= 0 && edge < radius - 30 && frand() < 0.05f * skill;
    in->x = f[you].dash > 0 && d < 80 && frand() < 0.2f * skill;
}
static void fell(int i) {
    f[i].fall = 0.001f;
    tone(500, 60, 500, WV_TRI, 0.3f, 0);
    A.shake = 0.3f;
    for (int p = 0; p < humans; p++) gp_rumble_to(p, p == i ? 1.0f : 0.4f, p == i ? 450 : 200);
    burst(f[i].x, f[i].y, 50, 300, FC[i]);
}
static void step(float dt, const In in[2]) {
    if (pause_t > 0) { pause_t -= dt; return; }
    round_t += dt;
    radius = fmaxf(105, 260 - fmaxf(0, round_t - 6) * 7);
    In cpu = {0};
    for (int i = 0; i < 2; i++) {
        const In *c = &in[i];
        if (i >= humans) { machine(i, &cpu, 0.62f + 0.07f * f[0].wins); c = &cpu; cpu.a_hit = cpu.a; }
        if (f[i].fall > 0) { f[i].fall += dt; continue; }
        float mx = c->mx, my = c->my, ml = hypotf(mx, my);
        if (ml > 1) { mx /= ml; my /= ml; }
        if (ml > 0.2f) { float n = hypotf(mx, my); f[i].fx = mx / n; f[i].fy = my / n; }
        bool brace = (c->x || c->b) && f[i].dash <= 0 && f[i].brace > -1.0f;
        f[i].brace = brace ? fminf(f[i].brace, 0) - dt : 0; /* a second at most, then let go */
        float acc = brace ? 150 : 1000;
        if (f[i].stun > 0) { f[i].stun -= dt; acc = 250; }
        f[i].vx += mx * acc * dt;
        f[i].vy += my * acc * dt;
        float drag = brace ? 6 : 2.4f;
        f[i].vx -= f[i].vx * drag * dt;
        f[i].vy -= f[i].vy * drag * dt;
        if ((c->a_hit || c->rb_hit) && f[i].cool <= 0) {
            f[i].vx += f[i].fx * 560;
            f[i].vy += f[i].fy * 560;
            f[i].dash = 0.25f;
            f[i].cool = 1.1f;
            tone(180, 520, 120, WV_NOISE, 0.15f, 0);
        }
        f[i].dash -= dt;
        f[i].cool -= dt;
        f[i].x += f[i].vx * dt;
        f[i].y += f[i].vy * dt;
    }
    if (f[0].fall == 0 && f[1].fall == 0) {
        float dx = f[1].x - f[0].x, dy = f[1].y - f[0].y, d = hypotf(dx, dy);
        if (d < PR * 2 && d > 0.01f) {
            float nx = dx / d, ny = dy / d, push = (PR * 2 - d) / 2;
            f[0].x -= nx * push; f[0].y -= ny * push;
            f[1].x += nx * push; f[1].y += ny * push;
            float rel = (f[0].vx - f[1].vx) * nx + (f[0].vy - f[1].vy) * ny;
            if (rel > 0) {
                for (int i = 0; i < 2; i++) {
                    int other = !i;
                    float sign = i ? 1 : -1;
                    float k = rel * (f[other].dash > 0 ? 1.45f : 0.75f) * (f[i].brace < 0 ? 0.3f : 1);
                    f[i].vx += sign * nx * k;
                    f[i].vy += sign * ny * k;
                    if (f[other].dash > 0 && f[i].brace >= 0) f[i].stun = 0.25f;
                }
                if (rel > 120) {
                    tone(140, 70, 120, WV_SQUARE, 0.25f, 0);
                    for (int p = 0; p < humans; p++) gp_rumble_to(p, fminf(1, rel / 500), 140);
                    burst((f[0].x + f[1].x) / 2, (f[0].y + f[1].y) / 2, 16, 260, RGB(255, 255, 255));
                }
            }
        }
    }
    for (int i = 0; i < 2; i++) {
        if (f[i].fall > 0) continue;
        bool out = hypotf(f[i].x - CX, f[i].y - CY) > radius;
        for (int k = 0; k < nholes; k++) out = out || hypotf(f[i].x - hole[k].x, f[i].y - hole[k].y) < hole[k].r - 8;
        if (out) fell(i);
    }
    for (int i = 0; i < 2; i++)
        if (f[i].fall > 1.0f) {
            int w = !i;
            if (f[w].fall == 0 || f[w].fall < f[i].fall) {
                f[w].wins++;
                if (w < humans) {
                    A.score += 1000 + (int)fmaxf(0, 30 - round_t) * 20;
                    snprintf(A.who, sizeof A.who, humans > 1 ? "P%d" : "YOU", w + 1);
                }
            }
            if (f[0].wins >= WINS || f[1].wins >= WINS) {
                int best = f[1].wins > f[0].wins;
                game_over(humans > 1 ? (best ? "BLUE WINS" : "RED WINS") : (best ? "THE MACHINE WINS" : "YOU WIN"));
            } else new_round();
            break;
        }
}
static void draw(void) {
    backdrop(RGB(24, 12, 44), RGB(60, 24, 40));
    for (int i = 0; i < 60; i++) {
        float y = fmodf(i * 97 + A.t * (10 + i % 7 * 4), H);
        rect((float)((i * 167) % W), y, 2, 2 + i % 3 * 3, RGB(255, 190, 160), 60);
    }
    glow(CX, CY + 30, radius * 1.5f, RGB(120, 60, 160), 120);
    disc(CX, CY + 16, radius + 3, RGB(40, 22, 58), 255);
    disc(CX, CY, radius, RGB(78, 62, 112), 255);
    disc(CX, CY, radius - 9, RGB(98, 80, 136), 255);
    for (float r = 45; r < radius - 20; r += 55) ring(CX, CY, r, RGB(160, 140, 200), 80);
    ring(CX, CY, radius, RGB(255, 190, 120), 255);
    ring(CX, CY, radius - 1, RGB(255, 190, 120), 200);
    for (int i = 0; i < nholes; i++) {
        disc(hole[i].x, hole[i].y, hole[i].r, RGB(20, 8, 30), 255);
        ring(hole[i].x, hole[i].y, hole[i].r, RGB(255, 150, 120), 200);
    }
    for (int i = 0; i < 2; i++) {
        float s = f[i].fall > 0 ? fmaxf(0, 1 - f[i].fall * 1.6f) : 1, x = f[i].x, y = f[i].y;
        if (s <= 0) continue;
        if (f[i].fall == 0) disc(x + 4, y + 8, PR, RGB(0, 0, 0), 80);
        glow(x, y, PR * 2.6f * s, FC[i], f[i].dash > 0 ? 230 : 110);
        disc(x, y, PR * s, RGB(FC[i].r / 2, FC[i].g / 2, FC[i].b / 2), 255);
        disc(x, y - 3 * s, (PR - 4) * s, FC[i], 255);
        float ex = x + f[i].fx * 8 * s, ey = y - 4 * s + f[i].fy * 8 * s;
        for (int k = -1; k <= 1; k += 2) {
            disc(ex - f[i].fy * k * 6 * s, ey + f[i].fx * k * 6 * s, 4 * s, RGB(255, 255, 255), 255);
            disc(ex - f[i].fy * k * 6 * s + f[i].fx * 2, ey + f[i].fx * k * 6 * s + f[i].fy * 2, 2 * s, RGB(20, 20, 30), 255);
        }
        if (f[i].brace < 0) { ring(x, y, PR + 6, RGB(255, 255, 255), 220); ring(x, y, PR + 8, FC[i], 220); }
        /* the dash meter */
        if (f[i].fall == 0) rect(x - 18, y + PR + 8, 36 * clampf(1 - f[i].cool / 1.1f, 0, 1), 4, f[i].cool <= 0 ? RGB(255, 255, 255) : FC[i], 230);
    }
    if (A.state == A_TITLE) return;
    for (int i = 0; i < 2; i++) {
        float x = i ? W - 40 : 40, d = i ? -1 : 1;
        text(i ? (humans > 1 ? "BLUE" : "CPU") : (humans > 1 ? "RED" : "YOU"), i ? W - 120 : 24, 20, 2.6f, FC[i], 255);
        for (int k = 0; k < WINS; k++) {
            disc(x + d * k * 26, 62, 9, RGB(60, 50, 80), 255);
            if (k < f[i].wins) disc(x + d * k * 26, 62, 8, FC[i], 255);
        }
    }
    textc(gp_prompt("P1: WASD  SPACE DASH  Q BRACE        P2: ARROWS  RCTRL DASH  RSHIFT BRACE", "STICK MOVES   {A} DASH   {X} BRACE"), W / 2.0f, H - 17, 1.7f, RGB(235, 225, 245), 230);
}
static void bot(In in[2]) {
    for (int p = 0; p < humans; p++) machine(p, &in[p], p ? 0.7f : 1.0f);
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    a_start(1);
    pause_t = 0;
    In none[2] = {0};
    f[1].x = CX + radius + 5;
    for (int i = 0; i < 70; i++) step(1.0f / 60, none);
    if (f[0].wins != 1 || rounds != 2 || A.score <= 0) { printf("check: a fall does not give the round (%d, %d)\n", f[0].wins, rounds); fails++; }
    pause_t = 0;
    for (int i = 0; i < 60 * 20; i++) step(1.0f / 60, none);
    if (radius >= 260) { printf("check: the floor does not shrink\n"); fails++; }
    f[0].wins = WINS - 1;
    f[1].x = CX + 400;
    for (int i = 0; i < 70; i++) step(1.0f / 60, none);
    if (A.state != A_OVER) { printf("check: no winner at five\n"); fails++; }
    return fails;
}
static void where(float xy[4]) { for (int i = 0; i < 2; i++) { xy[i * 2] = f[i].x; xy[i * 2 + 1] = f[i].y; } }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "rimfall", .title = "RIMFALL", .tagline = "SHOVE THEM OVER THE EDGE",
        .help_keys = "WASD/ARROWS MOVE   SPACE DASH   Q BRACE",
        .help_pad = "STICK MOVES   {A} DASH   {X} BRACE",
        .modes = {"1 PLAYER", "2 PLAYERS"}, .accent = {255, 160, 110}, .tune = 8,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
