/* Brass Tilt: a pinball table. Light the three gears to raise the multiplier,
 * drop the target bank for a bonus, and every full set tilts the table a
 * little steeper. Three balls each, one or two players in turn. */
#include "../../common/arcade.h"

#define L 250.0f
#define R 710.0f
#define BR 9.0f
#define NSEG 24
#define SUB 8

typedef struct { float ax, ay, bx, by, bounce; } Seg;
static const Seg SEG[] = {
    /* the walls, with a rounded head */
    {L, 560, L, 150, 0.4f}, {L, 150, 286, 84, 0.4f}, {286, 84, 356, 48, 0.4f}, {356, 48, 480, 34, 0.4f}, {480, 34, 604, 48, 0.4f},
    {604, 48, 674, 84, 0.4f}, {674, 84, R, 150, 0.4f}, {R, 150, R, 584, 0.4f},
    /* the launch lane */
    {668, 584, 668, 190, 0.4f}, {668, 584, R, 584, 0.2f},
    /* the lanes down to the flippers */
    {L, 430, 290, 470, 0.4f}, {290, 470, 372, 522, 0.3f}, {668, 430, 628, 470, 0.4f}, {628, 470, 546, 522, 0.3f},
    /* slingshots */
    {304, 380, 304, 438, 0.5f}, {304, 438, 352, 470, 0.5f}, {352, 470, 304, 380, 1.0f},
    {614, 380, 614, 438, 0.5f}, {614, 438, 566, 470, 0.5f}, {566, 470, 614, 380, 1.0f},
    /* the lane dividers at the top */
    {396, 86, 396, 122, 0.4f}, {460, 86, 460, 122, 0.4f}, {524, 86, 524, 122, 0.4f},
};
#define NS ((int)(sizeof SEG / sizeof *SEG))
static const struct { float x, y; } BUMP[3] = {{398, 190}, {522, 190}, {460, 268}};
#define BUMPR 26.0f
static const float FLIPX[2] = {372, 546};
#define FLIPY 522.0f
#define FLIPLEN 68.0f
#define REST 0.50f
#define UPA -0.48f

static struct { float x, y, vx, vy; } ball;
static bool pulling; /* the plunger is in hand: pressed since the serve */
static float flip[2], flipv[2], flash[3], charge, idle, save_t;
static int players, turn, balls[2], points[2], mult, sets, lane[3], drop[5], waiting, bumps;

static void tally(int n) {
    points[turn] += n * mult;
    int best = points[0] > points[1] ? points[0] : points[1];
    A.score = players > 1 ? best : points[0];
}
static void serve(void) {
    ball.x = 689;
    ball.y = 584 - BR;
    ball.vx = ball.vy = 0;
    waiting = 1;
    charge = 0;
    pulling = false;
    idle = 0;
}
static void reset(int mode) {
    players = mode == 1 ? 2 : 1;
    turn = 0;
    balls[0] = balls[1] = 3;
    points[0] = points[1] = 0;
    mult = 1;
    sets = 0;
    bumps = 0;
    memset(lane, 0, sizeof lane);
    memset(drop, 0, sizeof drop);
    memset(flash, 0, sizeof flash);
    flip[0] = flip[1] = REST;
    serve();
    banner(players > 1 ? "PLAYER 1" : "PULL THE PLUNGER");
}
static void flip_end(int i, float ang, float *x, float *y) {
    *x = FLIPX[i] + (i ? -1 : 1) * cosf(ang) * FLIPLEN;
    *y = FLIPY + sinf(ang) * FLIPLEN;
}
/* push the ball out of a segment; (svx, svy) is how that surface moves */
static float bounce_off(float ax, float ay, float bx, float by, float rad, float e, float svx, float svy) {
    float dx = bx - ax, dy = by - ay, t = clampf(((ball.x - ax) * dx + (ball.y - ay) * dy) / (dx * dx + dy * dy), 0, 1);
    float nx = ball.x - ax - dx * t, ny = ball.y - ay - dy * t, d = hypotf(nx, ny);
    if (d >= BR + rad || d < 0.001f) return 0;
    nx /= d;
    ny /= d;
    ball.x += nx * (BR + rad - d);
    ball.y += ny * (BR + rad - d);
    float vn = (ball.vx - svx) * nx + (ball.vy - svy) * ny;
    if (vn >= 0) return 0;
    ball.vx -= (1 + e) * vn * nx;
    ball.vy -= (1 + e) * vn * ny;
    return -vn;
}
static void kick(float x, float y, float speed) {
    float dx = ball.x - x, dy = ball.y - y, d = hypotf(dx, dy) + 0.001f;
    ball.vx = dx / d * speed;
    ball.vy = dy / d * speed;
}
static void physics(float dt) {
    ball.vy += (820 + sets * 70) * dt;
    float v = hypotf(ball.vx, ball.vy);
    if (v > 1500) { ball.vx *= 1500 / v; ball.vy *= 1500 / v; }
    ball.x += ball.vx * dt;
    ball.y += ball.vy * dt;
    for (int i = 0; i < NS; i++) {
        float hit = bounce_off(SEG[i].ax, SEG[i].ay, SEG[i].bx, SEG[i].by, 2, SEG[i].bounce > 0.9f ? 0.6f : SEG[i].bounce, 0, 0);
        if (hit > 90 && SEG[i].bounce > 0.9f) { /* a slingshot */
            ball.vx += ball.x < 460 ? 260 : -260;
            ball.vy -= 160;
            tally(25);
            tone(300, 700, 70, WV_SQUARE, 0.12f, 0);
        }
    }
    /* the one-way gate at the top of the launch lane */
    if (ball.x > 650 && ball.y < 190 && ball.vx > 0 && !waiting) bounce_off(668, 190, R, 150, 2, 0.3f, 0, 0);
    for (int i = 0; i < 2; i++) {
        float ex, ey;
        flip_end(i, flip[i], &ex, &ey);
        float dx = ex - FLIPX[i], dy = ey - FLIPY, t = clampf(((ball.x - FLIPX[i]) * dx + (ball.y - FLIPY) * dy) / (dx * dx + dy * dy), 0, 1);
        float r = t * FLIPLEN, side = i ? -1.0f : 1.0f;
        float svx = -side * sinf(flip[i]) * flipv[i] * r, svy = cosf(flip[i]) * flipv[i] * r;
        bounce_off(FLIPX[i], FLIPY, ex, ey, 7 - 3 * t, 0.25f, svx, svy);
    }
    for (int i = 0; i < 3; i++) {
        float dx = ball.x - BUMP[i].x, dy = ball.y - BUMP[i].y;
        if (hypotf(dx, dy) < BUMPR + BR) {
            kick(BUMP[i].x, BUMP[i].y, 560);
            flash[i] = 0.2f;
            bumps++;
            tally(100);
            tone(520 + 130.0f * i, 900 + 130.0f * i, 90, WV_SQUARE, 0.16f, 0);
            gp_rumble_to(players > 1 && gp_count() > 1 ? turn : 0, 0.35f, 70);
        }
    }
    /* the gears in the top lanes */
    for (int i = 0; i < 3; i++)
        if (!lane[i] && fabsf(ball.x - (364 + 64 * i)) < 22 && fabsf(ball.y - 104) < 12) {
            lane[i] = 1;
            tally(250);
            tone(880, 1320, 120, WV_TRI, 0.25f, 0);
        }
    if (lane[0] && lane[1] && lane[2]) {
        memset(lane, 0, sizeof lane);
        if (mult < 5) mult++;
        char b[32];
        snprintf(b, sizeof b, "MULTIPLIER x%d", mult);
        banner(b);
    }
    /* the drop targets along the left wall */
    for (int i = 0; i < 5; i++) {
        float ty = 232 + i * 28;
        if (!drop[i] && ball.x - BR < L + 14 && ball.y > ty - 11 && ball.y < ty + 11) {
            drop[i] = 1;
            ball.vx = 280;
            tally(150);
            tone(240, 180, 90, WV_NOISE, 0.25f, 0);
        }
    }
    if (drop[0] && drop[1] && drop[2] && drop[3] && drop[4]) {
        memset(drop, 0, sizeof drop);
        sets++;
        A.level = sets + 1;
        tally(2500);
        save_t = 8;
        banner("BANK DOWN: BALL SAVE");
        tone(523, 1046, 300, WV_TRI, 0.3f, 0);
    }
}
static void lost(void) {
    if (save_t > 0) { serve(); banner("SAVED"); return; }
    balls[turn]--;
    tone(330, 80, 600, WV_TRI, 0.3f, 0);
    gp_rumble_to(players > 1 && gp_count() > 1 ? turn : 0, 0.8f, 350);
    mult = 1;
    memset(lane, 0, sizeof lane);
    if (players > 1 && balls[!turn] > 0) turn = !turn;
    if (balls[turn] <= 0) {
        if (players > 1) {
            snprintf(A.who, sizeof A.who, points[1] > points[0] ? "P2" : "P1");
            game_over(points[1] > points[0] ? "PLAYER 2 WINS" : "PLAYER 1 WINS");
        } else game_over("TILT OUT");
        return;
    }
    serve();
    char b[32];
    if (players > 1) snprintf(b, sizeof b, "PLAYER %d", turn + 1);
    else snprintf(b, sizeof b, "%d BALL%s LEFT", balls[0], balls[0] > 1 ? "S" : "");
    banner(b);
}
static void step(float dt, const In in[2]) {
    /* with two pads each plays their own turn; one pad is handed over */
    In c = in[players > 1 && gp_count() > 1 ? turn : 0];
    if (players > 1 && gp_count() < 2) {
        c.lb |= in[1].lb; c.rb |= in[1].rb; c.a |= in[1].a; c.a_hit |= in[1].a_hit; c.mx = fabsf(c.mx) > 0.2f ? c.mx : in[1].mx;
    }
    bool press[2] = {c.lb || c.mx < -0.5f, c.rb || c.mx > 0.5f || c.x || c.b};
    for (int i = 0; i < 3; i++) flash[i] -= dt;
    if (save_t > 0 && !waiting) save_t -= dt;
    static bool was[2];
    for (int i = 0; i < 2; i++) {
        if (press[i] && !was[i]) {
            tone(110, 70, 60, WV_SQUARE, 0.15f, 0);
            /* the flippers move the lit gears, as on the real tables */
            int a = lane[0], b = lane[1], d = lane[2];
            if (i) { lane[0] = d; lane[1] = a; lane[2] = b; }
            else { lane[0] = b; lane[1] = d; lane[2] = a; }
        }
        was[i] = press[i];
    }
    float h = dt / SUB;
    for (int s = 0; s < SUB; s++) {
        for (int i = 0; i < 2; i++) {
            float to = press[i] ? UPA : REST, old = flip[i], sp = press[i] ? 17 : 9;
            flip[i] = to > flip[i] ? fminf(to, flip[i] + sp * h) : fmaxf(to, flip[i] - sp * h);
            flipv[i] = (flip[i] - old) / h;
        }
        if (!waiting) physics(h);
    }
    if (waiting) {
        if (c.a_hit) pulling = true;
        if (c.a && pulling) { charge = fminf(1, charge + dt * 1.1f); ball.y = 584 - BR + charge * 8; }
        else if (charge > 0) {
            ball.vy = -(900 + 620 * charge);
            ball.vx = 0;
            waiting = 0;
            charge = 0;
            pulling = false;
            tone(90, 500, 200, WV_NOISE, 0.25f, 0);
        }
        return;
    }
    if (ball.y > H + 20) { lost(); return; }
    /* a ball that rests somewhere is nudged; one back in the lane is served */
    if (ball.x > 668 && ball.y > 560 && fabsf(ball.vy) < 40) { waiting = 1; return; }
    idle = hypotf(ball.vx, ball.vy) < 25 && !press[0] && !press[1] ? idle + dt : 0;
    if (idle > 2) { ball.vy = -420; ball.vx = frange(-180, 180); idle = 0; }
}
static void thick(float ax, float ay, float bx, float by, float w, Col c) {
    float ang = atan2f(by - ay, bx - ax);
    box_at((ax + bx) / 2, (ay + by) / 2, hypotf(bx - ax, by - ay), w, ang, c, 255);
    disc(ax, ay, w / 2, c, 255);
    disc(bx, by, w / 2, c, 255);
}
static void gear(float x, float y, float r, float turned, Col c, int a) {
    for (int i = 0; i < 8; i++) box_at(x + cosf(turned + TAU * i / 8) * r, y + sinf(turned + TAU * i / 8) * r, r * 0.42f, r * 0.34f, turned + TAU * i / 8, c, a);
    disc(x, y, r, c, a);
    disc(x, y, r * 0.42f, RGB(40, 24, 30), a);
}
static void draw(void) {
    backdrop(RGB(20, 14, 24), RGB(36, 22, 20));
    SDL_FPoint field[10] = {{L, H}, {L, 150}, {286, 84}, {356, 48}, {480, 34}, {604, 48}, {674, 84}, {R, 150}, {R, H}, {L, H}};
    poly(field, 9, RGB(44, 34, 52), 255);
    glow(460, 230, 260, RGB(170, 90, 60), 90);
    for (int i = 0; i < 5; i++) ring(460, 330, 60 + i * 34.0f, RGB(214, 162, 100), 26);
    for (int i = 0; i < NS; i++) thick(SEG[i].ax, SEG[i].ay, SEG[i].bx, SEG[i].by, SEG[i].bounce > 0.9f ? 7 : 5, SEG[i].bounce > 0.9f ? RGB(255, 140, 90) : RGB(214, 170, 104));
    for (int i = 0; i < 3; i++) {
        bool on = flash[i] > 0;
        float x = BUMP[i].x, y = BUMP[i].y;
        if (on) glow(x, y, 60, RGB(255, 220, 130), 255);
        gear(x, y, on ? BUMPR + 1 : BUMPR - 4, A.t * (i % 2 ? -0.8f : 0.8f), on ? RGB(255, 226, 150) : RGB(190, 120, 70), 255);
        textc("100", x, y + 30, 1.3f, RGB(255, 226, 170), 180);
    }
    for (int i = 0; i < 3; i++) {
        float x = 364 + 64.0f * i;
        if (lane[i]) glow(x, 104, 30, RGB(120, 240, 180), 220);
        gear(x, 104, 10, A.t, lane[i] ? RGB(150, 255, 200) : RGB(96, 80, 96), 255);
    }
    for (int i = 0; i < 5; i++) rect(L + 4, 232 + i * 28 - 11, drop[i] ? 3 : 10, 22, drop[i] ? RGB(90, 70, 80) : RGB(110, 210, 255), 255);
    for (int i = 0; i < 2; i++) {
        float ex, ey;
        flip_end(i, flip[i], &ex, &ey);
        thick(FLIPX[i], FLIPY, ex, ey, 13, RGB(240, 220, 190));
        disc(FLIPX[i], FLIPY, 5, RGB(150, 60, 50), 255);
    }
    rect(680, 594 - charge * 4, 20, 6, RGB(200, 70, 60), 255);
    if (waiting && charge > 0) { rect(718, 584 - 200 * charge, 10, 200 * charge, RGB(255, 190, 90), 255); }
    disc(ball.x + 3, ball.y + 4, BR, RGB(0, 0, 0), 90);
    disc(ball.x, ball.y, BR, RGB(190, 200, 214), 255);
    disc(ball.x - 3, ball.y - 3, BR * 0.4f, RGB(255, 255, 255), 255);
    if (A.state == A_TITLE) return;
    Col brass = RGB(230, 186, 110), cream = RGB(246, 232, 206);
    char b[48];
    for (int p = 0; p < players; p++) {
        float y = 60 + p * 130.0f;
        text(players > 1 ? (p ? "PLAYER 2" : "PLAYER 1") : "SCORE", 40, y, 2.2f, players > 1 && p != turn ? RGB(130, 110, 100) : brass, 255);
        snprintf(b, sizeof b, "%d", points[p]);
        text(b, 40, y + 26, 3.6f, cream, 255);
        for (int i = 0; i < balls[p]; i++) disc(48 + i * 24.0f, y + 76, 8, RGB(190, 200, 214), 255);
    }
    snprintf(b, sizeof b, "x%d", mult);
    text("MULTIPLIER", 760, 60, 2.2f, brass, 255);
    text(b, 760, 86, 5, cream, 255);
    snprintf(b, sizeof b, "TILT %d", sets + 1);
    text(b, 760, 160, 2.2f, brass, 255);
    if (save_t > 0) text("BALL SAVE", 760, 200, 2.2f, RGB(130, 240, 180), 255);
    text(gp_prompt("LEFT/A  LEFT", "LB/LT  LEFT"), 740, 470, 1.8f, cream, 190);
    text(gp_prompt("RIGHT/D RIGHT", "RB/RT  RIGHT"), 740, 496, 1.8f, cream, 190);
    text(gp_prompt("SPACE: PLUNGER", "HOLD {A}: PLUNGER"), 740, 522, 1.8f, cream, 190);
}
static void bot(In in[2]) {
    static int tick;
    tick++;
    int p = players > 1 && gp_count() > 1 ? turn : 0;
    if (waiting) { in[p].a = tick % 90 < 30 + (int)(rnd() % 30); return; }
    if (ball.y > 470 && ball.vy > 0) {
        if (ball.x < 462 && ball.x > 366) in[p].lb = tick % 16 < 9;
        if (ball.x >= 456 && ball.x < 552) in[p].rb = tick % 16 < 9;
    }
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    a_start(0);
    In c[2] = {0};
    c[0].a = true;
    for (int i = 0; i < 70; i++) step(1.0f / 60, c);
    if (!waiting || charge > 0) { printf("check: a button already held pulls the plunger\n"); fails++; }
    c[0].a_hit = true;
    for (int i = 0; i < 70; i++) { step(1.0f / 60, c); c[0].a_hit = false; }
    c[0].a = false;
    for (int i = 0; i < 40; i++) step(1.0f / 60, c);
    if (waiting || ball.y > 500) { printf("check: the plunger does not launch (%.0f, %.0f)\n", ball.x, ball.y); fails++; }
    /* a ball never leaves through a wall */
    int out = 0;
    for (int i = 0; i < 60 * 40 && A.state == A_PLAY; i++) {
        In in[2] = {0};
        bot(in);
        step(1.0f / 60, in);
        out += !waiting && ball.y < H - 30 && (ball.x < L - 4 || ball.x > R + 4 || ball.y < 30);
    }
    if (out) { printf("check: the ball left the table (%d)\n", out); fails++; }
    a_start(0);
    balls[0] = 1;
    waiting = 0;
    ball.x = 460; ball.y = H + 40;
    step(1.0f / 60, c);
    if (A.state != A_OVER) { printf("check: the last drain does not end the game\n"); fails++; }
    return fails;
}
static void where(float xy[4]) { xy[0] = ball.x; xy[1] = ball.y; xy[2] = flip[0] * 100; xy[3] = (float)waiting; }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "brass-tilt", .title = "BRASS TILT", .tagline = "THREE BALLS, ONE TABLE",
        .help_keys = "LEFT/RIGHT FLIPPERS   HOLD SPACE PLUNGER",
        .help_pad = "LB/RB FLIPPERS   HOLD {A} PLUNGER",
        .modes = {"1 PLAYER", "2 PLAYERS"}, .accent = {230, 170, 100}, .tune = 11, .banner_y = 320, .cover_at = 12,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
