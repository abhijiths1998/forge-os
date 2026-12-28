/* Rift Ring: a twin-stick arena shooter. Hold the ring against what comes out
 * of the rifts; kills without being hit raise the multiplier. */
#include "../../common/arcade.h"

#define AX 480
#define AY 300
#define AR 270
#define NE 120
#define NB 240

enum { E_DART, E_WEAVE, E_BRUTE, E_SEED, E_GUN };
static struct { bool on; int kind, hp; float x, y, vx, vy, t, warn, flash; } en[NE];
static struct { bool on, foe; float x, y, vx, vy, life; } bl[NB];
static struct { float x, y, vx, vy, ang, cool, dash, dash_cd, inv; int lives, bombs, chain; } P;
static float spawn_t, wave_t;
static int wave, queued;

static int alive(void) { int n = 0; for (int i = 0; i < NE; i++) n += en[i].on; return n; }
static float radius(int kind) { return kind == E_BRUTE ? 25 : kind == E_SEED ? 11 : kind == E_GUN ? 19 : 15; }

static void spawn(int kind, float x, float y, float warn) {
    for (int i = 0; i < NE; i++)
        if (!en[i].on) {
            en[i] = (__typeof__(en[0])){true, kind, kind == E_BRUTE ? 6 : kind == E_GUN ? 3 : kind == E_DART || kind == E_SEED ? 1 : 2,
                                        x, y, 0, 0, frange(0, 6), warn, 0};
            return;
        }
}
static void shoot(float x, float y, float ang, float speed, bool foe) {
    for (int i = 0; i < NB; i++)
        if (!bl[i].on) {
            bl[i] = (__typeof__(bl[0])){true, foe, x, y, cosf(ang) * speed, sinf(ang) * speed, foe ? 4.0f : 0.9f};
            return;
        }
}
static void reset(int mode) {
    (void)mode;
    memset(en, 0, sizeof en);
    memset(bl, 0, sizeof bl);
    P = (__typeof__(P)){.x = AX, .y = AY, .ang = -1.57f, .lives = 3, .bombs = 2, .inv = 1.5f};
    wave = queued = 0;
    wave_t = 1.0f;
    spawn_t = 0;
}
static void kill_enemy(int i) {
    static const int pts[] = {50, 80, 200, 20, 150};
    en[i].on = false;
    P.chain++;
    int mult = 1 + P.chain / 12;
    if (mult > 8) mult = 8;
    A.score += pts[en[i].kind] * mult;
    burst(en[i].x, en[i].y, en[i].kind == E_BRUTE ? 40 : 14, 320, A.g->accent);
    tone(300, 60, 110, WV_NOISE, 0.18f, 0);
    if (en[i].kind == E_BRUTE) {
        gp_rumble(0.5f, 160);
        A.shake = 0.2f;
        for (int k = 0; k < 3; k++) spawn(E_SEED, en[i].x + frange(-18, 18), en[i].y + frange(-18, 18), 0.2f);
    }
}
static void hurt(void) {
    if (P.inv > 0) return;
    P.lives--;
    P.chain = 0;
    P.inv = 2.0f;
    A.shake = 0.45f;
    gp_rumble(1.0f, 400);
    tone(200, 40, 450, WV_SQUARE, 0.3f, 0);
    burst(P.x, P.y, 60, 420, RGB(255, 255, 255));
    for (int i = 0; i < NE; i++)
        if (en[i].on && hypotf(en[i].x - P.x, en[i].y - P.y) < 140) kill_enemy(i);
    for (int i = 0; i < NB; i++) bl[i].on = bl[i].on && !bl[i].foe;
    if (P.lives <= 0) game_over("THE RING FELL");
}
static void step(float dt, const In in[2]) {
    const In *c = &in[0];
    float ml = hypotf(c->mx, c->my), mx = c->mx, my = c->my;
    if (ml > 1) { mx /= ml; my /= ml; }
    float ax = c->ax, ay = c->ay;
    bool firing = ax * ax + ay * ay > 0.1f;
    if (!firing && c->mouse_down) { ax = c->mouse_x - P.x; ay = c->mouse_y - P.y; firing = true; }
    if (firing) P.ang = atan2f(ay, ax);
    else if (ml > 0.2f) P.ang = atan2f(my, mx);
    /* a button held also fires ahead, for pads and keyboards with one stick */
    if (c->rb || c->x) firing = true;
    if ((c->a_hit || c->lb_hit) && P.dash_cd <= 0) {
        P.dash = 0.16f;
        P.dash_cd = 0.9f;
        P.inv = fmaxf(P.inv, 0.25f);
        tone(200, 800, 90, WV_NOISE, 0.12f, 0);
    }
    float sp = P.dash > 0 ? 900 : 270;
    P.vx += (mx * sp - P.vx) * fminf(1, dt * 16);
    P.vy += (my * sp - P.vy) * fminf(1, dt * 16);
    P.x += P.vx * dt;
    P.y += P.vy * dt;
    float d = hypotf(P.x - AX, P.y - AY);
    if (d > AR - 12) { P.x = AX + (P.x - AX) / d * (AR - 12); P.y = AY + (P.y - AY) / d * (AR - 12); }
    P.dash -= dt; P.dash_cd -= dt; P.inv -= dt; P.cool -= dt;
    if (firing && P.cool <= 0) {
        P.cool = 0.09f;
        shoot(P.x + cosf(P.ang) * 14, P.y + sinf(P.ang) * 14, P.ang + frange(-0.04f, 0.04f), 720, false);
        tone(900, 500, 35, WV_SQUARE, 0.04f, 0);
    }
    if ((c->b_hit || c->y_hit) && P.bombs > 0) {
        P.bombs--;
        A.shake = 0.4f;
        gp_rumble(0.9f, 350);
        tone(120, 30, 600, WV_NOISE, 0.35f, 0);
        burst(P.x, P.y, 120, 700, RGB(120, 220, 255));
        for (int i = 0; i < NB; i++) bl[i].on = bl[i].on && !bl[i].foe;
        for (int i = 0; i < NE; i++)
            if (en[i].on) { en[i].hp -= 4; if (en[i].hp <= 0) kill_enemy(i); }
    }

    /* waves: each one brings more and newer things */
    if (!queued && !alive()) {
        wave_t -= dt;
        if (wave_t <= 0) {
            wave++;
            A.level = wave;
            queued = 6 + wave * 3;
            if (queued > 60) queued = 60;
            char b[32];
            snprintf(b, sizeof b, "WAVE %d", wave);
            banner(b);
            if (wave > 1 && wave % 4 == 1 && P.bombs < 3) P.bombs++;
            if (wave > 1 && wave % 5 == 0 && P.lives < 5) P.lives++;
            wave_t = 1.2f;
        }
    }
    spawn_t -= dt;
    if (queued > 0 && spawn_t <= 0) {
        spawn_t = fmaxf(0.16f, 0.75f - wave * 0.05f);
        float a = frand() * TAU;
        int roll = (int)(rnd() % 100);
        int kind = wave >= 4 && roll < 12 ? E_GUN : wave >= 3 && roll < 26 ? E_BRUTE : wave >= 2 && roll < 55 ? E_WEAVE : E_DART;
        float x = AX + cosf(a) * (AR - 24), y = AY + sinf(a) * (AR - 24);
        if (hypotf(x - P.x, y - P.y) > 150) { spawn(kind, x, y, 0.7f); queued--; }
    }
    for (int i = 0; i < NE; i++) {
        if (!en[i].on) continue;
        if (en[i].warn > 0) { en[i].warn -= dt; continue; }
        en[i].t += dt;
        en[i].flash -= dt;
        float dx = P.x - en[i].x, dy = P.y - en[i].y, dl = hypotf(dx, dy) + 0.001f;
        dx /= dl; dy /= dl;
        float v = en[i].kind == E_DART ? 150 + wave * 4 : en[i].kind == E_WEAVE ? 130 : en[i].kind == E_BRUTE ? 70 : en[i].kind == E_SEED ? 190 : 90;
        float tx = dx * v, ty = dy * v;
        if (en[i].kind == E_WEAVE) { tx += -dy * sinf(en[i].t * 5) * 170; ty += dx * sinf(en[i].t * 5) * 170; }
        if (en[i].kind == E_GUN) {
            if (dl < 200) { tx = -tx; ty = -ty; }
            else if (dl < 260) { tx = -dy * v; ty = dx * v; }
            if (fmodf(en[i].t, 2.2f) < dt) { shoot(en[i].x, en[i].y, atan2f(dy, dx), 210, true); tone(500, 200, 90, WV_TRI, 0.12f, 0); }
        }
        en[i].vx += (tx - en[i].vx) * fminf(1, dt * 4);
        en[i].vy += (ty - en[i].vy) * fminf(1, dt * 4);
        en[i].x += en[i].vx * dt;
        en[i].y += en[i].vy * dt;
        float r = hypotf(en[i].x - AX, en[i].y - AY), lim = AR - radius(en[i].kind);
        if (r > lim) { en[i].x = AX + (en[i].x - AX) / r * lim; en[i].y = AY + (en[i].y - AY) / r * lim; }
        if (hypotf(en[i].x - P.x, en[i].y - P.y) < radius(en[i].kind) + 7) hurt();
    }
    for (int i = 0; i < NB; i++) {
        if (!bl[i].on) continue;
        bl[i].life -= dt;
        bl[i].x += bl[i].vx * dt;
        bl[i].y += bl[i].vy * dt;
        if (bl[i].life <= 0 || hypotf(bl[i].x - AX, bl[i].y - AY) > AR) { bl[i].on = false; continue; }
        if (bl[i].foe) {
            if (hypotf(bl[i].x - P.x, bl[i].y - P.y) < 9) { bl[i].on = false; hurt(); }
            continue;
        }
        for (int k = 0; k < NE; k++)
            if (en[k].on && en[k].warn <= 0 && hypotf(bl[i].x - en[k].x, bl[i].y - en[k].y) < radius(en[k].kind) + 4) {
                bl[i].on = false;
                en[k].flash = 0.08f;
                if (--en[k].hp <= 0) kill_enemy(k);
                else tone(600, 400, 30, WV_TRI, 0.1f, 0);
                break;
            }
    }
}
static void draw(void) {
    backdrop(RGB(10, 8, 26), RGB(4, 4, 12));
    Col acc = A.g->accent;
    for (int i = 0; i < 120; i++) {
        float x = fmodf(i * 211.7f, W), y = fmodf(i * 97.3f + A.t * (3 + i % 5), H);
        rect(x, y, 2, 2, RGB(190, 200, 255), 40 + (i % 4) * 30);
    }
    glow(AX, AY, AR * 1.25f, RGB(70, 40, 140), 150);

    for (int r = 60; r < AR; r += 54) ring(AX, AY, (float)r, RGB(90, 80, 170), 45);
    for (int i = 0; i < 12; i++) line(AX, AY, AX + cosf(i * TAU / 12 + A.t * 0.05f) * AR, AY + sinf(i * TAU / 12 + A.t * 0.05f) * AR, RGB(90, 80, 170), 30);
    for (int k = 0; k < 4; k++) ring(AX, AY, AR + k, acc, 220 - k * 50);
    for (int i = 0; i < NB; i++)
        if (bl[i].on) {
            Col c = bl[i].foe ? RGB(255, 90, 90) : RGB(150, 240, 255);
            glow(bl[i].x, bl[i].y, bl[i].foe ? 16 : 10, c, 220);
            disc(bl[i].x, bl[i].y, bl[i].foe ? 5 : 2.5f, c, 255);
        }
    static const Col ec[] = {{255, 90, 140}, {255, 180, 60}, {170, 90, 255}, {255, 120, 220}, {110, 255, 160}};
    for (int i = 0; i < NE; i++) {
        if (!en[i].on) continue;
        float r = radius(en[i].kind), a = atan2f(en[i].vy, en[i].vx);
        Col c = en[i].flash > 0 ? RGB(255, 255, 255) : ec[en[i].kind];
        if (en[i].warn > 0) { ring(en[i].x, en[i].y, r + en[i].warn * 30, c, 190); continue; }
        glow(en[i].x, en[i].y, r * 2.4f, c, 120);
        if (en[i].kind == E_DART || en[i].kind == E_SEED) ngon(en[i].x, en[i].y, r + 2, 3, a, c, 255);
        else if (en[i].kind == E_WEAVE) ngon(en[i].x, en[i].y, r + 1, 4, en[i].t * 4, c, 255);
        else if (en[i].kind == E_BRUTE) { ngon(en[i].x, en[i].y, r, 6, en[i].t, c, 255); ngon(en[i].x, en[i].y, r * 0.5f, 6, -en[i].t * 2, RGB(30, 10, 60), 255); }
        else { ngon(en[i].x, en[i].y, r, 8, 0, c, 255); box_at(en[i].x, en[i].y, r * 1.8f, 5, atan2f(P.y - en[i].y, P.x - en[i].x), RGB(20, 60, 40), 255); }
    }
    if (A.state != A_TITLE && (P.inv <= 0 || fmodf(A.t * 12, 2) < 1)) {
        glow(P.x, P.y, 42, acc, 180);
        ngon(P.x, P.y, 16, 3, P.ang, RGB(240, 252, 255), 255);
        ngon(P.x - cosf(P.ang) * 3, P.y - sinf(P.ang) * 3, 7, 3, P.ang, acc, 255);
    }
    if (A.state != A_TITLE) {
        char b[48];
        snprintf(b, sizeof b, "SCORE %d", A.score);
        text(b, 20, 18, 2.6f, RGB(240, 244, 255), 255);
        snprintf(b, sizeof b, "X%d", 1 + (P.chain / 12 > 7 ? 7 : P.chain / 12));
        text(b, 20, 48, 2.6f, acc, 255);
        for (int i = 0; i < P.lives; i++) ngon(W - 30 - i * 30, 30, 11, 3, -1.57f, RGB(240, 252, 255), 255);
        for (int i = 0; i < P.bombs; i++) { glow(W - 30 - i * 30, 60, 16, RGB(120, 220, 255), 220); disc(W - 30 - i * 30, 60, 6, RGB(160, 235, 255), 255); }
        textc(gp_prompt("WASD MOVE  ARROWS/IJKL OR MOUSE AIM+FIRE  SPACE DASH  E BOMB", "RIGHT STICK AIMS AND FIRES  {A} DASH  {B} BOMB"), W / 2.0f, H - 16, 1.7f, RGB(190, 195, 235), 210);
    }
}
static void bot(In in[2]) {
    /* a crowd just before the cover is taken, so it shows a fight */
    static bool staged;
    if (!staged && A.state_t > 13.1f) {
        staged = true;
        for (int i = 0; i < 16; i++) spawn(i % 5, AX + cosf(i * 0.39f + 0.3f) * (170 + i % 3 * 28), AY + sinf(i * 0.39f + 0.3f) * (170 + i % 3 * 28), 0);
    }
    int best = -1;
    float bd = 1e9f;
    for (int i = 0; i < NE; i++)
        if (en[i].on && en[i].warn <= 0) {
            float d = hypotf(en[i].x - P.x, en[i].y - P.y);
            if (d < bd) { bd = d; best = i; }
        }
    if (best >= 0) {
        in[0].ax = (en[best].x - P.x) / bd;
        in[0].ay = (en[best].y - P.y) / bd;
    }
    float a = A.t * 0.9f;
    in[0].mx = (AX + cosf(a) * 150 - P.x) / 60;
    in[0].my = (AY + sinf(a) * 150 - P.y) / 60;
    in[0].mx = clampf(in[0].mx, -1, 1);
    in[0].my = clampf(in[0].my, -1, 1);
    in[0].a = best >= 0 && bd < 60;
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    a_start(0);
    spawn(E_DART, 100, 100, 0);
    int before = A.score;
    for (int i = 0; i < NE; i++) if (en[i].on) kill_enemy(i);
    if (A.score != before + 50 || P.chain != 1) { printf("check: kill score\n"); fails++; }
    P.inv = 0; hurt();
    if (P.lives != 2 || P.chain != 0) { printf("check: hurt\n"); fails++; }
    hurt();
    if (P.lives != 2) { printf("check: no second hit while safe\n"); fails++; }
    P.inv = 0; hurt(); P.inv = 0; hurt();
    if (A.state != A_OVER) { printf("check: game over\n"); fails++; }
    return fails;
}
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "rift-ring", .title = "RIFT RING", .tagline = "HOLD THE RING",
        .help_keys = "WASD MOVE   ARROWS/MOUSE AIM AND FIRE   SPACE DASH   E BOMB",
        .help_pad = "LEFT STICK MOVE   RIGHT STICK FIRE   {A} DASH   {B} BOMB",
        .modes = {"PLAY"}, .accent = {120, 180, 255}, .tune = 3, .cover_at = 14,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check};
    return arcade_main(argc, argv, &g);
}
