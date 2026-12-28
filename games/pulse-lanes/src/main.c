/* Pulse Lanes: a rhythm game. Notes run down four lanes; hit each as it crosses
 * the line. The three songs are made here, note by note, and the chart is the
 * tune itself. */
#include "../../common/arcade.h"

#define LANES 4
#define LINE_Y 500.0f
#define SPEED 360.0f /* pixels a second */
#define MAXN 700

static const struct { const char *name; float bpm; int bars, seed, density; } SONG[3] = {
    {"FIRST LIGHT", 96, 28, 21, 2}, {"NIGHT DRIVE", 118, 36, 57, 3}, {"OVERCLOCK", 140, 44, 93, 4}};
static struct { float t; int lane, state; } note_[MAXN]; /* state: 0 to come, 1 hit, 2 missed */
static int nnotes, song, combo, best_combo, hits, misses, beat16;
static float now, health, flash[LANES], judge_t;
static const char *judge = "";
static bool was_down[LANES];
static const Col LC[LANES] = {{255, 90, 140}, {255, 200, 70}, {90, 220, 140}, {90, 180, 255}};

static float step_secs(void) { return 60.0f / SONG[song].bpm / 4; }
static Uint32 hashn(Uint32 v) { v ^= v >> 16; v *= 0x7feb352du; v ^= v >> 15; v *= 0x846ca68bu; return v ^ (v >> 16); }
/* the chart: on a 16th grid, more of it off the beat as songs get harder */
static void chart(void) {
    nnotes = 0;
    int density = SONG[song].density, last = -1;
    for (int s = 32; s < SONG[song].bars * 16 && nnotes < MAXN - 2; s++) {
        Uint32 h = hashn((Uint32)(SONG[song].seed * 1000 + (s % 64) + ((s / 128) * 7919)));
        bool on = s % 4 == 0 ? h % 8 < 7 : s % 2 == 0 ? (int)(h % 8) < density * 2 - 2 : (int)(h % 16) < density - 2;
        if (s % 64 >= 60) on = s % 2 == 0;
        if (!on) continue;
        int lane = (int)((h >> 8) % LANES);
        if (lane == last) lane = (lane + 1 + (int)((h >> 12) % 3)) % LANES;
        last = lane;
        note_[nnotes].t = s * step_secs();
        note_[nnotes].lane = lane;
        note_[nnotes++].state = 0;
        if (density >= 3 && s % 32 == 0) {
            note_[nnotes].t = s * step_secs();
            note_[nnotes].lane = (lane + 2) % LANES;
            note_[nnotes++].state = 0;
        }
    }
}
static void reset(int mode) {
    song = mode;
    chart();
    now = -2.0f;
    combo = best_combo = hits = misses = 0;
    health = 1;
    beat16 = -1;
    judge_t = 0;
    memset(flash, 0, sizeof flash);
    memset(was_down, 1, sizeof was_down); /* the press that started the song is not a hit */
}
/* the backing: drums and bass on the song's own clock */
static void backing(int s) {
    static const int roots[] = {0, -4, -7, -2};
    int root = roots[(s / 16) % 4];
    if (s % 8 == 0) tone(150, 40, 130, WV_SINE, 0.5f, 0);
    if (s % 8 == 4) tone(3000, 1200, 90, WV_NOISE, 0.14f, 0);
    if (s % 2 == 0) tone(8000, 8000, 25, WV_NOISE, 0.04f, 0);
    if (s % 4 == 2 || s % 16 == 0) tone(note(root), note(root), 150, WV_TRI, 0.25f, 0);
    if (s % 64 == 0) for (int i = 0; i < 3; i++) tone(note(root + 24 + i * 4), note(root + 24 + i * 4), 900, WV_SINE, 0.05f, 0);
}
static void hit_lane(int lane) {
    flash[lane] = 0.18f;
    int best = -1;
    float bd = 0.14f;
    for (int i = 0; i < nnotes; i++)
        if (!note_[i].state && note_[i].lane == lane && fabsf(note_[i].t - now) < bd) { bd = fabsf(note_[i].t - now); best = i; }
    if (best < 0) { tone(90, 70, 60, WV_SQUARE, 0.08f, 0); return; }
    note_[best].state = 1;
    hits++;
    combo++;
    if (combo > best_combo) best_combo = combo;
    int mult = 1 + (combo >= 10) + (combo >= 25) + (combo >= 50);
    int pts = bd < 0.05f ? 300 : bd < 0.09f ? 200 : 100;
    judge = bd < 0.05f ? "PERFECT" : bd < 0.09f ? "GOOD" : "OK";
    judge_t = 0.5f;
    A.score += pts * mult;
    health = fminf(1, health + 0.03f);
    int semi = 24 + (int[]){0, 3, 7, 10}[lane];
    tone(note(semi), note(semi), 170, WV_SQUARE, 0.14f, 0);
    burst(W / 2.0f - 165 + lane * 110, LINE_Y, bd < 0.05f ? 22 : 10, 300, LC[lane]);
}
static void lanes_down(bool down[LANES]) {
    const Uint8 *k = SDL_GetKeyboardState(NULL);
    down[0] = k[SDL_SCANCODE_D] || k[SDL_SCANCODE_LEFT] || gp_down(0, SDL_CONTROLLER_BUTTON_DPAD_LEFT) || gp_down(0, SDL_CONTROLLER_BUTTON_LEFTSHOULDER);
    down[1] = k[SDL_SCANCODE_F] || k[SDL_SCANCODE_DOWN] || gp_down(0, SDL_CONTROLLER_BUTTON_DPAD_DOWN) || gp_down(0, SDL_CONTROLLER_BUTTON_DPAD_UP) || gp_down(0, SDL_CONTROLLER_BUTTON_DPAD_RIGHT);
    down[2] = k[SDL_SCANCODE_J] || k[SDL_SCANCODE_UP] || gp_down(0, SDL_CONTROLLER_BUTTON_X) || gp_down(0, SDL_CONTROLLER_BUTTON_Y);
    down[3] = k[SDL_SCANCODE_K] || k[SDL_SCANCODE_RIGHT] || gp_down(0, SDL_CONTROLLER_BUTTON_A) || gp_down(0, SDL_CONTROLLER_BUTTON_B) || gp_down(0, SDL_CONTROLLER_BUTTON_RIGHTSHOULDER);
}
static bool bot_down[LANES];
static void step(float dt, const In in[2]) {
    (void)in;
    now += dt;
    int s = (int)floorf(now / step_secs());
    if (s != beat16 && s >= 0 && s < SONG[song].bars * 16) { beat16 = s; backing(s); }
    bool down[LANES];
    if (A.headless) memcpy(down, bot_down, sizeof down);
    else lanes_down(down);
    for (int i = 0; i < LANES; i++) {
        if (down[i] && !was_down[i]) hit_lane(i);
        was_down[i] = down[i];
        if (flash[i] > 0) flash[i] -= dt;
    }
    judge_t -= dt;
    for (int i = 0; i < nnotes; i++)
        if (!note_[i].state && now - note_[i].t > 0.14f) {
            note_[i].state = 2;
            misses++;
            combo = 0;
            health -= 0.07f;
            judge = "MISS";
            judge_t = 0.5f;
            gp_rumble(0.35f, 70);
        }
    A.level = song + 1;
    if (health <= 0) game_over("SIGNAL LOST");
    else if (now > SONG[song].bars * 16 * step_secs() + 1.5f) {
        if (!misses) A.score += 5000;
        game_over(!misses ? "FULL COMBO" : "SONG CLEAR");
    }
}
static void draw(void) {
    float beat = A.state == A_PLAY && now > 0 ? 1 - fmodf(now / (step_secs() * 4), 1) : 0;
    backdrop(RGB(12, 10, 34), RGB(34, 10, 46));
    for (int i = 0; i < 24; i++) {
        float hgt = 30 + 90 * fabsf(sinf(i * 1.7f + A.t * 2.1f)) * (0.4f + beat * 0.6f);
        rect((float)(i < 12 ? 10 + i * 20 : W - 250 + (i - 12) * 20), H - hgt, 14, hgt, LC[i % 4], 46);
    }
    float x0 = W / 2.0f - 220;
    rect(x0, 0, 440, H, RGB(6, 6, 18), 210);
    for (int i = 0; i <= LANES; i++) line(x0 + i * 110, 0, x0 + i * 110, H, RGB(110, 100, 170), 110);
    float bar = step_secs() * 4;
    for (int i = 0; i < 8 && A.state == A_PLAY; i++) {
        float y = LINE_Y - (i * bar - fmodf(fmaxf(now, 0), bar)) * SPEED;
        if (y > 0) rect(x0, y, 440, 2, RGB(140, 130, 210), 80);
    }
    rect(x0, LINE_Y - 3, 440, 6,
 RGB(255, 255, 255), 120 + (int)(beat * 120));
    static const char *KEY[LANES] = {"D", "F", "J", "K"};
    static const int BTN[LANES] = {SDL_CONTROLLER_BUTTON_DPAD_LEFT, SDL_CONTROLLER_BUTTON_DPAD_DOWN, SDL_CONTROLLER_BUTTON_X, SDL_CONTROLLER_BUTTON_A};
    for (int i = 0; i < LANES; i++) {
        float x = x0 + i * 110 + 55;
        if (flash[i] > 0) { rect(x - 54, LINE_Y - 150, 108, 150, LC[i], (int)(flash[i] * 300)); glow(x, LINE_Y, 90, LC[i], 200); }
        if (A.state == A_TITLE) continue;
        ring(x, LINE_Y, 30, LC[i], 255);
        if (!gp.used_pad || !gp_count()) textc(KEY[i], x, LINE_Y + 44, 3, LC[i], 255);
        else if (i >= 2) gp_icon(A.ren, BTN[i], x, LINE_Y + 54, 17);
        else { /* the d-pad, with the arm to press lit */
            float y = LINE_Y + 54;
            rect(x - 6, y - 18, 12, 36, RGB(70, 72, 100), 255);
            rect(x - 18, y - 6, 36, 12, RGB(70, 72, 100), 255);
            if (i == 0) rect(x - 18, y - 6, 13, 12, LC[i], 255);
            else rect(x - 6, y + 5, 12, 13, LC[i], 255);
        }
    }
    if (A.state == A_TITLE) return;
    for (int i = 0; i < nnotes; i++) {
        float y = LINE_Y - (note_[i].t - now) * SPEED;
        if (note_[i].state == 1 || y < -20 || y > H + 20) continue;
        float x = x0 + note_[i].lane * 110 + 55;
        Col c = note_[i].state == 2 ? RGB(90, 90, 100) : LC[note_[i].lane];
        glow(x, y, 46, c, note_[i].state == 2 ? 40 : 130);
        rect(x - 40, y - 11, 80, 22, c, 255);
        rect(x - 36, y - 7, 72, 4, RGB(255, 255, 255), 170);
    }
    char b[48];
    text("SCORE", 30, 30, 2, RGB(190, 180, 230), 255);
    snprintf(b, sizeof b, "%d", A.score);
    text(b, 30, 56, 3.6f, RGB(255, 255, 255), 255);
    snprintf(b, sizeof b, "COMBO %d", combo);
    text(b, 30, 106, 2.4f, combo >= 25 ? RGB(255, 210, 90) : RGB(220, 215, 245), 255);
    text(SONG[song].name, W - 230, 30, 2, RGB(255, 255, 255), 255);
    rect(W - 230, 60, 190, 12, RGB(60, 50, 90), 255);
    rect(W - 230, 60, 190 * clampf(health, 0, 1), 12, health < 0.3f ? RGB(255, 90, 90) : RGB(110, 230, 150), 255);
    rect(W - 230, 82, 190 * clampf(now / (SONG[song].bars * 16 * step_secs()), 0, 1), 4, RGB(150, 160, 255), 255);
    if (judge_t > 0) textc(judge, W / 2.0f, 300, 4.4f, RGB(255, 255, 255), (int)clampf(judge_t * 600, 0, 255));
}
static void bot(In in[2]) {
    (void)in;
    memset(bot_down, 0, sizeof bot_down);
    for (int i = 0; i < nnotes; i++)
        if (!note_[i].state && fabsf(note_[i].t - (now + 1.0f / 60)) < 0.02f) bot_down[note_[i].lane] = true;
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    for (int s = 0; s < 3; s++) {
        song = s;
        chart();
        if (nnotes < 60 || nnotes >= MAXN - 2) { printf("check: song %d has %d notes\n", s, nnotes); fails++; }
        for (int i = 1; i < nnotes; i++)
            if (note_[i].t < note_[i - 1].t) { printf("check: song %d out of order\n", s); fails++; break; }
    }
    a_start(0);
    now = note_[0].t;
    hit_lane(note_[0].lane);
    if (note_[0].state != 1 || A.score != 300 || combo != 1) { printf("check: a hit on time is 300 (%d)\n", A.score); fails++; }
    hit_lane(note_[0].lane);
    if (A.score != 300) { printf("check: a note cannot be hit twice\n"); fails++; }
    memset(bot_down, 0, sizeof bot_down);
    In in[2] = {0};
    for (int i = 0; i < 60 * 40 && A.state == A_PLAY; i++) step(1.0f / 60, in);
    if (A.state != A_OVER || health > 0) { printf("check: missing everything ends the song\n"); fails++; }
    return fails;
}
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "pulse-lanes", .title = "PULSE LANES", .tagline = "HIT THE LINE IN TIME",
        .help_keys = "D F J K (OR ARROWS) HIT THE FOUR LANES",
        .help_pad = "LANES: D-PAD LEFT, D-PAD DOWN, {X}, {A}",
        .modes = {"FIRST LIGHT  EASY", "NIGHT DRIVE  MEDIUM", "OVERCLOCK  HARD"}, .accent = {255, 110, 190}, .tune = 0,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check};
    return arcade_main(argc, argv, &g);
}
