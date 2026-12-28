/* Apex Loop: a top-down racer. Three circuits, three laps, the whole track on
 * one screen, so two can race on it. Grass slows you; boost refills on the
 * track. A championship: points for every place. */
#include "../../common/arcade.h"

#define NPTS 240
#define NCAR 4
#define HALF 34.0f
#define LAPS 3
#define NTRACK 3

static const float CTRL[NTRACK][10][2] = {
    {{130, 140}, {400, 100}, {700, 110}, {860, 210}, {820, 400}, {840, 510}, {640, 530}, {480, 420}, {300, 530}, {110, 420}},
    {{120, 110}, {330, 170}, {480, 100}, {840, 110}, {850, 270}, {620, 290}, {610, 400}, {850, 470}, {560, 540}, {120, 500}},
    {{160, 100}, {790, 90}, {880, 190}, {700, 260}, {860, 400}, {780, 530}, {500, 460}, {420, 290}, {260, 530}, {90, 350}},
};
static const char *NAME[NTRACK] = {"HARBOUR", "SWITCHBACK", "THE KNOT"};
static float tx[NPTS], ty[NPTS];
static struct {
    float x, y, ang, v, boost, lap_t, best_lap, time, skid, skill;
    int at, progress, laps, place, points;
    bool done, human, boosting;
} car[NCAR];
static int track, humans;
static float count, flag_t;
static struct { float x, y; } skid[500];
static int nskid;

static float spline(float a, float b, float c, float d, float t) {
    return 0.5f * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t);
}
static void build(int k) {
    for (int i = 0; i < NPTS; i++) {
        float u = i * 10.0f / NPTS, t = u - (int)u;
        int s = (int)u;
        const float *a = CTRL[k][(s + 9) % 10], *b = CTRL[k][s], *c = CTRL[k][(s + 1) % 10], *d = CTRL[k][(s + 2) % 10];
        tx[i] = spline(a[0], b[0], c[0], d[0], t);
        ty[i] = spline(a[1], b[1], c[1], d[1], t);
    }
}
static void grid(void) {
    build(track);
    float a = atan2f(ty[1] - ty[0], tx[1] - tx[0]);
    for (int i = 0; i < NCAR; i++) {
        int at = (NPTS - 4 - i * 4) % NPTS;
        float side = i % 2 ? 14 : -14;
        int points = car[i].points;
        car[i] = (__typeof__(car[0])){.x = tx[at] - sinf(a) * side, .y = ty[at] + cosf(a) * side, .ang = a, .at = at,
                                      .progress = at - NPTS, .human = i < humans, .boost = 1, .points = points,
                                      .skill = 0.93f - 0.035f * (i - humans)};
    }
    count = 3.5f;
    flag_t = 0;
    nskid = 0;
    char b[48];
    snprintf(b, sizeof b, "ROUND %d: %s", track + 1, NAME[track]);
    banner(b);
    A.level = track + 1;
}
static void reset(int mode) {
    humans = mode == 1 ? 2 : 1;
    track = 0;
    memset(car, 0, sizeof car);
    grid();
}
static float off_track(int i) { /* distance to the centre line, and where on it */
    float best = 1e12f;
    int at = car[i].at;
    for (int k = -8; k <= 8; k++) {
        int p = (car[i].at + k + NPTS) % NPTS;
        float d = (tx[p] - car[i].x) * (tx[p] - car[i].x) + (ty[p] - car[i].y) * (ty[p] - car[i].y);
        if (d < best) { best = d; at = p; }
    }
    int move = at - car[i].at;
    if (move > NPTS / 2) move -= NPTS;
    if (move < -NPTS / 2) move += NPTS;
    car[i].progress += move;
    car[i].at = at;
    return sqrtf(best);
}
static void drive(int i, float steer, float gas, float brake, bool boost, float dt) {
    float d = off_track(i);
    bool grass = d > HALF;
    boost = boost && car[i].boost > 0.02f && gas > 0.1f;
    car[i].boosting = boost;
    float top = (grass ? 120 : 250) * (car[i].human ? 1 : car[i].skill) * (boost ? 1.4f : 1);
    float acc = gas * (boost ? 380 : 210) - brake * 340;
    car[i].v += acc * dt;
    car[i].v *= 1 - (grass ? 1.5f : 0.35f) * dt * (gas > 0 ? 0.3f : 1);
    if (car[i].v > top) car[i].v += (top - car[i].v) * fminf(1, dt * 5);
    if (car[i].v < -70) car[i].v = -70;
    float grip = clampf(fabsf(car[i].v) / 70, 0, 1) * (car[i].v < 0 ? -1 : 1);
    car[i].ang += steer * 3.2f * grip * dt * (1 - fabsf(car[i].v) / 900);
    car[i].x = clampf(car[i].x + cosf(car[i].ang) * car[i].v * dt, 8, W - 8);
    car[i].y = clampf(car[i].y + sinf(car[i].ang) * car[i].v * dt, 8, H - 8);
    car[i].boost = clampf(car[i].boost + (boost ? -0.55f : grass ? 0 : 0.09f) * dt, 0, 1);
    if (fabsf(steer) > 0.75f && car[i].v > 160 && !grass) {
        skid[nskid % 500].x = car[i].x - cosf(car[i].ang) * 8;
        skid[nskid % 500].y = car[i].y - sinf(car[i].ang) * 8;
        nskid++;
    }
    if (boost && rnd() % 2) burst(car[i].x - cosf(car[i].ang) * 12, car[i].y - sinf(car[i].ang) * 12, 1, 60, RGB(255, 170, 60));
    if (grass && car[i].v > 90 && car[i].human) { gp_rumble_to(i, 0.25f, 60); if (rnd() % 3 == 0) burst(car[i].x, car[i].y, 1, 40, RGB(70, 130, 70)); }
}
static void step(float dt, const In in[2]) {
    static const int PTS[] = {10, 6, 4, 2};
    if (count > 0) {
        int before = (int)ceilf(count);
        count -= dt;
        int now = (int)ceilf(count);
        if (now != before && now <= 3) tone(now ? 440 : 880, now ? 440 : 880, now ? 150 : 400, WV_SQUARE, 0.2f, 0);
        return;
    }
    for (int i = 0; i < NCAR; i++) {
        float steer = 0, gas = 0, brake = 0;
        bool boost = false;
        if (car[i].done) brake = car[i].v > 0 ? 0.5f : 0;
        else if (car[i].human) {
            const In *c = &in[i];
            steer = c->mx;
            gas = c->a || c->my < -0.5f ? 1 : gp_trigger(i, true);
            brake = c->my > 0.5f || c->x ? 1 : gp_trigger(i, false);
            /* RT is the throttle, so boost is on the shoulder, B or Shift */
            boost = c->b || gp_down(i, SDL_CONTROLLER_BUTTON_RIGHTSHOULDER);
        } else {
            int look = (car[i].at + 9 + (int)(car[i].v / 40)) % NPTS;
            float want = atan2f(ty[look] - car[i].y, tx[look] - car[i].x), diff = remainderf(want - car[i].ang, TAU);
            steer = clampf(diff * 2.6f, -1, 1);
            gas = fabsf(diff) > 0.8f && car[i].v > 170 ? 0.2f : 1;
            boost = fabsf(diff) < 0.12f && car[i].boost > 0.6f;
        }
        drive(i, steer, gas, brake, boost, dt);
        if (!car[i].done) {
            car[i].time += dt;
            car[i].lap_t += dt;
            if (car[i].progress >= (car[i].laps + 1) * NPTS) {
                car[i].laps++;
                if (car[i].best_lap == 0 || car[i].lap_t < car[i].best_lap) car[i].best_lap = car[i].lap_t;
                car[i].lap_t = 0;
                if (car[i].human) tone(660, 990, 200, WV_TRI, 0.25f, 0);
                if (car[i].laps >= LAPS) {
                    car[i].done = true;
                    int place = 0;
                    for (int k = 0; k < NCAR; k++) place += car[k].done;
                    car[i].place = place;
                    car[i].points += PTS[place - 1];
                    if (car[i].human) {
                        /* score: 100 a championship point, and a second is worth 10 under par */
                        int bonus = (int)fmaxf(0, (90 - car[i].time) * 10);
                        int s = car[i].points * 100 + bonus;
                        if (s > A.score) { A.score = s; snprintf(A.who, sizeof A.who, humans > 1 ? "P%d" : "YOU", i + 1); }
                        char b[32];
                        snprintf(b, sizeof b, "%sPLACE %d", humans > 1 ? (i ? "P2 " : "P1 ") : "", place);
                        banner(b);
                        gp_rumble_to(i, 0.8f, 300);
                    }
                }
            }
        }
    }
    for (int i = 0; i < NCAR; i++)
        for (int k = i + 1; k < NCAR; k++) {
            float dx = car[k].x - car[i].x, dy = car[k].y - car[i].y, d = hypotf(dx, dy);
            if (d > 0.01f && d < 21) {
                float push = (21 - d) / 2 / d;
                car[i].x -= dx * push; car[i].y -= dy * push;
                car[k].x += dx * push; car[k].y += dy * push;
                if (fabsf(car[i].v - car[k].v) > 50) {
                    tone(120, 60, 80, WV_NOISE, 0.15f, 0);
                    if (car[i].human) gp_rumble_to(i, 0.5f, 120);
                    if (car[k].human) gp_rumble_to(k, 0.5f, 120);
                }
                float avg = (car[i].v + car[k].v) / 2;
                car[i].v += (avg - car[i].v) * 0.3f; car[k].v += (avg - car[k].v) * 0.3f;
            }
        }
    bool all = true;
    for (int i = 0; i < humans; i++) all = all && car[i].done;
    if (all) {
        flag_t += dt;
        if (flag_t > 2.5f) {
            /* the ones still out get the places left, by how far they are */
            for (;;) {
                int lead = -1, place = 1;
                for (int k = 0; k < NCAR; k++) {
                    if (car[k].done) place++;
                    else if (lead < 0 || car[k].progress > car[lead].progress) lead = k;
                }
                if (lead < 0) break;
                car[lead].done = true;
                car[lead].points += PTS[place - 1];
            }
            if (track + 1 < NTRACK) { track++; grid(); }
            else {
                int best = 0;
                for (int k = 1; k < NCAR; k++) if (car[k].points > car[best].points) best = k;
                game_over(best < humans ? (humans > 1 ? (best ? "P2 TAKES THE CUP" : "P1 TAKES THE CUP") : "THE CUP IS YOURS") : "CHAMPIONSHIP OVER");
            }
        }
    }
}
static const Col CC[NCAR] = {{255, 80, 80}, {80, 190, 255}, {255, 210, 70}, {180, 120, 255}};
static void strip(float half, Col c) {
    for (int i = 0; i < NPTS; i++) {
        int k = (i + 1) % NPTS;
        float dx = tx[k] - tx[i], dy = ty[k] - ty[i], l = hypotf(dx, dy) + 0.001f, nx = -dy / l * half, ny = dx / l * half;
        SDL_FPoint p[4] = {{tx[i] + nx, ty[i] + ny}, {tx[k] + nx, ty[k] + ny}, {tx[k] - nx, ty[k] - ny}, {tx[i] - nx, ty[i] - ny}};
        poly(p, 4, c, 255);
        disc(tx[k], ty[k], half, c, 255);
    }
}
/* woods, ponds and tents, only where no road is near */
static void scenery(void) {
    unsigned h = 977u + (unsigned)track * 131u;
    for (int i = 0; i < 150; i++) {
        h = h * 1103515245u + 12345u;
        float x = (float)((h >> 8) % W), y = (float)((h >> 19) % H), near = 1e9f;
        for (int k = 0; k < NPTS; k += 3) near = fminf(near, hypotf(tx[k] - x, ty[k] - y));
        float r = 9 + (float)(h % 9);
        if (near < HALF + 14 + r) continue;
        if (i % 29 == 7 && near > HALF + 60) {
            disc(x, y, 34, RGB(60, 110, 130), 255);
            disc(x - 4, y - 4, 26, RGB(80, 150, 180), 255);
        } else if (i % 17 == 3) {
            box_at(x + 3, y + 4, 34, 22, 0, RGB(0, 0, 0), 70);
            box_at(x, y, 34, 22, 0, RGB(220, 220, 228), 255);
            box_at(x, y - 5, 34, 6, 0, i % 2 ? RGB(220, 70, 70) : RGB(70, 130, 220), 255);
        } else {
            disc(x + 3, y + 5, r, RGB(0, 0, 0), 60);
            disc(x, y, r, RGB(28, 104, 64), 255);
            disc(x - r / 3, y - r / 3, r / 2, RGB(64, 146, 82), 255);
        }
    }
}
static void draw(void) {
    backdrop(RGB(30, 84, 58), RGB(18, 56, 48));
    scenery();

    for (int i = 0; i < NPTS; i++) {
        /* kerbs */
        Col c = (i / 3) % 2 ? RGB(230, 230, 235) : RGB(220, 60, 60);
        disc(tx[i], ty[i], HALF + 6, c, 255);
    }
    strip(HALF, RGB(62, 66, 82));
    for (int i = 0; i < NPTS; i += 6) line(tx[i], ty[i], tx[(i + 3) % NPTS], ty[(i + 3) % NPTS], RGB(120, 126, 150), 160);
    for (int i = 0; i < nskid && i < 500; i++) rect(skid[i].x - 2, skid[i].y - 2, 4, 4, RGB(25, 26, 34), 200);
    float a = atan2f(ty[1] - ty[0], tx[1] - tx[0]);
    for (int i = -4; i < 4; i++)
        for (int j = 0; j < 2; j++)
            box_at(tx[0] - sinf(a) * (i * 8 + 4) + cosf(a) * (j * 8), ty[0] + cosf(a) * (i * 8 + 4) + sinf(a) * (j * 8), 8, 8, a,
                   (i + j) & 1 ? RGB(20, 20, 20) : RGB(245, 245, 245), 255);
    for (int i = NCAR - 1; i >= 0; i--) {
        float x = car[i].x, y = car[i].y, g = car[i].ang;
        box_at(x + 4, y + 5, 29, 17, g, RGB(0, 0, 0), 90);
        for (int w = 0; w < 4; w++) {
            float ox = w < 2 ? 9 : -9, oy = w % 2 ? 8.5f : -8.5f;
            box_at(x + ox * cosf(g) - oy * sinf(g), y + ox * sinf(g) + oy * cosf(g), 8, 5, g, RGB(20, 20, 24), 255);
        }
        box_at(x, y, 29, 15, g, CC[i], 255);
        box_at(x - cosf(g) * 2, y - sinf(g) * 2, 10, 10, g, RGB(30, 40, 60), 255);
        box_at(x + cosf(g) * 11, y + sinf(g) * 11, 4, 11, g, RGB(245, 245, 245), 255);
        if (car[i].human && humans > 1) textc(i ? "P2" : "P1", x, y - 26, 1.6f, CC[i], 255);
    }
    if (A.state == A_TITLE) return;
    for (int i = 0; i < humans; i++) {
        float x = i ? W - 250 : 14;
        rect(x, 8, 236, 58, RGB(8, 10, 20), 190);
        char b[64];
        snprintf(b, sizeof b, "LAP %d/%d  %02d:%04.1f", car[i].laps + 1 > LAPS ? LAPS : car[i].laps + 1, LAPS, (int)car[i].time / 60, fmodf(car[i].time, 60));
        text(b, x + 10, 16, 2, CC[i], 255);
        snprintf(b, sizeof b, "%d PTS", car[i].points);
        text(b, x + 10, 40, 1.8f, RGB(230, 235, 250), 255);
        rect(x + 110, 42, 110, 10, RGB(60, 62, 80), 255);
        rect(x + 110, 42, 110 * car[i].boost, 10, RGB(255, 170, 60), 255);
    }
    if (count > 0 && count <= 3) {
        char b[4];
        snprintf(b, sizeof b, "%d", (int)ceilf(count));
        textc(b, W / 2.0f, H / 2.0f - 40, 10, RGB(255, 255, 255), 255);
    }
    textc(gp_prompt("P1: WASD  SPACE GAS  SHIFT BOOST     P2: ARROWS  RCTRL GAS  RSHIFT BOOST", "STICK STEERS   RT/{A} GAS   LT/{X} BRAKE   RB/{B} BOOST"), W / 2.0f, H - 17, 1.7f, RGB(220, 225, 240), 230);
}
static void bot(In in[2]) {
    for (int p = 0; p < humans; p++) {
        int look = (car[p].at + 9 + (int)(car[p].v / 40)) % NPTS;
        float want = atan2f(ty[look] - car[p].y, tx[look] - car[p].x), diff = remainderf(want - car[p].ang, TAU);
        in[p].mx = clampf(diff * 2.6f, -1, 1);
        in[p].a = fabsf(diff) < 0.8f || car[p].v < 170;
        in[p].b = fabsf(diff) < 0.1f;
    }
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    for (int k = 0; k < NTRACK; k++) {
        build(k);
        for (int i = 0; i < NPTS; i++) {
            if (tx[i] < HALF || tx[i] > W - HALF || ty[i] < HALF || ty[i] > H - HALF) { printf("check: track %d leaves the screen at %d (%.0f,%.0f)\n", k, i, tx[i], ty[i]); fails++; break; }
        }
    }
    a_start(0);
    In bots[2] = {0};
    for (int f = 0; f < 60 * 70 && !car[0].done; f++) { memset(bots, 0, sizeof bots); bot(bots); step(1.0f / 60, bots); }
    if (!car[0].done || car[0].laps != LAPS || car[0].best_lap <= 0 || A.score <= 0) { printf("check: a lap bot cannot finish (laps %d)\n", car[0].laps); fails++; }
    return fails;
}
static void where(float xy[4]) { for (int i = 0; i < 2; i++) { xy[i * 2] = car[i].x; xy[i * 2 + 1] = car[i].y; } }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "apex-loop", .title = "APEX LOOP", .tagline = "THREE ROUNDS FOR THE CUP",
        .help_keys = "WASD/ARROWS DRIVE   SPACE GAS   SHIFT BOOST",
        .help_pad = "STICK STEERS   RT/{A} GAS   LT/{X} BRAKE   RB/{B} BOOST",
        .modes = {"1 PLAYER", "2 PLAYERS"}, .accent = {255, 120, 90}, .tune = 5,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
