/* Lantern Watch: tower defence. Moths follow the path to the lantern; build and
 * raise towers beside it. Twenty waves on each of two roads. */
#include "../../common/arcade.h"

#define GW 18
#define GH 10
#define CELL 50
#define OX 30
#define OY 66
#define NWAVE 20
#define NM 160
#define NS 200

enum { T_SPARK, T_FROST, T_MORTAR, T_N };
static const struct { const char *name; int cost; float range, rate, dmg; Col c; } TW[T_N] = {
    {"SPARK", 50, 120, 0.38f, 9, {255, 214, 90}},
    {"FROST", 70, 105, 0.8f, 4, {120, 220, 255}},
    {"MORTAR", 110, 165, 1.5f, 30, {255, 130, 90}}};
static const int PATH[2][10][2] = {
    {{-1, 1}, {4, 1}, {4, 7}, {8, 7}, {8, 2}, {12, 2}, {12, 8}, {16, 8}, {16, 4}, {18, 4}},
    {{-1, 5}, {2, 5}, {2, 1}, {14, 1}, {14, 4}, {5, 4}, {5, 8}, {11, 8}, {11, 6}, {18, 6}}};
static struct { int type, level; float cool, ang, kick; } tw[GH][GW];
static bool road[GH][GW];
static struct { bool on; int hp, max, kind; float x, y, slow, t; int seg; float travelled; } m[NM];
static struct { bool on; float x, y, tx, ty, t, dur; int type, target, dmg; } sh[NS];
static int map, gold, lamps, wave, to_send, cur_x, cur_y, pick;
static float send_t, rest;

static float cx_of(int c) { return OX + c * CELL + CELL / 2.0f; }
static float cy_of(int r) { return OY + r * CELL + CELL / 2.0f; }
static void lay_road(void) {
    memset(road, 0, sizeof road);
    for (int i = 0; i < 9; i++) {
        int x = PATH[map][i][0], y = PATH[map][i][1], tx = PATH[map][i + 1][0], ty = PATH[map][i + 1][1];
        for (;;) {
            if (x >= 0 && x < GW && y >= 0 && y < GH) road[y][x] = true;
            if (x == tx && y == ty) break;
            x += (tx > x) - (tx < x);
            y += (ty > y) - (ty < y);
        }
    }
}
static void reset(int mode) {
    map = mode;
    lay_road();
    memset(tw, 0, sizeof tw);
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) tw[y][x].level = 0;
    memset(m, 0, sizeof m);
    memset(sh, 0, sizeof sh);
    gold = 170; lamps = 15; wave = 0; to_send = 0; rest = 12; pick = 0;
    cur_x = 6; cur_y = 4;
}
static int cost_up(int x, int y) { return TW[tw[y][x].type].cost * (tw[y][x].level + 1) * 4 / 5; }
static bool build_at(int x, int y) {
    if (road[y][x]) return false;
    if (!tw[y][x].level) {
        if (gold < TW[pick].cost) return false;
        gold -= TW[pick].cost;
        tw[y][x] = (__typeof__(tw[0][0])){pick, 1, 0, -1.57f, 0};
    } else {
        if (tw[y][x].level >= 3 || gold < cost_up(x, y)) return false;
        gold -= cost_up(x, y);
        tw[y][x].level++;
    }
    tone(500, 900, 90, WV_SQUARE, 0.14f, 0);
    tone(750, 1300, 90, WV_SQUARE, 0.1f, 80);
    burst(cx_of(x), cy_of(y), 14, 160, TW[tw[y][x].type].c);
    return true;
}
static void sell(int x, int y) {
    if (!tw[y][x].level) return;
    int back = TW[tw[y][x].type].cost / 2;
    for (int l = 1; l < tw[y][x].level; l++) back += TW[tw[y][x].type].cost * (l + 1) * 2 / 5;
    gold += back;
    tw[y][x].level = 0;
    tone(700, 300, 120, WV_TRI, 0.2f, 0);
}
static void next_wave(void) {
    if (to_send || wave >= NWAVE) return;
    /* calling early pays */
    if (wave) gold += (int)rest * 2;
    wave++;
    A.level = wave;
    to_send = 7 + wave;
    send_t = 0;
    char b[24];
    snprintf(b, sizeof b, wave % 5 ? "WAVE %d" : "WAVE %d: GREAT MOTHS", wave);
    banner(b);
    tone(220, 440, 250, WV_TRI, 0.25f, 0);
}
static void send_one(void) {
    for (int i = 0; i < NM; i++)
        if (!m[i].on) {
            int kind = wave % 5 == 0 && to_send % 6 == 0 ? 2 : wave > 3 && to_send % 4 == 0 ? 1 : 0;
            float hp = 22 * powf(1.19f, (float)(wave - 1)) * (kind == 2 ? 6 : kind == 1 ? 0.7f : 1);
            m[i] = (__typeof__(m[0])){true, (int)hp, (int)hp, kind, cx_of(PATH[map][0][0]), cy_of(PATH[map][0][1]), 0, frange(0, 6), 1, 0};
            return;
        }
}
static void damage(int i, int dmg) {
    if (!m[i].on) return;
    m[i].hp -= dmg;
    if (m[i].hp <= 0) {
        m[i].on = false;
        int worth = m[i].kind == 2 ? 30 : 5;
        gold += worth;
        A.score += worth * 2 + wave;
        burst(m[i].x, m[i].y, m[i].kind == 2 ? 40 : 12, 190, RGB(220, 190, 255));
        tone(900, 300, 50, WV_NOISE, 0.08f, 0);
    }
}
static void sim(float dt) {
    if (to_send) {
        send_t -= dt;
        if (send_t <= 0) { send_one(); to_send--; send_t = fmaxf(0.3f, 0.8f - wave * 0.02f); }
    } else if (wave < NWAVE) {
        rest -= dt;
        if (rest <= 0) next_wave();
    }
    bool any = false;
    for (int i = 0; i < NM; i++) {
        if (!m[i].on) continue;
        any = true;
        m[i].t += dt;
        float v = (m[i].kind == 1 ? 105 : m[i].kind == 2 ? 40 : 62) * (m[i].slow > 0 ? 0.5f : 1) * dt;
        m[i].slow -= dt;
        while (v > 0 && m[i].on) {
            float tx = cx_of(PATH[map][m[i].seg][0]), ty = cy_of(PATH[map][m[i].seg][1]);
            float d = hypotf(tx - m[i].x, ty - m[i].y), go = fminf(v, d);
            if (d > 0.001f) { m[i].x += (tx - m[i].x) / d * go; m[i].y += (ty - m[i].y) / d * go; }
            m[i].travelled += go;
            v -= go;
            if (d <= go + 0.001f) {
                if (++m[i].seg >= 10) {
                    m[i].on = false;
                    lamps -= m[i].kind == 2 ? 5 : 1;
                    A.shake = 0.25f;
                    gp_rumble(0.7f, 180);
                    tone(160, 60, 250, WV_SQUARE, 0.25f, 0);
                }
            }
        }
    }
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (!tw[y][x].level) continue;
            tw[y][x].cool -= dt;
            tw[y][x].kick -= dt;
            int type = tw[y][x].type, lvl = tw[y][x].level, best = -1;
            float range = TW[type].range * (1 + 0.1f * (lvl - 1)), far = -1;
            /* the one furthest along the road */
            for (int i = 0; i < NM; i++)
                if (m[i].on && m[i].travelled > far && hypotf(m[i].x - cx_of(x), m[i].y - cy_of(y)) <= range) { far = m[i].travelled; best = i; }
            if (best < 0) continue;
            tw[y][x].ang = atan2f(m[best].y - cy_of(y), m[best].x - cx_of(x));
            if (tw[y][x].cool > 0) continue;
            tw[y][x].cool = TW[type].rate;
            tw[y][x].kick = 0.1f;
            for (int s = 0; s < NS; s++)
                if (!sh[s].on) {
                    float dur = type == T_MORTAR ? 0.45f : 0.12f;
                    sh[s] = (__typeof__(sh[0])){true, cx_of(x), cy_of(y), m[best].x, m[best].y, 0, dur, type, best, (int)(TW[type].dmg * (1 + 0.8f * (lvl - 1)))};
                    break;
                }
            if (type == T_SPARK) tone(1400, 900, 25, WV_SQUARE, 0.035f, 0);
            else if (type == T_FROST) tone(1800, 2400, 60, WV_SINE, 0.06f, 0);
            else tone(160, 60, 120, WV_NOISE, 0.14f, 0);
        }
    for (int s = 0; s < NS; s++) {
        if (!sh[s].on) continue;
        sh[s].t += dt;
        if (sh[s].type != T_MORTAR && m[sh[s].target].on) { sh[s].tx = m[sh[s].target].x; sh[s].ty = m[sh[s].target].y; }
        if (sh[s].t < sh[s].dur) continue;
        sh[s].on = false;
        if (sh[s].type == T_MORTAR) {
            burst(sh[s].tx, sh[s].ty, 22, 220, TW[T_MORTAR].c);
            for (int i = 0; i < NM; i++)
                if (m[i].on && hypotf(m[i].x - sh[s].tx, m[i].y - sh[s].ty) < 52) damage(i, sh[s].dmg);
        } else {
            if (sh[s].type == T_FROST) m[sh[s].target].slow = 1.6f;
            damage(sh[s].target, sh[s].dmg);
        }
    }
    if (lamps <= 0) { lamps = 0; game_over("THE LANTERN IS OUT"); }
    else if (wave >= NWAVE && !to_send && !any) {
        A.score += lamps * 100 + gold;
        game_over("DAWN. THE LANTERN HOLDS");
    }
}
static void step(float dt, const In in[2]) {
    const In *c = &in[0];
    static float rep;
    rep -= dt;
    bool first = c->left || c->right || c->up || c->down;
    bool held = fabsf(c->mx) > 0.55f || fabsf(c->my) > 0.55f;
    if (first || (held && rep <= 0)) {
        cur_x = (int)clampf(cur_x + (c->mx > 0.55f) - (c->mx < -0.55f), 0, GW - 1);
        cur_y = (int)clampf(cur_y + (c->my > 0.55f) - (c->my < -0.55f), 0, GH - 1);
        rep = first ? 0.25f : 0.08f;
    }
    if (c->mouse_moved || c->mouse_hit) {
        cur_x = (int)clampf((c->mouse_x - OX) / CELL, 0, GW - 1);
        cur_y = (int)clampf((c->mouse_y - OY) / CELL, 0, GH - 1);
        if (c->mouse_hit && c->mouse_y > OY + GH * CELL) {
            int k = (int)((c->mouse_x - 30) / 190);
            if (k >= 0 && k < T_N) pick = k;
            else if (c->mouse_x > W - 260) next_wave();
        }
    }
    const Uint8 *ks = SDL_GetKeyboardState(NULL);
    for (int i = 0; i < T_N; i++)
        if (!A.headless && ks[SDL_SCANCODE_1 + i]) pick = i;
    if (c->x_hit || c->lb_hit) { pick = (pick + 1) % T_N; tone(1000, 1000, 30, WV_SQUARE, 0.08f, 0); }
    if (c->a_hit || (c->mouse_hit && c->mouse_y < OY + GH * CELL)) {
        if (!build_at(cur_x, cur_y)) tone(120, 100, 90, WV_SQUARE, 0.15f, 0);
    }
    if (c->b_hit) sell(cur_x, cur_y);
    if (c->y_hit || c->rb_hit) next_wave();
    sim(dt);
}
static void draw_tower(float x, float y, int type, int level, float ang, float kick) {
    Col c = TW[type].c;
    disc(x, y, 22, RGB(36, 40, 70), 255);
    ring(x, y, 22, c, 220);
    ring(x, y, 21, c, 220);
    float k = kick > 0 ? 3 : 0;
    if (type == T_SPARK) box_at(x + cosf(ang) * (13 - k), y + sinf(ang) * (13 - k), 24, 8, ang, c, 255);
    else if (type == T_FROST) ngon(x, y, 16 + k, 6, ang, c, 255);
    else { box_at(x + cosf(ang) * (9 - k), y + sinf(ang) * (9 - k), 20, 12, ang, RGB(200, 90, 70), 255); disc(x, y, 9, c, 255); }
    disc(x, y, 5, RGB(250, 250, 255), 255);
    for (int i = 0; i < level; i++) rect(x - 11 + i * 8, y + 19, 6, 4, c, 255);
}
static void draw(void) {
    backdrop(RGB(14, 22, 46), RGB(10, 14, 28));
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (road[y][x]) rect(OX + x * CELL, OY + y * CELL, CELL, CELL, RGB(72, 62, 84), 255);
            else rect(OX + x * CELL + 1, OY + y * CELL + 1, CELL - 2, CELL - 2, (x + y) % 2 ? RGB(28, 46, 62) : RGB(32, 52, 68), 255);
        }
    for (int i = 0; i < 9; i++) {
        float x0 = cx_of(PATH[map][i][0]), y0 = cy_of(PATH[map][i][1]), x1 = cx_of(PATH[map][i + 1][0]), y1 = cy_of(PATH[map][i + 1][1]);
        float len = hypotf(x1 - x0, y1 - y0);
        for (float d = fmodf(A.t * 24, 24); d < len; d += 24) {
            float x = x0 + (x1 - x0) * d / len, y = y0 + (y1 - y0) * d / len;
            if (x > OX && x < OX + GW * CELL) rect(x - 2, y - 2, 4, 4, RGB(150, 130, 160), 160);
        }
    }
    float lx = OX + GW * CELL - 8, ly = cy_of(PATH[map][9][1]);
    glow(lx, ly, 90 + sinf(A.t * 5) * 6, RGB(255, 200, 100), 220);
    box_at(lx, ly, 22, 30, 0, RGB(255, 225, 150), 255);
    box_at(lx, ly - 18, 30, 6, 0, RGB(90, 70, 60), 255);
    box_at(lx, ly + 18, 30, 6, 0, RGB(90, 70, 60), 255);
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++)
            if (tw[y][x].level) draw_tower(cx_of(x), cy_of(y), tw[y][x].type, tw[y][x].level, tw[y][x].ang, tw[y][x].kick);
    for (int i = 0; i < NM; i++) {
        if (!m[i].on || m[i].x < OX - 10) continue;
        float s = m[i].kind == 2 ? 2.3f : m[i].kind == 1 ? 1.05f : 1.35f, flap = fabsf(sinf(m[i].t * 14));
        float x = m[i].x, y = m[i].y + sinf(m[i].t * 5) * 3;
        Col c = m[i].slow > 0 ? RGB(130, 210, 255) : m[i].kind == 1 ? RGB(255, 160, 200) : m[i].kind == 2 ? RGB(190, 130, 255) : RGB(214, 196, 160);
        for (int w = -1; w <= 1; w += 2) {
            SDL_FPoint p[3] = {{x, y}, {x + w * 15 * s * flap, y - 9 * s}, {x + w * 12 * s * flap, y + 8 * s}};
            poly(p, 3, c, 235);
        }
        box_at(x, y, 5 * s, 13 * s, 0, RGB(90, 70, 80), 255);
        if (m[i].hp < m[i].max) {
            rect(x - 12, y - 16 * s, 24, 3, RGB(40, 30, 40), 255);
            rect(x - 12, y - 16 * s, 24.0f * m[i].hp / m[i].max, 3, RGB(130, 240, 140), 255);
        }
    }
    for (int s = 0; s < NS; s++) {
        if (!sh[s].on) continue;
        float p = sh[s].t / sh[s].dur, x = sh[s].x + (sh[s].tx - sh[s].x) * p, y = sh[s].y + (sh[s].ty - sh[s].y) * p;
        if (sh[s].type == T_MORTAR) y -= sinf(p * 3.14159f) * 46;
        glow(x, y, sh[s].type == T_MORTAR ? 18 : 11, TW[sh[s].type].c, 255);
        disc(x, y, sh[s].type == T_MORTAR ? 5 : 3, RGB(255, 255, 255), 255);
    }
    if (A.state == A_TITLE) return;
    float x = OX + cur_x * CELL, y = OY + cur_y * CELL;
    int t = tw[cur_y][cur_x].level ? tw[cur_y][cur_x].type : pick;
    if (!road[cur_y][cur_x]) ring(x + CELL / 2, y + CELL / 2, TW[t].range * (tw[cur_y][cur_x].level ? 1 + 0.1f * (tw[cur_y][cur_x].level - 1) : 1), TW[t].c, 150);
    for (int i = 0; i < 3; i++) frame_rect(x + i, y + i, CELL - 2 * i, CELL - 2 * i, road[cur_y][cur_x] ? RGB(255, 100, 100) : RGB(255, 255, 255), 255);
    char b[96];
    snprintf(b, sizeof b, "GOLD %d     LAMPS %d     WAVE %d/%d     SCORE %d", gold, lamps, wave, NWAVE, A.score);
    text(b, 30, 24, 2.4f, RGB(255, 236, 190), 255);
    for (int i = 0; i < T_N; i++) {
        float bx = 30 + i * 190;
        rect(bx, 568 - 2, 180, 28, i == pick ? RGB(70, 80, 140) : RGB(30, 34, 60), 255);
        disc(bx + 16, 578, 8, TW[i].c, 255);
        snprintf(b, sizeof b, "%s %d", TW[i].name, TW[i].cost);
        text(b, bx + 32, 573, 1.8f, gold >= TW[i].cost ? RGB(255, 255, 255) : RGB(140, 140, 160), 255);
    }
    if (tw[cur_y][cur_x].level && tw[cur_y][cur_x].level < 3) snprintf(b, sizeof b, "RAISE %d", cost_up(cur_x, cur_y));
    else b[0] = 0;
    text(b, 610, 573, 1.8f, RGB(255, 225, 150), 255);
    if (!to_send && wave < NWAVE) snprintf(b, sizeof b, "%s NEXT WAVE IN %d", gp_prompt("R", "RB"), (int)ceilf(rest));
    else b[0] = 0;
    text(b, W - 250, 573, 1.6f, RGB(200, 220, 255), 255);
    if (gp.used_pad && gp_count())
        textc(gp_prompt("", "{A} BUILD/RAISE  {B} SELL  {X} TOWER  {Y} CALL WAVE"), W / 2.0f, 49, 1.5f, RGB(220, 224, 250), 230);
    else textc("CLICK/SPACE BUILD  SHIFT SELL  Q TOWER  E CALL WAVE", W / 2.0f, 49, 1.5f, RGB(220, 224, 250), 230);
}
/* builds along the road, strongest places first */
static void bot(In in[2]) {
    static int wait;
    (void)in;
    if (++wait < 20) return;
    wait = 0;
    int bx = -1, by = -1, best = 0;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (road[y][x]) continue;
            int near = 0;
            for (int j = -2; j <= 2; j++)
                for (int i = -2; i <= 2; i++)
                    if (x + i >= 0 && x + i < GW && y + j >= 0 && y + j < GH) near += road[y + j][x + i];
            if (tw[y][x].level) near = tw[y][x].level < 3 && wave > 6 ? near - 2 : 0;
            if (near > best) { best = near; bx = x; by = y; }
        }
    if (bx < 0) return;
    pick = (bx + by) % 5 == 0 ? T_FROST : (bx * 3 + by) % 4 == 0 ? T_MORTAR : T_SPARK;
    cur_x = bx;
    cur_y = by;
    build_at(bx, by);
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    for (int k = 0; k < 2; k++) {
        a_start(k);
        if (road[0][0] || !road[PATH[k][1][1]][PATH[k][1][0]]) { printf("check: road %d\n", k); fails++; }
        for (int i = 0; i < 9; i++)
            if (PATH[k][i][0] != PATH[k][i + 1][0] && PATH[k][i][1] != PATH[k][i + 1][1]) { printf("check: road %d bends askew\n", k); fails++; }
    }
    a_start(0);
    int g = gold;
    pick = T_SPARK;
    if (build_at(PATH[0][1][0], PATH[0][1][1])) { printf("check: built on the road\n"); fails++; }
    if (!build_at(0, 0) || gold != g - 50) { printf("check: building costs\n"); fails++; }
    sell(0, 0);
    if (tw[0][0].level || gold != g - 25) { printf("check: selling gives half\n"); fails++; }
    /* with nothing built the moths reach the lantern */
    lamps = 2;
    next_wave();
    for (int i = 0; i < 60 * 60 && A.state == A_PLAY; i++) sim(1.0f / 60);
    if (A.state != A_OVER || lamps != 0) { printf("check: the lantern goes out\n"); fails++; }
    return fails;
}
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "lantern-watch", .title = "LANTERN WATCH", .tagline = "KEEP THE MOTHS FROM THE LIGHT",
        .help_keys = "ARROWS/MOUSE  SPACE BUILD  Q TOWER  SHIFT SELL  E CALL WAVE",
        .help_pad = "{A} BUILD  {B} SELL  {X} TOWER  {Y} CALL WAVE",
        .modes = {"THE LOW ROAD", "THE LONG ROAD"}, .accent = {255, 200, 100}, .tune = 14, .cover_at = 71,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check};
    return arcade_main(argc, argv, &g);
}
