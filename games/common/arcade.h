/* arcade.h: the small frame the newer Forge games are built on. A game fills in
 * one `Arcade` and calls arcade_main(). The frame does the window, the title
 * menu, pause (the Forge menu of pad.h), fixed 60 Hz steps, two players on pads
 * or one keyboard, a little synth with a tune, neon drawing and the score
 * table Cinder reads ("NAME score level", ~/.local/share/doomedl/<id>/scores.txt).
 *
 *   game                 play
 *   game --selftest DIR  no window needed: the game's own logic checks, then a
 *                        bot plays and DIR/play.bmp is its picture */
#ifndef FORGE_ARCADE_H
#define FORGE_ARCADE_H
#include "pad.h"

#define W 960
#define H 600
#define TAU 6.28318530718f
#define AGI static inline __attribute__((unused))

typedef struct { Uint8 r, g, b; } Col;
#define RGB(r, g, b) ((Col){r, g, b})

/* One player's controls this step. move and aim are -1..1; *_hit are presses
 * since the last step. */
typedef struct {
    float mx, my, ax, ay;
    bool a, b, x, y, lb, rb;
    bool a_hit, b_hit, x_hit, y_hit, lb_hit, rb_hit, up, down, left, right;
    bool mouse_down, mouse_hit;
    float mouse_x, mouse_y;
    bool mouse_moved;
} In;

typedef struct {
    const char *id, *title, *tagline;
    const char *help_keys, *help_pad; /* pad text uses {A} {B} ... */
    const char *modes[3];             /* title menu; NULL ends it */
    Col accent;
    int tune;                         /* seed of the background tune; 0: none */
    int banner_y;                     /* 0: the usual place */
    int cover_at;                     /* seconds into the bot's game; 0: 14 */
    void (*reset)(int mode);
    void (*step)(float dt, const In in[2]);
    void (*draw)(void);
    void (*bot)(In in[2]);            /* for the self-test and the cover */
    int (*check)(void);               /* logic tests; returns failures */
    void (*where)(float xy[4]);       /* two-player games: both players' places */
} Arcade;

enum { A_TITLE, A_PLAY, A_OVER };
static struct {
    const Arcade *g;
    SDL_Window *win;
    SDL_Renderer *ren;
    SDL_Texture *glow;
    int state, sel, mode;
    int score, level;
    char who[8], banner[64];
    float t, state_t, shake, banner_t;
    bool headless, running;
    struct { int score, level; char name[8]; } top[5];
    int ntop, rank;
} A;

/* ------------------------------------------------------------------ random */
static Uint32 a_seed = 0x2545F491u;
AGI Uint32 rnd(void) { a_seed ^= a_seed << 13; a_seed ^= a_seed >> 17; a_seed ^= a_seed << 5; return a_seed; }
AGI float frand(void) { return (float)(rnd() >> 8) / 16777216.0f; }
AGI float frange(float a, float b) { return a + (b - a) * frand(); }
AGI float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

/* ------------------------------------------------------------------ sound */
enum { WV_SQUARE, WV_TRI, WV_SINE, WV_NOISE };
#define A_VOICES 32
static struct { int left, total, delay, wave; float f0, f1, vol, ph, hold; } a_v[A_VOICES];
static SDL_AudioDeviceID a_dev;
static Uint32 a_noise = 7;

static void a_audio(void *u, Uint8 *stream, int bytes) {
    (void)u;
    float *out = (float *)stream;
    int n = bytes / 4;
    memset(out, 0, (size_t)bytes);
    for (int i = 0; i < A_VOICES; i++) {
        if (a_v[i].left <= 0) continue;
        for (int k = 0; k < n && a_v[i].left > 0; k++) {
            if (a_v[i].delay > 0) { a_v[i].delay--; continue; }
            float p = 1.0f - (float)a_v[i].left / (float)a_v[i].total;
            float f = a_v[i].f0 + (a_v[i].f1 - a_v[i].f0) * p, s;
            a_v[i].ph += f / 44100.0f;
            if (a_v[i].ph >= 1) {
                a_v[i].ph -= floorf(a_v[i].ph);
                a_noise ^= a_noise << 13; a_noise ^= a_noise >> 17; a_noise ^= a_noise << 5;
                a_v[i].hold = (float)(a_noise & 0xffff) / 32768.0f - 1.0f;
            }
            switch (a_v[i].wave) {
            case WV_SQUARE: s = a_v[i].ph < 0.5f ? 0.55f : -0.55f; break;
            case WV_TRI: s = 4 * fabsf(a_v[i].ph - 0.5f) - 1; break;
            case WV_SINE: s = sinf(TAU * a_v[i].ph); break;
            default: s = a_v[i].hold; break;
            }
            float env = (1 - p) * (p < 0.02f ? p * 50 : 1);
            out[k] += s * env * a_v[i].vol;
            a_v[i].left--;
        }
    }
    for (int k = 0; k < n; k++) out[k] = tanhf(out[k]) * gp_volume();
}
AGI void tone(float f0, float f1, int ms, int wave, float vol, int delay_ms) {
    if (!a_dev) return;
    SDL_LockAudioDevice(a_dev);
    int slot = 0;
    for (int i = 0; i < A_VOICES; i++) {
        if (a_v[i].left <= 0) { slot = i; break; }
        if (a_v[i].left < a_v[slot].left) slot = i;
    }
    a_v[slot].total = a_v[slot].left = ms * 441 / 10 + 1;
    a_v[slot].delay = delay_ms * 441 / 10;
    a_v[slot].f0 = f0; a_v[slot].f1 = f1; a_v[slot].vol = vol; a_v[slot].wave = wave; a_v[slot].ph = 0;
    SDL_UnlockAudioDevice(a_dev);
}
AGI float note(int semi) { return 110.0f * powf(2.0f, semi / 12.0f); }
/* A 32-step loop made from the seed: bass, a sparse lead and a hat. */
AGI void a_music(void) {
    static float next;
    static int step;
    if (!A.g->tune || !a_dev) return;
    next -= 1.0f / 60;
    if (next > 0) return;
    next += 0.14f;
    static const int scale[] = {0, 3, 5, 7, 10, 12, 15, 17};
    static const int roots[] = {0, -4, 3, -2};
    int s = step % 32, bar = (step / 32 + A.g->tune) % 4, root = roots[(bar + (s / 8)) % 4];
    Uint32 h = (Uint32)(A.g->tune * 7919 + s * 2654435761u) ^ (Uint32)(bar * 40503);
    h ^= h >> 11; h *= 0x5bd1e995u; h ^= h >> 15;
    if (s % 4 == 0 || s % 16 == 10) tone(note(root), note(root), 180, WV_TRI, 0.16f, 0);
    if (h % 5 < 2 && s % 2 == 0) tone(note(root + 24 + scale[(h >> 3) % 8]), note(root + 24 + scale[(h >> 3) % 8]), 160, WV_SQUARE, 0.04f, 0);
    if (s % 4 == 2) tone(7000, 6000, 30, WV_NOISE, 0.04f, 0);
    step++;
}

/* ------------------------------------------------------------------ drawing */
AGI void colour(Col c, int a) { SDL_SetRenderDrawColor(A.ren, c.r, c.g, c.b, (Uint8)a); }
AGI void rect(float x, float y, float w, float h, Col c, int a) {
    SDL_FRect r = {x, y, w, h};
    colour(c, a);
    SDL_RenderFillRectF(A.ren, &r);
}
AGI void frame_rect(float x, float y, float w, float h, Col c, int a) {
    SDL_FRect r = {x, y, w, h};
    colour(c, a);
    SDL_RenderDrawRectF(A.ren, &r);
}
AGI void line(float x0, float y0, float x1, float y1, Col c, int a) {
    colour(c, a);
    SDL_RenderDrawLineF(A.ren, x0, y0, x1, y1);
}
/* A filled convex polygon. */
AGI void poly(const SDL_FPoint *p, int n, Col c, int a) {
    SDL_Vertex v[64];
    int idx[186], k = 0;
    if (n > 64) n = 64;
    for (int i = 0; i < n; i++) v[i] = (SDL_Vertex){p[i], {c.r, c.g, c.b, (Uint8)a}, {0, 0}};
    for (int i = 1; i + 1 < n; i++) { idx[k++] = 0; idx[k++] = i; idx[k++] = i + 1; }
    SDL_RenderGeometry(A.ren, NULL, v, n, idx, k);
}
AGI void ngon(float cx, float cy, float r, int n, float rot, Col c, int a) {
    SDL_FPoint p[64];
    if (n > 64) n = 64;
    for (int i = 0; i < n; i++) p[i] = (SDL_FPoint){cx + cosf(rot + TAU * i / n) * r, cy + sinf(rot + TAU * i / n) * r};
    poly(p, n, c, a);
}
AGI void disc(float cx, float cy, float r, Col c, int a) { ngon(cx, cy, r, r > 60 ? 64 : r > 12 ? 32 : 16, 0, c, a); }
AGI void ring(float cx, float cy, float r, Col c, int a) {
    colour(c, a);
    for (int i = 0; i < 64; i++)
        SDL_RenderDrawLineF(A.ren, cx + cosf(TAU * i / 64) * r, cy + sinf(TAU * i / 64) * r,
                            cx + cosf(TAU * (i + 1) / 64) * r, cy + sinf(TAU * (i + 1) / 64) * r);
}
/* a box of size w x h turned by ang */
AGI void box_at(float cx, float cy, float w, float h, float ang, Col c, int a) {
    float cs = cosf(ang), sn = sinf(ang), hx = w / 2, hy = h / 2;
    SDL_FPoint p[4] = {{cx - hx * cs + hy * sn, cy - hx * sn - hy * cs}, {cx + hx * cs + hy * sn, cy + hx * sn - hy * cs},
                       {cx + hx * cs - hy * sn, cy + hx * sn + hy * cs}, {cx - hx * cs - hy * sn, cy - hx * sn + hy * cs}};
    poly(p, 4, c, a);
}
AGI void glow(float cx, float cy, float r, Col c, int a) {
    SDL_FRect d = {cx - r, cy - r, 2 * r, 2 * r};
    SDL_SetTextureColorMod(A.glow, c.r, c.g, c.b);
    SDL_SetTextureAlphaMod(A.glow, (Uint8)a);
    SDL_RenderCopyF(A.ren, A.glow, NULL, &d);
}
AGI void text(const char *s, float x, float y, float sc, Col c, int a) { gp_text(A.ren, s, x, y, sc, c.r, c.g, c.b, (Uint8)a); }
AGI void textc(const char *s, float cx, float y, float sc, Col c, int a) { gp_textc(A.ren, s, cx, y, sc, c.r, c.g, c.b, (Uint8)a); }
AGI void backdrop(Col top, Col bottom) {
    SDL_Vertex v[4] = {{{0, 0}, {top.r, top.g, top.b, 255}, {0, 0}}, {{W, 0}, {top.r, top.g, top.b, 255}, {0, 0}},
                       {{W, H}, {bottom.r, bottom.g, bottom.b, 255}, {0, 0}}, {{0, H}, {bottom.r, bottom.g, bottom.b, 255}, {0, 0}}};
    static const int idx[6] = {0, 1, 2, 0, 2, 3};
    SDL_RenderGeometry(A.ren, NULL, v, 4, idx, 6);
}

/* particles */
#define A_PARTS 600
static struct { float x, y, vx, vy, life, max, size; Col c; } a_p[A_PARTS];
static int a_pi;
AGI void burst(float x, float y, int n, float speed, Col c) {
    for (int i = 0; i < n; i++) {
        float a = frand() * TAU, v = frange(0.2f, 1.0f) * speed, life = frange(0.25f, 0.7f);
        a_p[a_pi] = (__typeof__(a_p[0])){x, y, cosf(a) * v, sinf(a) * v, life, life, frange(2, 5), c};
        a_pi = (a_pi + 1) % A_PARTS;
    }
}
AGI void parts_step(float dt) {
    for (int i = 0; i < A_PARTS; i++)
        if (a_p[i].life > 0) {
            a_p[i].life -= dt;
            a_p[i].x += a_p[i].vx * dt; a_p[i].y += a_p[i].vy * dt;
            a_p[i].vx *= 0.95f; a_p[i].vy *= 0.95f;
        }
}
AGI void parts_draw(void) {
    for (int i = 0; i < A_PARTS; i++)
        if (a_p[i].life > 0)
            rect(a_p[i].x - a_p[i].size / 2, a_p[i].y - a_p[i].size / 2, a_p[i].size, a_p[i].size, a_p[i].c,
                 (int)(255 * a_p[i].life / a_p[i].max));
}
AGI void banner(const char *s) { snprintf(A.banner, sizeof A.banner, "%s", s); A.banner_t = 1.8f; }

/* ------------------------------------------------------------------ scores */
AGI bool scores_path(char *out, size_t n) {
    char *p = SDL_GetPrefPath("doomedl", A.g->id);
    if (!p) return false;
    snprintf(out, n, "%sscores.txt", p);
    SDL_free(p);
    return true;
}
AGI void scores_load(void) {
    char path[1024], line[128];
    A.ntop = 0;
    if (!scores_path(path, sizeof path)) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    while (A.ntop < 5 && fgets(line, sizeof line, f))
        if (sscanf(line, "%7s %d %d", A.top[A.ntop].name, &A.top[A.ntop].score, &A.top[A.ntop].level) == 3) A.ntop++;
    fclose(f);
}
AGI void scores_save(void) {
    char path[1024], tmp[1040];
    if (!scores_path(path, sizeof path)) return;
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    for (int i = 0; i < A.ntop; i++) fprintf(f, "%s %d %d\n", A.top[i].name, A.top[i].score, A.top[i].level);
    if (fclose(f) == 0) rename(tmp, path);
}
/* Where the score lands in the table, or -1. */
AGI int scores_add(const char *name, int score, int level) {
    if (score <= 0) return -1;
    int at = 0;
    while (at < A.ntop && A.top[at].score >= score) at++;
    if (at >= 5) return -1;
    if (A.ntop < 5) A.ntop++;
    for (int i = A.ntop - 1; i > at; i--) A.top[i] = A.top[i - 1];
    A.top[at].score = score;
    A.top[at].level = level;
    snprintf(A.top[at].name, sizeof A.top[at].name, "%s", name);
    return at;
}

/* ------------------------------------------------------------------ flow */
/* The game calls this once when a round is lost or won. */
AGI void game_over(const char *headline) {
    if (A.state != A_PLAY) return;
    A.state = A_OVER;
    A.state_t = 0;
    A.rank = scores_add(A.who, A.score, A.level);
    if (A.rank >= 0 && !A.headless && !getenv("FORGE_ARCADE_NOSAVE")) scores_save();
    snprintf(A.banner, sizeof A.banner, "%s", headline);
    tone(440, 110, 600, WV_TRI, 0.3f, 0);
}
AGI void a_start(int mode) {
    A.mode = mode;
    A.state = A_PLAY;
    A.state_t = 0;
    A.score = 0;
    A.level = 1;
    A.banner_t = 0;
    A.shake = 0;
    snprintf(A.who, sizeof A.who, "YOU");
    memset(a_p, 0, sizeof a_p);
    A.g->reset(mode);
    tone(330, 660, 120, WV_SQUARE, 0.12f, 0);
    tone(495, 990, 160, WV_SQUARE, 0.12f, 90);
}
static void a_to_title(void) { A.state = A_TITLE; A.state_t = 0; A.sel = 0; }
static void a_report(char *out, size_t n) {
    float xy[4] = {0};
    if (A.g->where) A.g->where(xy);
    snprintf(out, n, " state %d mode %d at %.0f %.0f %.0f %.0f", A.state, A.mode, xy[0], xy[1], xy[2], xy[3]);
}
AGI int a_nmodes(void) { int n = 0; while (n < 3 && A.g->modes[n]) n++; return n; }

static void a_draw(void) {
    const Arcade *g = A.g;
    SDL_SetRenderDrawBlendMode(A.ren, SDL_BLENDMODE_BLEND);
    colour(RGB(0, 0, 0), 255);
    SDL_RenderClear(A.ren);
    if (A.shake > 0 && A.state == A_PLAY) {
        SDL_Rect v = {(int)frange(-7, 7) * (A.shake > 0.1f), (int)frange(-7, 7) * (A.shake > 0.1f), W, H};
        SDL_RenderSetViewport(A.ren, &v);
    }
    g->draw();
    parts_draw();
    SDL_RenderSetViewport(A.ren, NULL);
    Col white = {240, 244, 255};
    if (A.state == A_TITLE) {
        rect(0, 0, W, H, RGB(5, 6, 14), 170);
        /* a panel behind the menu and a band behind the help, so no game art fights them */
        rect(W / 2.0f - 300, 56, 600, 428, RGB(8, 9, 20), 190);
        frame_rect(W / 2.0f - 300, 56, 600, 428, g->accent, 90);
        rect(0, H - 82, W, 82, RGB(5, 6, 14), 225);
        for (int i = 3; i >= 1; i--) textc(g->title, W / 2.0f + i * 3, 78 + i * 3, 9.5f, g->accent, 60);
        textc(g->title, W / 2.0f, 78, 9.5f, white, 255);
        textc(g->tagline, W / 2.0f, 164, 2.4f, g->accent, 255);
        int n = a_nmodes();
        float y = 222;
        for (int i = 0; i < n + 2; i++, y += 42) {
            const char *s = i < n ? g->modes[i] : i == n ? "OPTIONS" : "QUIT";
            if (i == A.sel) {
                rect(W / 2 - 170, y - 9, 340, 36, g->accent, 70);
                glow(W / 2 - 185, y + 9, 16, g->accent, 255);
                glow(W / 2 + 185, y + 9, 16, g->accent, 255);
            }
            textc(s, W / 2.0f, y, 2.8f, white, i == A.sel ? 255 : 150);
        }
        if (A.ntop) {
            char b[64];
            snprintf(b, sizeof b, "BEST  %s  %d", A.top[0].name, A.top[0].score);
            textc(b, W / 2.0f, 454, 2.2f, RGB(255, 214, 110), 255);
        }
        textc(gp_prompt(g->help_keys, g->help_pad), W / 2.0f, H - 66, 1.7f, white, 190);
        if (gp.used_pad && gp_count()) {
            gp_icon(A.ren, SDL_CONTROLLER_BUTTON_A, W / 2 - 100, H - 28, 12);
            text("PLAY", W / 2 - 80, H - 34, 1.8f, white, 200);
            gp_icon(A.ren, SDL_CONTROLLER_BUTTON_BACK, W / 2 + 40, H - 28, 12);
            text("MENU", W / 2 + 76, H - 34, 1.8f, white, 200);
        } else textc("ENTER PLAY   ESC QUIT   F11 FULL SCREEN", W / 2.0f, H - 34, 1.7f, white, 150);
    } else {
        if (A.banner_t > 0 && A.state == A_PLAY)
            textc(A.banner, W / 2.0f, g->banner_y ? (float)g->banner_y : 120, 4, white, (int)clampf(A.banner_t * 255, 0, 255));
        if (A.state == A_OVER) {
            rect(0, 0, W, H, RGB(5, 6, 14), 185);
            textc(A.banner, W / 2.0f, 80, 6, white, 255);
            char b[96];
            snprintf(b, sizeof b, "SCORE %d", A.score);
            textc(b, W / 2.0f, 160, 3.5f, g->accent, 255);
            if (A.rank == 0) textc("NEW BEST!", W / 2.0f, 205, 2.6f, RGB(255, 214, 110), 255);
            for (int i = 0; i < A.ntop; i++) {
                snprintf(b, sizeof b, "%d.  %-4s  %7d", i + 1, A.top[i].name, A.top[i].score);
                textc(b, W / 2.0f, 260 + i * 32, 2.4f, i == A.rank ? RGB(255, 214, 110) : white, 255);
            }
            if (A.state_t > 0.8f)
                textc(gp_prompt("ENTER: AGAIN     ESC: TITLE", "{A}: AGAIN     {B}: TITLE"), W / 2.0f, 470, 2.6f, white, 255);
        }
    }
}

/* ------------------------------------------------------------------ input */
AGI void a_player(int p, int players, const Uint8 *k, In *in) {
    bool wasd = p == 0, arrows = p == 1 || players == 1;
    float x = 0, y = 0;
    if (wasd) { x += k[SDL_SCANCODE_D] - k[SDL_SCANCODE_A]; y += k[SDL_SCANCODE_S] - k[SDL_SCANCODE_W]; }
    if (arrows) { x += k[SDL_SCANCODE_RIGHT] - k[SDL_SCANCODE_LEFT]; y += k[SDL_SCANCODE_DOWN] - k[SDL_SCANCODE_UP]; }
    if (p == 0) {
        in->a |= k[SDL_SCANCODE_SPACE];
        in->b |= k[SDL_SCANCODE_LSHIFT];
        in->x |= k[SDL_SCANCODE_Q] || (players == 1 && k[SDL_SCANCODE_J]);
        in->y |= k[SDL_SCANCODE_E];
        in->lb |= k[SDL_SCANCODE_R];
        if (players == 1) { in->ax += k[SDL_SCANCODE_L] - k[SDL_SCANCODE_J]; in->ay += k[SDL_SCANCODE_K] - k[SDL_SCANCODE_I]; }
    } else {
        in->a |= k[SDL_SCANCODE_RCTRL] || k[SDL_SCANCODE_RETURN];
        in->b |= k[SDL_SCANCODE_RSHIFT];
    }
    float px, py;
    gp_stick(p, false, &px, &py);
    x += px + gp_down(p, SDL_CONTROLLER_BUTTON_DPAD_RIGHT) - gp_down(p, SDL_CONTROLLER_BUTTON_DPAD_LEFT);
    y += py + gp_down(p, SDL_CONTROLLER_BUTTON_DPAD_DOWN) - gp_down(p, SDL_CONTROLLER_BUTTON_DPAD_UP);
    in->mx = clampf(x, -1, 1);
    in->my = clampf(y, -1, 1);
    gp_stick(p, true, &px, &py);
    if (px != 0 || py != 0) { in->ax = px; in->ay = py; }
    in->a |= gp_down(p, SDL_CONTROLLER_BUTTON_A);
    in->b |= gp_down(p, SDL_CONTROLLER_BUTTON_B);
    in->x |= gp_down(p, SDL_CONTROLLER_BUTTON_X);
    in->y |= gp_down(p, SDL_CONTROLLER_BUTTON_Y);
    in->lb |= gp_down(p, SDL_CONTROLLER_BUTTON_LEFTSHOULDER) || gp_trigger(p, false) > 0.4f;
    in->rb |= gp_down(p, SDL_CONTROLLER_BUTTON_RIGHTSHOULDER) || gp_trigger(p, true) > 0.4f;
}
AGI void a_edges(In *now, const In *was) {
#define EDGE(f) now->f##_hit = now->f && !was->f
    EDGE(a); EDGE(b); EDGE(x); EDGE(y); EDGE(lb); EDGE(rb);
#undef EDGE
    now->up = now->my < -0.55f && !(was->my < -0.55f);
    now->down = now->my > 0.55f && !(was->my > 0.55f);
    now->left = now->mx < -0.55f && !(was->mx < -0.55f);
    now->right = now->mx > 0.55f && !(was->mx > 0.55f);
}
static void a_menu_input(const In *in) {
    int n = a_nmodes() + 2;
    if (in->up || in->down) {
        A.sel = (A.sel + (in->down ? 1 : n - 1)) % n;
        tone(880, 880, 40, WV_SQUARE, 0.08f, 0);
    }
    if (in->a_hit) {
        if (A.sel < n - 2) a_start(A.sel);
        else if (A.sel == n - 2) gp_menu(false);
        else A.running = false;
    }
}
static void a_step(float dt, const In in[2]) {
    A.t += dt;
    A.state_t += dt;
    if (A.shake > 0) A.shake -= dt;
    if (A.banner_t > 0) A.banner_t -= dt;
    a_music();
    if (A.state == A_TITLE) a_menu_input(&in[0]);
    else if (A.state == A_OVER) {
        if (A.state_t > 0.8f && in[0].a_hit) a_start(A.mode);
        else if (A.state_t > 0.3f && in[0].b_hit) a_to_title();
    } else A.g->step(dt, in);
    parts_step(dt);
}

static SDL_Texture *a_make_glow(void) {
    SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, 64, 64, 32, SDL_PIXELFORMAT_ARGB8888);
    for (int y = 0; y < 64; y++)
        for (int x = 0; x < 64; x++) {
            float d = hypotf(x - 31.5f, y - 31.5f) / 31.5f, v = d >= 1 ? 0 : (1 - d) * (1 - d);
            ((Uint32 *)((Uint8 *)s->pixels + y * s->pitch))[x] = ((Uint32)(v * 255) << 24) | 0xffffff;
        }
    SDL_Texture *t = SDL_CreateTextureFromSurface(A.ren, s);
    SDL_FreeSurface(s);
    SDL_SetTextureBlendMode(t, SDL_BLENDMODE_ADD);
    return t;
}
static void a_shot(const char *path) {
    SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, W, H, 32, SDL_PIXELFORMAT_ARGB8888);
    if (s && !SDL_RenderReadPixels(A.ren, NULL, SDL_PIXELFORMAT_ARGB8888, s->pixels, s->pitch)) SDL_SaveBMP(s, path);
    SDL_FreeSurface(s);
}
static int g_cover_at(void) { return A.g->cover_at ? A.g->cover_at : 14; }
static int a_selftest(const char *dir) {
    int fails = A.g->check ? A.g->check() : 0;
    /* a bot plays: nothing may crash, and the score has to move */
    A.ntop = 0;
    int best = 0;
    for (int mode = a_nmodes() - 1; mode >= 0; mode--) {
        a_seed = 1234 + (Uint32)mode;
        a_start(mode);
        In was[2] = {0};
        for (int f = 0; f < 60 * 90 && A.state == A_PLAY; f++) {
            In in[2] = {0};
            A.g->bot(in);
            for (int p = 0; p < 2; p++) { a_edges(&in[p], &was[p]); was[p] = in[p]; }
            a_step(1.0f / 60, in);
            if (A.score > best) best = A.score;
            if (mode == 0 && f == 60 * (g_cover_at())) {
                char path[1024];
                snprintf(path, sizeof path, "%s/play.bmp", dir);
                a_draw();
                a_shot(path);
            }
        }
        printf("selftest: mode %d score %d level %d state %d\n", mode, A.score, A.level, A.state);
    }
    if (!best) { printf("selftest: the bot never scored\n"); fails++; }
    /* the score table */
    A.ntop = 0;
    scores_add("A", 10, 1); scores_add("B", 30, 2); scores_add("C", 20, 1);
    scores_save();
    scores_load();
    if (A.ntop != 3 || A.top[0].score != 30 || A.top[2].score != 10 || strcmp(A.top[1].name, "C")) { printf("selftest: score table wrong\n"); fails++; }
    for (int i = 0; i < 9; i++) scores_add("D", 100 + i, 1);
    if (A.ntop != 5 || scores_add("E", 1, 1) != -1 || scores_add("E", 0, 1) != -1) { printf("selftest: score table bounds\n"); fails++; }
    printf("selftest: %s\n", fails ? "FAILED" : "all checks passed");
    return fails ? 1 : 0;
}

static int arcade_main(int argc, char **argv, const Arcade *g) {
    A.g = g;
    const char *testdir = argc == 3 && !strcmp(argv[1], "--selftest") ? argv[2] : NULL;
    A.headless = testdir != NULL;
    if (testdir) {
        setenv("SDL_VIDEODRIVER", "offscreen", 0);
        /* the table test must not write over real scores */
        setenv("XDG_DATA_HOME", testdir, 1);
    }
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "1");
    SDL_SetHint(SDL_HINT_GAMECONTROLLER_USE_BUTTON_LABELS, "0");
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMECONTROLLER) != 0) { fprintf(stderr, "SDL_Init: %s\n", SDL_GetError()); return 1; }
    A.win = SDL_CreateWindow(g->title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, W, H,
                             testdir ? SDL_WINDOW_HIDDEN : SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
    if (!A.win) return 1;
    A.ren = SDL_CreateRenderer(A.win, -1, testdir ? SDL_RENDERER_SOFTWARE : SDL_RENDERER_PRESENTVSYNC);
    if (!A.ren) A.ren = SDL_CreateRenderer(A.win, -1, SDL_RENDERER_SOFTWARE);
    if (!A.ren) return 1;
    SDL_RenderSetLogicalSize(A.ren, W, H);
    A.glow = a_make_glow();
    a_seed ^= (Uint32)SDL_GetPerformanceCounter() | 1u;
    if (testdir) { int r = a_selftest(testdir); SDL_Quit(); return r; }
    SDL_AudioSpec want = {0}, have;
    want.freq = 44100; want.format = AUDIO_F32SYS; want.channels = 1; want.samples = 512; want.callback = a_audio;
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) == 0 && (a_dev = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0)))
        SDL_PauseAudioDevice(a_dev, 0);
    gp_init(A.win);
    gp.to_title = a_to_title;
    gp.report = a_report;
    scores_load();
    g->reset(0);
    A.state = A_TITLE;
    A.running = true;
    Uint64 last = SDL_GetPerformanceCounter();
    double acc = 0;
    In was[2] = {0};
    bool mouse_down = false, mouse_hit = false, mouse_moved = false, key_a = false, key_b = false;
    float mouse_x = W / 2, mouse_y = H / 2;
    while (A.running) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (gp_event(&e, A.state == A_PLAY, A.state == A_TITLE)) continue;
            if (e.type == SDL_QUIT) A.running = false;
            else if (e.type == SDL_WINDOWEVENT && e.window.event == SDL_WINDOWEVENT_FOCUS_LOST && A.state == A_PLAY && !gp_open())
                gp_menu(true);
            else if (e.type == SDL_MOUSEMOTION) { mouse_x = (float)e.motion.x; mouse_y = (float)e.motion.y; mouse_moved = true; }
            else if (e.type == SDL_MOUSEBUTTONDOWN && e.button.button == SDL_BUTTON_LEFT) {
                mouse_x = (float)e.button.x; mouse_y = (float)e.button.y; mouse_down = mouse_hit = true;
                if (A.state == A_TITLE && mouse_y > 210 && mouse_y < 222 + 42 * (a_nmodes() + 2)) {
                    A.sel = (int)((mouse_y - 210) / 42);
                    if (A.sel > a_nmodes() + 1) A.sel = a_nmodes() + 1;
                    key_a = true;
                } else if (A.state == A_OVER) key_a = true;
            } else if (e.type == SDL_MOUSEBUTTONUP && e.button.button == SDL_BUTTON_LEFT) mouse_down = false;
            else if (e.type == SDL_KEYDOWN && !e.key.repeat) {
                SDL_Keycode k = e.key.keysym.sym;
                if (k == SDLK_F11) { gp.fullscreen = !gp.fullscreen; gp_apply_fullscreen(); gp_save(); }
                else if (k == SDLK_ESCAPE || k == SDLK_p) {
                    if (A.state == A_PLAY) gp_menu(true);
                    else if (A.state == A_OVER) a_to_title();
                    else if (k == SDLK_ESCAPE) A.running = false;
                } else if (k == SDLK_RETURN || k == SDLK_KP_ENTER || k == SDLK_SPACE) key_a = true;
                else if (k == SDLK_BACKSPACE) key_b = true;
            }
        }
        Uint64 now = SDL_GetPerformanceCounter();
        acc += (double)(now - last) / (double)SDL_GetPerformanceFrequency();
        last = now;
        if (acc > 0.1) acc = 0.1;
        /* one step per frame keeps input crisp; catch up only when behind */
        while (acc >= 1.0 / 66.0) {
            acc -= 1.0 / 60.0;
            if (acc < 0) acc = 0;
            if (gp_open()) continue;
            int players = a_nmodes() > 1 && strstr(g->modes[A.mode], "2 P") ? 2 : 1;
            In in[2] = {0};
            const Uint8 *ks = SDL_GetKeyboardState(NULL);
            a_player(0, A.state == A_PLAY ? players : 1, ks, &in[0]);
            a_player(1, players, ks, &in[1]);
            /* Enter and Space confirm in the menus */
            if (A.state != A_PLAY) in[0].a |= key_a;
            in[0].b |= key_b;
            in[0].mouse_down = mouse_down; in[0].mouse_hit = mouse_hit; in[0].mouse_moved = mouse_moved;
            in[0].mouse_x = mouse_x; in[0].mouse_y = mouse_y;
            for (int p = 0; p < 2; p++) a_edges(&in[p], &was[p]);
            if (A.state == A_PLAY && key_a) in[0].a_hit = true;
            if (A.state != A_PLAY && key_a) in[0].a_hit = true;
            was[0] = in[0]; was[1] = in[1];
            key_a = key_b = mouse_hit = mouse_moved = false;
            a_step(1.0f / 60, in);
        }
        if (gp_open()) { /* nothing pressed in the menu leaks into the game */
            const Uint8 *ks = SDL_GetKeyboardState(NULL);
            In in[2] = {0};
            a_player(0, 1, ks, &in[0]);
            a_player(1, 2, ks, &in[1]);
            was[0] = in[0]; was[1] = in[1];
            key_a = key_b = mouse_hit = false;
        }
        a_draw();
        gp_present(A.ren, gp_open());
    }
    if (a_dev) SDL_CloseAudioDevice(a_dev);
    SDL_DestroyRenderer(A.ren);
    SDL_DestroyWindow(A.win);
    SDL_Quit();
    return 0;
}
#endif
