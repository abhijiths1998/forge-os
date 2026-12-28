/* pad.h: what every Forge game shares about controllers. Header only, SDL2.
 *
 *  - pads are opened and closed here (hot-plug), up to two
 *  - radial stick dead zone, rumble, button names and pictures per pad type
 *  - the Forge menu (Start while playing, View/Share/Minus on a title screen):
 *    resume, volume, full screen, rumble, title screen, quit. Volume and full
 *    screen are remembered for all the games.
 *  - gp_present(): draws that menu, waits instead of spinning while paused or
 *    unfocused, and never runs faster than 60 frames a second without vsync
 *  - FORGE_PADSCRIPT=file plays a script on a virtual pad (SDL's own virtual
 *    joystick, so the events take the same path as a real pad's). For tests.
 *
 * Buttons are positional: SDL's A is always the bottom face button, whatever
 * is printed on it; gp_label() gives what is printed. */
#ifndef FORGE_PAD_H
#define FORGE_PAD_H
#include <SDL.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "font.h"

#define GP_MAX 2
#define GP_DEAD 0.18f
#define GPI static inline __attribute__((unused))

enum { GP_XBOX, GP_PS, GP_NINTENDO };
enum { GP_M_RESUME, GP_M_VOLUME, GP_M_FULL, GP_M_RUMBLE, GP_M_TITLE, GP_M_QUIT, GP_M_N };

static SDL_GameController *gp_pads[GP_MAX];
static struct {
    float volume;
    bool rumble, fullscreen, loaded;
    bool open, was_playing, used_pad, swallow;
    int sel, stick_dir;
    int type;
    void (*to_title)(void); /* set by the game; NULL hides "Title screen" */
    void (*shot)(const char *path); /* for the test script in the OpenGL games */
    void (*report)(char *out, size_t n); /* the game's state, for the script's "say" */
    SDL_Window *win;
    Uint64 last;
} gp = {.volume = 0.8f, .rumble = true};

/* ------------------------------------------------------------------ settings */
GPI bool gp_settings_path(char *out, size_t n) {
    char *p = SDL_GetPrefPath("doomedl", "forge-games");
    if (!p) return false;
    snprintf(out, n, "%ssettings", p);
    SDL_free(p);
    return true;
}
GPI void gp_load(void) {
    char path[1024];
    gp.loaded = true;
    if (!gp_settings_path(path, sizeof path)) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    int v = 80, full = 0, rumble = 1;
    if (fscanf(f, "%d %d %d", &v, &full, &rumble) >= 1) {
        gp.volume = (v < 0 ? 0 : v > 100 ? 100 : v) / 100.0f;
        gp.fullscreen = full != 0;
        gp.rumble = rumble != 0;
    }
    fclose(f);
}
GPI void gp_save(void) {
    char path[1024];
    if (getenv("FORGE_PADSCRIPT") || !gp_settings_path(path, sizeof path)) return;
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%d %d %d\n", (int)lroundf(gp.volume * 100), gp.fullscreen, gp.rumble);
    fclose(f);
}
/* Master volume for audio callbacks. */
GPI float gp_volume(void) { return gp.volume; }

/* ------------------------------------------------------------------ devices */
GPI int gp_slot_of(SDL_JoystickID id) {
    for (int i = 0; i < GP_MAX; i++)
        if (gp_pads[i] && SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(gp_pads[i])) == id) return i;
    return -1;
}
GPI void gp_set_type(SDL_GameController *p) {
    const char *force = getenv("FORGE_PADTYPE");
    if (force) { gp.type = !strcmp(force, "ps") ? GP_PS : !strcmp(force, "nintendo") ? GP_NINTENDO : GP_XBOX; return; }
    switch (SDL_GameControllerGetType(p)) {
    case SDL_CONTROLLER_TYPE_PS3: case SDL_CONTROLLER_TYPE_PS4: case SDL_CONTROLLER_TYPE_PS5: gp.type = GP_PS; break;
    case SDL_CONTROLLER_TYPE_NINTENDO_SWITCH_PRO: gp.type = GP_NINTENDO; break;
    default: gp.type = GP_XBOX; break;
    }
}
GPI void gp_scan(void) {
    for (int i = 0; i < SDL_NumJoysticks(); i++) {
        if (!SDL_IsGameController(i) || gp_slot_of(SDL_JoystickGetDeviceInstanceID(i)) >= 0) continue;
        for (int s = 0; s < GP_MAX; s++)
            if (!gp_pads[s]) {
                gp_pads[s] = SDL_GameControllerOpen(i);
                if (gp_pads[s]) {
                    gp_set_type(gp_pads[s]);
                    gp.used_pad = true; /* until a key is pressed */
                }
                break;
            }
    }
}
/* The pad of a player (0 or 1); NULL when there is none. */
GPI SDL_GameController *gp_pad(int player) { return player >= 0 && player < GP_MAX ? gp_pads[player] : NULL; }
GPI int gp_count(void) { return (gp_pads[0] != NULL) + (gp_pads[1] != NULL); }

/* A stick with a round dead zone, rescaled so it starts from 0. */
GPI void gp_deadzone(float x, float y, float *ox, float *oy) {
    float l = sqrtf(x * x + y * y);
    if (l < GP_DEAD) { *ox = *oy = 0; return; }
    float k = (l > 1 ? 1 : (l - GP_DEAD) / (1 - GP_DEAD)) / l;
    *ox = x * k;
    *oy = y * k;
}
GPI void gp_stick(int player, bool right, float *x, float *y) {
    SDL_GameController *p = gp_pad(player);
    *x = *y = 0;
    if (!p) return;
    gp_deadzone(SDL_GameControllerGetAxis(p, right ? SDL_CONTROLLER_AXIS_RIGHTX : SDL_CONTROLLER_AXIS_LEFTX) / 32767.0f,
                SDL_GameControllerGetAxis(p, right ? SDL_CONTROLLER_AXIS_RIGHTY : SDL_CONTROLLER_AXIS_LEFTY) / 32767.0f, x, y);
}
GPI bool gp_down(int player, SDL_GameControllerButton b) {
    return gp_pad(player) && SDL_GameControllerGetButton(gp_pad(player), b);
}
GPI float gp_trigger(int player, bool right) {
    SDL_GameController *p = gp_pad(player);
    if (!p) return 0;
    float v = SDL_GameControllerGetAxis(p, right ? SDL_CONTROLLER_AXIS_TRIGGERRIGHT : SDL_CONTROLLER_AXIS_TRIGGERLEFT) / 32767.0f;
    return v < 0.08f ? 0 : v;
}
GPI void gp_rumble_to(int player, float strength, int ms) {
    if (!gp.rumble || !gp_pad(player) || !gp.used_pad) return;
    Uint16 v = (Uint16)(strength > 1 ? 65535 : strength * 65535);
    SDL_GameControllerRumble(gp_pad(player), v, v / 2, (Uint32)ms);
}
GPI void gp_rumble(float strength, int ms) { gp_rumble_to(0, strength, ms); }

/* ------------------------------------------------------------------ labels */
GPI const char *gp_label(int b) {
    static const char *const N[3][6] = {
        {"A", "B", "X", "Y", "VIEW", "MENU"},
        {"CROSS", "CIRCLE", "SQUARE", "TRIANGLE", "SHARE", "OPTIONS"},
        {"B", "A", "Y", "X", "MINUS", "PLUS"},
    };
    int i = b == SDL_CONTROLLER_BUTTON_A ? 0 : b == SDL_CONTROLLER_BUTTON_B ? 1 : b == SDL_CONTROLLER_BUTTON_X ? 2
          : b == SDL_CONTROLLER_BUTTON_Y ? 3 : b == SDL_CONTROLLER_BUTTON_BACK ? 4 : 5;
    return N[gp.type][i];
}
/* A line of help: the keyboard text, or the pad's when a pad was used last.
 * In the pad text {A} {B} {X} {Y} {START} {BACK} become the pad's own names.
 * Returns one of a few static buffers. */
GPI const char *gp_prompt(const char *keys, const char *padtext) {
    if (!gp.used_pad || !gp_count()) return keys;
    static char buf[4][200];
    static int turn;
    char *out = buf[turn = (turn + 1) % 4];
    size_t n = 0;
    static const struct { const char *tag; int b; } T[] = {
        {"{A}", SDL_CONTROLLER_BUTTON_A}, {"{B}", SDL_CONTROLLER_BUTTON_B}, {"{X}", SDL_CONTROLLER_BUTTON_X},
        {"{Y}", SDL_CONTROLLER_BUTTON_Y}, {"{BACK}", SDL_CONTROLLER_BUTTON_BACK}, {"{START}", SDL_CONTROLLER_BUTTON_START}};
    for (const char *s = padtext; *s && n < 180;) {
        int k = -1;
        for (int i = 0; i < 6; i++)
            if (!strncmp(s, T[i].tag, strlen(T[i].tag))) { k = i; break; }
        if (k >= 0) {
            n += (size_t)snprintf(out + n, 199 - n, "%s", gp_label(T[k].b));
            s += strlen(T[k].tag);
        } else out[n++] = *s++;
    }
    out[n] = 0;
    return out;
}

/* ------------------------------------------------------------------ drawing */
GPI void gp_text(SDL_Renderer *r, const char *s, float x, float y, float sc, Uint8 cr, Uint8 cg, Uint8 cb, Uint8 ca) {
    static const char extra[] = "%#";
    static const unsigned char X[2][7] = {{24, 25, 2, 4, 8, 19, 3}, {10, 10, 31, 10, 31, 10, 10}};
    SDL_SetRenderDrawBlendMode(r, SDL_BLENDMODE_BLEND);
    SDL_SetRenderDrawColor(r, cr, cg, cb, ca);
    for (; *s; s++, x += 6.4f * sc) {
        char c = (*s >= 'a' && *s <= 'z') ? (char)(*s - 32) : *s;
        const char *at = c ? strchr(FG_FONT_CHARS, c) : NULL, *ex = c ? strchr(extra, c) : NULL;
        const unsigned char *g = at ? FG_FONT[at - FG_FONT_CHARS] : ex ? X[ex - extra] : NULL;
        if (!g) continue;
        SDL_FRect px[35];
        int n = 0;
        for (int row = 0; row < 7; row++)
            for (int col = 0; col < 5; col++)
                if (g[row] & (16 >> col)) px[n++] = (SDL_FRect){x + col * sc, y + row * sc, sc * 1.15f, sc};
        SDL_RenderFillRectsF(r, px, n);
    }
}
GPI float gp_text_w(const char *s, float sc) { return strlen(s) * 6.4f * sc - 1.4f * sc; }
GPI void gp_textc(SDL_Renderer *r, const char *s, float cx, float y, float sc, Uint8 cr, Uint8 cg, Uint8 cb, Uint8 ca) {
    gp_text(r, s, cx - gp_text_w(s, sc) / 2, y, sc, cr, cg, cb, ca);
}
GPI void gp_fill_circle(SDL_Renderer *r, float cx, float cy, float rad) {
    for (int dy = (int)-rad; dy <= (int)rad; dy++) {
        float dx = sqrtf(rad * rad - (float)(dy * dy));
        SDL_RenderDrawLineF(r, cx - dx, cy + dy, cx + dx, cy + dy);
    }
}
/* The picture of a button on the pad in use: a disc with its letter or, for a
 * PlayStation pad, its shape; a pill with the name for the others. */
GPI void gp_icon(SDL_Renderer *r, int b, float cx, float cy, float rad) {
    static const Uint8 xc[4][3] = {{86, 190, 90}, {220, 80, 70}, {70, 140, 230}, {230, 180, 50}};
    static const Uint8 pc[4][3] = {{120, 170, 250}, {240, 110, 110}, {225, 140, 210}, {90, 210, 170}};
    int i = b == SDL_CONTROLLER_BUTTON_A ? 0 : b == SDL_CONTROLLER_BUTTON_B ? 1 : b == SDL_CONTROLLER_BUTTON_X ? 2
          : b == SDL_CONTROLLER_BUTTON_Y ? 3 : -1;
    SDL_SetRenderDrawBlendMode(r, SDL_BLENDMODE_BLEND);
    if (i < 0) {
        const char *name = gp_label(b);
        float w = gp_text_w(name, rad / 6) + rad;
        SDL_FRect pill = {cx - w / 2, cy - rad * 0.8f, w, rad * 1.6f};
        SDL_SetRenderDrawColor(r, 60, 66, 90, 255);
        SDL_RenderFillRectF(r, &pill);
        gp_textc(r, name, cx, cy - rad * 7 / 12, rad / 6, 240, 242, 250, 255);
        return;
    }
    SDL_SetRenderDrawColor(r, 28, 30, 44, 255);
    gp_fill_circle(r, cx, cy, rad);
    const Uint8 *c = gp.type == GP_PS ? pc[i] : gp.type == GP_NINTENDO ? (const Uint8[]){235, 235, 240} : xc[i];
    if (gp.type != GP_PS) {
        char s[2] = {gp_label(b)[0], 0};
        gp_textc(r, s, cx, cy - rad * 0.55f, rad / 6.4f, c[0], c[1], c[2], 255);
        return;
    }
    SDL_SetRenderDrawColor(r, c[0], c[1], c[2], 255);
    float k = rad * 0.52f;
    for (float o = 0; o < 2; o++) {
        float s = k - o;
        if (i == 0) { SDL_RenderDrawLineF(r, cx - s, cy - s, cx + s, cy + s); SDL_RenderDrawLineF(r, cx - s, cy + s, cx + s, cy - s); }
        else if (i == 1) {
            for (int a = 0; a < 24; a++)
                SDL_RenderDrawLineF(r, cx + cosf(a * 0.2618f) * s, cy + sinf(a * 0.2618f) * s,
                                    cx + cosf((a + 1) * 0.2618f) * s, cy + sinf((a + 1) * 0.2618f) * s);
        } else if (i == 2) { SDL_FRect q = {cx - s, cy - s, 2 * s, 2 * s}; SDL_RenderDrawRectF(r, &q); }
        else {
            SDL_RenderDrawLineF(r, cx, cy - s, cx + s, cy + s * 0.7f);
            SDL_RenderDrawLineF(r, cx + s, cy + s * 0.7f, cx - s, cy + s * 0.7f);
            SDL_RenderDrawLineF(r, cx - s, cy + s * 0.7f, cx, cy - s);
        }
    }
}

/* ------------------------------------------------------------------ the menu */
/* True while the menu is up, and after it until the button that closed it is
 * let go: games that poll the pad must not see that press as their own. */
GPI bool gp_open(void) {
    if (gp.open) return true;
    if (!gp.swallow) return false;
    for (int p = 0; p < GP_MAX; p++)
        if (gp_down(p, SDL_CONTROLLER_BUTTON_A) || gp_down(p, SDL_CONTROLLER_BUTTON_B) ||
            gp_down(p, SDL_CONTROLLER_BUTTON_START) || gp_down(p, SDL_CONTROLLER_BUTTON_BACK)) return true;
    gp.swallow = false;
    return false;
}
GPI int gp_sel(void) { return gp.sel; }
GPI bool gp_item_shown(int i) { return i != GP_M_TITLE || (gp.to_title && gp.was_playing); }
GPI const char *gp_item(int i, char *buf, size_t n) {
    switch (i) {
    case GP_M_RESUME: return gp.was_playing ? "RESUME" : "BACK";
    case GP_M_VOLUME: snprintf(buf, n, "VOLUME  < %d%% >", (int)lroundf(gp.volume * 100)); return buf;
    case GP_M_FULL: return gp.fullscreen ? "FULL SCREEN: ON" : "FULL SCREEN: OFF";
    case GP_M_RUMBLE: return gp.rumble ? "RUMBLE: ON" : "RUMBLE: OFF";
    case GP_M_TITLE: return "TITLE SCREEN";
    default: return "QUIT GAME";
    }
}
GPI void gp_menu(bool playing) {
    gp.open = true;
    gp.was_playing = playing;
    gp.sel = GP_M_RESUME;
}
GPI void gp_close(void) { gp.open = false; gp.swallow = true; gp_save(); }
GPI void gp_apply_fullscreen(void) {
    if (gp.win) SDL_SetWindowFullscreen(gp.win, gp.fullscreen ? SDL_WINDOW_FULLSCREEN_DESKTOP : 0);
}
GPI void gp_move(int d) {
    do gp.sel = (gp.sel + d + GP_M_N) % GP_M_N;
    while (!gp_item_shown(gp.sel));
}
GPI void gp_change(int d) {
    if (gp.sel == GP_M_VOLUME) gp.volume = fminf(1, fmaxf(0, gp.volume + 0.1f * d));
    else if (gp.sel == GP_M_FULL) { gp.fullscreen = !gp.fullscreen; gp_apply_fullscreen(); }
    else if (gp.sel == GP_M_RUMBLE) { gp.rumble = !gp.rumble; gp_rumble(0.6f, 200); }
}
GPI void gp_activate(void) {
    switch (gp.sel) {
    case GP_M_RESUME: gp_close(); break;
    case GP_M_TITLE: gp_close(); if (gp.to_title) gp.to_title(); break;
    case GP_M_QUIT: {
        gp_close();
        SDL_Event q = {.type = SDL_QUIT};
        SDL_PushEvent(&q);
        break;
    }
    default: gp_change(1); break;
    }
}

/* Call for every event before the game looks at it. `playing`: a round is
 * running (Start opens the menu). `title`: the title screen (View opens it).
 * True means the event is used up. */
GPI bool gp_event(const SDL_Event *e, bool playing, bool title) {
    switch (e->type) {
    case SDL_CONTROLLERDEVICEADDED: gp_scan(); return true;
    case SDL_CONTROLLERDEVICEREMOVED: {
        int s = gp_slot_of(e->cdevice.which);
        if (s < 0) return true;
        SDL_GameControllerClose(gp_pads[s]);
        gp_pads[s] = NULL;
        /* player 1 is whoever is left */
        if (s == 0 && gp_pads[1]) { gp_pads[0] = gp_pads[1]; gp_pads[1] = NULL; }
        if (playing && !gp.open) gp_menu(true);
        return true;
    }
    case SDL_KEYDOWN:
        gp.used_pad = false;
        if (!gp.open) {
            /* F10: the same menu from the keyboard */
            if (e->key.keysym.sym != SDLK_F10 || e->key.repeat) return false;
            gp_menu(playing);
            return true;
        }
        if (e->key.keysym.sym == SDLK_F10) { gp_close(); return true; }
        switch (e->key.keysym.sym) {
        case SDLK_UP: case SDLK_w: gp_move(-1); break;
        case SDLK_DOWN: case SDLK_s: gp_move(1); break;
        case SDLK_LEFT: case SDLK_a: gp_change(-1); break;
        case SDLK_RIGHT: case SDLK_d: gp_change(1); break;
        case SDLK_RETURN: case SDLK_KP_ENTER: case SDLK_SPACE: if (!e->key.repeat) gp_activate(); break;
        case SDLK_ESCAPE: case SDLK_p: gp_close(); break;
        }
        return true;
    case SDL_CONTROLLERBUTTONDOWN: {
        int b = e->cbutton.button, s = gp_slot_of(e->cbutton.which);
        gp.used_pad = true;
        if (s >= 0) gp_set_type(gp_pads[s]);
        if (!gp.open) {
            if (playing && b == SDL_CONTROLLER_BUTTON_START) { gp_menu(true); return true; }
            if (title && b == SDL_CONTROLLER_BUTTON_BACK) { gp_menu(false); return true; }
            return false;
        }
        if (b == SDL_CONTROLLER_BUTTON_DPAD_UP) gp_move(-1);
        else if (b == SDL_CONTROLLER_BUTTON_DPAD_DOWN) gp_move(1);
        else if (b == SDL_CONTROLLER_BUTTON_DPAD_LEFT) gp_change(-1);
        else if (b == SDL_CONTROLLER_BUTTON_DPAD_RIGHT) gp_change(1);
        else if (b == SDL_CONTROLLER_BUTTON_A) gp_activate();
        else if (b == SDL_CONTROLLER_BUTTON_B || b == SDL_CONTROLLER_BUTTON_START || b == SDL_CONTROLLER_BUTTON_BACK) gp_close();
        return true;
    }
    case SDL_CONTROLLERAXISMOTION: {
        if (abs(e->caxis.value) > 16000) gp.used_pad = true;
        if (!gp.open || e->caxis.axis > SDL_CONTROLLER_AXIS_LEFTY) return gp.open;
        int dir = abs(e->caxis.value) < 16000 ? 0 : (e->caxis.value > 0 ? 1 : 2) + (e->caxis.axis ? 2 : 0);
        if (dir && dir != gp.stick_dir) {
            if (dir <= 2) gp_change(dir == 1 ? 1 : -1);
            else gp_move(dir == 3 ? 1 : -1);
        }
        gp.stick_dir = dir;
        return true;
    }
    case SDL_MOUSEBUTTONDOWN: case SDL_MOUSEBUTTONUP: case SDL_CONTROLLERBUTTONUP: case SDL_KEYUP:
        return gp.open;
    default: return false;
    }
}

GPI void gp_draw(SDL_Renderer *r) {
    if (!gp.open) return;
    int w, h, ow, oh;
    SDL_RenderGetLogicalSize(r, &w, &h);
    SDL_GetRendererOutputSize(r, &ow, &oh);
    if (!w || !h) { w = ow; h = oh; }
    float u = fminf(w / 960.0f, h / 600.0f);
    SDL_SetRenderDrawBlendMode(r, SDL_BLENDMODE_BLEND);
    SDL_SetRenderDrawColor(r, 4, 6, 14, 190);
    SDL_FRect all = {0, 0, (float)w, (float)h}, box = {w / 2 - 210 * u, h / 2 - 190 * u, 420 * u, 380 * u};
    SDL_RenderFillRectF(r, &all);
    SDL_SetRenderDrawColor(r, 22, 26, 44, 245);
    SDL_RenderFillRectF(r, &box);
    SDL_SetRenderDrawColor(r, 127, 142, 245, 255);
    SDL_RenderDrawRectF(r, &box);
    gp_textc(r, gp.was_playing ? "PAUSED" : "MENU", w / 2.0f, box.y + 24 * u, 5 * u, 235, 238, 255, 255);
    float y = box.y + 90 * u;
    for (int i = 0; i < GP_M_N; i++) {
        if (!gp_item_shown(i)) continue;
        char buf[64];
        if (i == gp.sel) {
            SDL_FRect hl = {box.x + 20 * u, y - 9 * u, box.w - 40 * u, 36 * u};
            SDL_SetRenderDrawColor(r, 127, 142, 245, 90);
            SDL_RenderFillRectF(r, &hl);
        }
        gp_textc(r, gp_item(i, buf, sizeof buf), w / 2.0f, y, 2.6f * u, 235, 238, 255, i == gp.sel ? 255 : 170);
        y += 40 * u;
    }
    if (gp.used_pad && gp_count()) {
        float by = box.y + box.h - 26 * u;
        gp_icon(r, SDL_CONTROLLER_BUTTON_A, w / 2 - 110 * u, by, 13 * u);
        gp_text(r, "SELECT", w / 2 - 88 * u, by - 7 * u, 2 * u, 200, 205, 230, 255);
        gp_icon(r, SDL_CONTROLLER_BUTTON_B, w / 2 + 40 * u, by, 13 * u);
        gp_text(r, "BACK", w / 2 + 62 * u, by - 7 * u, 2 * u, 200, 205, 230, 255);
    }
}

/* ------------------------------------------------------------------ test script
 * One command a line:  w N (wait N frames) | tap BTN | down BTN | up BTN
 *   axis NAME -100..100 | plug | unplug | plug2 | tap2 BTN | axis2 NAME V
 *   shot FILE | say TEXT | quit
 * BTN and NAME are SDL's: a b x y back start dpup leftx righttrigger ... */
static struct { FILE *f; int wait, release[2]; bool started, on; SDL_Joystick *joy[2]; int rel_btn[2]; } gps;

GPI void gps_plug(int n) {
    if (gps.joy[n]) return;
    int idx = SDL_JoystickAttachVirtual(SDL_JOYSTICK_TYPE_GAMECONTROLLER, SDL_CONTROLLER_AXIS_MAX, SDL_CONTROLLER_BUTTON_MAX, 0);
    if (idx < 0) { fprintf(stderr, "padscript: %s\n", SDL_GetError()); return; }
    gps.joy[n] = SDL_JoystickOpen(idx);
    SDL_JoystickSetVirtualAxis(gps.joy[n], SDL_CONTROLLER_AXIS_TRIGGERLEFT, -32768);
    SDL_JoystickSetVirtualAxis(gps.joy[n], SDL_CONTROLLER_AXIS_TRIGGERRIGHT, -32768);
}
GPI void gps_unplug(int n) {
    if (!gps.joy[n]) return;
    SDL_JoystickID id = SDL_JoystickInstanceID(gps.joy[n]);
    for (int i = 0; i < SDL_NumJoysticks(); i++)
        if (SDL_JoystickGetDeviceInstanceID(i) == id) { SDL_JoystickDetachVirtual(i); break; }
    SDL_JoystickClose(gps.joy[n]);
    gps.joy[n] = NULL;
}
GPI void gps_step(SDL_Renderer *r) {
    if (!gps.started) {
        gps.started = true;
        const char *path = getenv("FORGE_PADSCRIPT");
        if (path && (gps.f = fopen(path, "r"))) { gps.on = true; SDL_SetHint(SDL_HINT_JOYSTICK_ALLOW_BACKGROUND_EVENTS, "1"); }
    }
    if (!gps.f) return;
    for (int n = 0; n < 2; n++)
        if (gps.release[n] && !--gps.release[n]) SDL_JoystickSetVirtualButton(gps.joy[n], gps.rel_btn[n], 0);
    if (gps.wait > 0) { gps.wait--; return; }
    char line[512], cmd[32], a[400];
    while (fgets(line, sizeof line, gps.f)) {
        a[0] = 0;
        int v = 0;
        if (sscanf(line, "%31s %399s %d", cmd, a, &v) < 1 || cmd[0] == '#') continue;
        int n = cmd[strlen(cmd) - 1] == '2' && strcmp(cmd, "plug2") ? 1 : 0;
        if (!strcmp(cmd, "w")) { gps.wait = atoi(a); return; }
        else if (!strcmp(cmd, "plug")) gps_plug(0);
        else if (!strcmp(cmd, "plug2")) gps_plug(1);
        else if (!strcmp(cmd, "unplug")) gps_unplug(0);
        else if (!strncmp(cmd, "tap", 3) || !strncmp(cmd, "down", 4) || !strncmp(cmd, "up", 2)) {
            int b = SDL_GameControllerGetButtonFromString(a);
            if (b < 0 || !gps.joy[n]) { fprintf(stderr, "padscript: bad %s", line); continue; }
            SDL_JoystickSetVirtualButton(gps.joy[n], b, cmd[0] != 'u');
            if (cmd[0] == 't') { gps.release[n] = 3; gps.rel_btn[n] = b; gps.wait = 6; return; }
        } else if (!strncmp(cmd, "axis", 4)) {
            int ax = SDL_GameControllerGetAxisFromString(a);
            if (ax < 0 || !gps.joy[n]) { fprintf(stderr, "padscript: bad %s", line); continue; }
            int raw = ax >= SDL_CONTROLLER_AXIS_TRIGGERLEFT ? -32768 + v * 65535 / 100 : v * 32767 / 100;
            SDL_JoystickSetVirtualAxis(gps.joy[n], ax, (Sint16)raw);
        } else if (!strcmp(cmd, "say")) {
            char more[128] = "";
            if (gp.report) gp.report(more, sizeof more);
            printf("padscript: %s (pads %d, menu %d)%s\n", a, gp_count(), gp.open, more);
            fflush(stdout);
        } else if (!strcmp(cmd, "shot") && r) {
            int w, h;
            SDL_GetRendererOutputSize(r, &w, &h);
            SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_ARGB8888);
            if (s) {
                if (!SDL_RenderReadPixels(r, NULL, SDL_PIXELFORMAT_ARGB8888, s->pixels, s->pitch)) SDL_SaveBMP(s, a);
                SDL_FreeSurface(s);
            }
        } else if (!strcmp(cmd, "shot") && gp.shot) gp.shot(a);
        else if (!strcmp(cmd, "quit")) {
            SDL_Event q = {.type = SDL_QUIT};
            SDL_PushEvent(&q);
        }
    }
    fclose(gps.f);
    gps.f = NULL;
}

/* ------------------------------------------------------------------ frame */
/* Call once before the loop. */
GPI void gp_init(SDL_Window *win) {
    gp.win = win;
    SDL_InitSubSystem(SDL_INIT_GAMECONTROLLER);
    SDL_GameControllerEventState(SDL_ENABLE);
    gp_load();
    if (gp.fullscreen && !getenv("FORGE_PADSCRIPT")) gp_apply_fullscreen();
    /* tests run the OpenGL games on software rendering: let them be small */
    int pw, ph;
    const char *size = getenv("FORGE_PADSIZE");
    if (size && sscanf(size, "%dx%d", &pw, &ph) == 2) SDL_SetWindowSize(win, pw, ph);
    gp_scan();
}
/* Wait out the rest of the frame; sleep much longer while nothing moves. */
GPI void gp_pace(bool still) {
    bool focused = !gp.win || (SDL_GetWindowFlags(gp.win) & SDL_WINDOW_INPUT_FOCUS) || gps.on;
    if (!focused) SDL_WaitEventTimeout(NULL, 200);
    else if ((still || gp.open) && !gps.on) SDL_WaitEventTimeout(NULL, 50);
    Uint64 f = SDL_GetPerformanceFrequency(), now = SDL_GetPerformanceCounter();
    double ms = gp.last ? (double)(now - gp.last) * 1000.0 / (double)f : 100;
    if (ms < 15.5) SDL_Delay((Uint32)(16.6 - ms));
    gp.last = SDL_GetPerformanceCounter();
}
/* In place of SDL_RenderPresent. `still`: the game itself is paused. */
GPI void gp_present(SDL_Renderer *r, bool still) {
    gp_draw(r);
    gps_step(r);
    SDL_RenderPresent(r);
    gp_pace(still);
}
/* The same menu for the two OpenGL games, in their HUD primitives (hrect, htext). */
#define GP_DEFINE_GL_MENU                                                                        \
    static void gp_gl_shot(const char *path) {                                                   \
        GLint v[4];                                                                              \
        glGetIntegerv(GL_VIEWPORT, v);                                                           \
        SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, v[2], v[3], 32, SDL_PIXELFORMAT_ABGR8888); \
        if (!s) return;                                                                          \
        glBindFramebuffer(GL_READ_FRAMEBUFFER, 0);                                               \
        glReadPixels(0, 0, v[2], v[3], GL_RGBA, GL_UNSIGNED_BYTE, s->pixels);                    \
        SDL_Surface *f = SDL_CreateRGBSurfaceWithFormat(0, v[2], v[3], 32, SDL_PIXELFORMAT_ABGR8888); \
        for (int y = 0; f && y < v[3]; y++)                                                      \
            memcpy((Uint8 *)f->pixels + y * f->pitch, (Uint8 *)s->pixels + (v[3] - 1 - y) * s->pitch, (size_t)v[2] * 4); \
        if (f) SDL_SaveBMP(f, path);                                                             \
        SDL_FreeSurface(f);                                                                      \
        SDL_FreeSurface(s);                                                                      \
    }                                                                                            \
    static void gp_gl_menu(float w, float h) {                                                   \
        if (!gp.open) return;                                                                    \
        float u = h / 600.0f, y = h / 2 - 100 * u;                                               \
        hrect(0, 0, w, h, 0, 0, 0, 0.72f);                                                       \
        htext(gp.was_playing ? "PAUSED" : "MENU", w / 2, y - 60 * u, 4 * u, 1, 1, 1, 1, 1);      \
        for (int i = 0; i < GP_M_N; i++) {                                                       \
            if (!gp_item_shown(i)) continue;                                                     \
            char buf[64];                                                                        \
            float on = i == gp.sel ? 1.0f : 0.55f;                                               \
            if (i == gp.sel) hrect(w / 2 - 190 * u, y - 8 * u, 380 * u, 32 * u, 0.3f, 0.35f, 0.9f, 0.5f); \
            htext(gp_item(i, buf, sizeof buf), w / 2, y, 2 * u, on, on, on, 1, 1);               \
            y += 40 * u;                                                                         \
        }                                                                                        \
    }
#endif
