/* padshim: drives somebody else's SDL2 game with a virtual pad, for testing.
 *
 *   PADSHIM=script LD_PRELOAD=./padshim.so game
 *
 * Script lines: w <ms>, plug, unplug, tap <button>, down <button>, up <button>,
 * axis <name> <percent>, shot <file.bmp>, say <text>. Buttons and axes have
 * SDL's controller names (a, b, start, back, dpup, leftx, ...). Nothing else is
 * touched: the game sees a controller and its own events. */
#include <SDL.h>
#include <SDL_opengl.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static FILE *script;
static SDL_Joystick *joy;
static int joy_index = -1, held = -1;
static Uint32 next_at;
static char shot[512];

static void command(char *line) {
    char cmd[32] = "", arg[512] = "";
    int v = 0;
    sscanf(line, "%31s %511s %d", cmd, arg, &v);
    fprintf(stderr, "padshim %u: %s", SDL_GetTicks(), line);
    if (!strcmp(cmd, "w")) next_at = SDL_GetTicks() + (Uint32)atoi(arg);
    else if (!strcmp(cmd, "plug") && !joy) {
        joy_index = SDL_JoystickAttachVirtual(SDL_JOYSTICK_TYPE_GAMECONTROLLER, SDL_CONTROLLER_AXIS_MAX, SDL_CONTROLLER_BUTTON_MAX, 0);
        if (joy_index >= 0) joy = SDL_JoystickOpen(joy_index);
        if (!joy) fprintf(stderr, "padshim: no virtual pad: %s\n", SDL_GetError());
        for (int a = SDL_CONTROLLER_AXIS_TRIGGERLEFT; joy && a <= SDL_CONTROLLER_AXIS_TRIGGERRIGHT; a++) SDL_JoystickSetVirtualAxis(joy, a, -32768);
    } else if (!strcmp(cmd, "unplug") && joy) {
        SDL_JoystickID id = SDL_JoystickInstanceID(joy);
        SDL_JoystickClose(joy);
        joy = NULL;
        for (int i = 0; i < SDL_NumJoysticks(); i++)
            if (SDL_JoystickGetDeviceInstanceID(i) == id) SDL_JoystickDetachVirtual(i);
    } else if ((!strcmp(cmd, "tap") || !strcmp(cmd, "down") || !strcmp(cmd, "up")) && joy) {
        int b = SDL_GameControllerGetButtonFromString(arg);
        if (b < 0) return;
        SDL_JoystickSetVirtualButton(joy, b, cmd[0] != 'u');
        if (cmd[0] == 't') { held = b; next_at = SDL_GetTicks() + 120; }
    } else if (!strcmp(cmd, "axis") && joy) {
        int a = SDL_GameControllerGetAxisFromString(arg);
        if (a >= 0) SDL_JoystickSetVirtualAxis(joy, a, (Sint16)(v * 327));
    } else if (!strcmp(cmd, "shot")) snprintf(shot, sizeof shot, "%s", arg);
    else if (!strcmp(cmd, "say")) fprintf(stderr, "padshim SAY %s\n", arg);
}
static void step(void) {
    static int tried;
    if (!tried) {
        tried = 1;
        const char *p = getenv("PADSHIM");
        if (p) script = fopen(p, "r");
        next_at = SDL_GetTicks() + 1000;
    }
    if (!script || SDL_GetTicks() < next_at) return;
    if (held >= 0) {
        if (joy) SDL_JoystickSetVirtualButton(joy, held, 0);
        held = -1;
        next_at = SDL_GetTicks() + 120;
        return;
    }
    char line[600];
    if (fgets(line, sizeof line, script)) command(line);
}

#define REAL(name) static __typeof__(&name) real; if (!real) real = (__typeof__(&name))dlsym(RTLD_NEXT, #name)
int SDL_PollEvent(SDL_Event *e) {
    REAL(SDL_PollEvent);
    step();
    return real(e);
}
int SDL_WaitEventTimeout(SDL_Event *e, int ms) {
    REAL(SDL_WaitEventTimeout);
    step();
    return real(e, ms < 0 || ms > 20 ? 20 : ms);
}
static void save(SDL_Surface *s) {
    if (s && !SDL_SaveBMP(s, shot)) fprintf(stderr, "padshim: saved %s %dx%d\n", shot, s->w, s->h);
    SDL_FreeSurface(s);
    shot[0] = 0;
}
void SDL_GL_SwapWindow(SDL_Window *win) {
    REAL(SDL_GL_SwapWindow);
    step();
    if (shot[0]) {
        int w, h;
        SDL_GL_GetDrawableSize(win, &w, &h);
        void (*read)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *) = SDL_GL_GetProcAddress("glReadPixels");
        SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_ABGR8888);
        SDL_Surface *f = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_XBGR8888);
        if (read && s && f) {
            read(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, s->pixels);
            for (int y = 0; y < h; y++) memcpy((Uint8 *)f->pixels + y * f->pitch, (Uint8 *)s->pixels + (h - 1 - y) * s->pitch, (size_t)w * 4);
        }
        SDL_FreeSurface(s);
        save(f);
    }
    real(win);
}
void SDL_RenderPresent(SDL_Renderer *r) {
    REAL(SDL_RenderPresent);
    step();
    if (shot[0]) {
        int w, h;
        SDL_GetRendererOutputSize(r, &w, &h);
        SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_XRGB8888);
        if (s && !SDL_RenderReadPixels(r, NULL, SDL_PIXELFORMAT_XRGB8888, s->pixels, s->pitch)) save(s);
        else SDL_FreeSurface(s);
    }
    real(r);
}
int SDL_UpdateWindowSurface(SDL_Window *win) {
    REAL(SDL_UpdateWindowSurface);
    step();
    if (shot[0]) {
        SDL_Surface *w = SDL_GetWindowSurface(win);
        if (w) save(SDL_ConvertSurfaceFormat(w, SDL_PIXELFORMAT_XRGB8888, 0));
    }
    return real(win);
}
