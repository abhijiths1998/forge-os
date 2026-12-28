/* Quiet Deal: patience (Klondike). Build the four suits up from the aces. Each
 * deal you clear brings the next, with fewer passes through the stock. */
#include "../../common/arcade.h"

#define CW 92.0f
#define CH 128.0f
#define TOPY 44.0f
#define TABY 192.0f
/* piles: 0 stock, 1 waste, 2 the end-the-game button, 3..6 suits, 7..13 columns */
enum { STOCK, WASTE, FINISH, F0, T0 = 7, PILES = 14 };
typedef struct { Uint8 n, c[53]; } Pile; /* a card: 0..51, 64 added when face up */
static struct State { Pile p[PILES]; int passes, score; } s, past[64];
static int draw_n, deal_no, cur, depth, from, fromn, npast, armed;
static float clock_t_, done_t;

#define RANK(c) (((c) & 63) % 13)
#define SUIT(c) (((c) & 63) / 13)
#define RED(c) (SUIT(c) == 1 || SUIT(c) == 2)
#define UP(c) ((c) & 64)

static float px(int pile) { return 70 + (pile >= T0 ? pile - T0 : pile) * 116.0f; }
static float py(int pile) { return pile >= T0 ? TABY : TOPY; }
static float fan(const Pile *p, int i) { /* where card i of a column lies */
    float y = 0, room = H - TABY - CH - 26, down = 0, up = 0;
    for (int k = 0; k + 1 < p->n; k++) UP(p->c[k]) ? up++ : down++;
    float su = 28, sd = 11;
    if (up * su + down * sd > room && up > 0) su = (room - down * sd) / up;
    for (int k = 0; k < i; k++) y += UP(p->c[k]) ? su : sd;
    return y;
}
static int passes_allowed(void) { return deal_no == 0 ? 99 : deal_no == 1 ? 3 : 2; }
static void deal(void) {
    Uint8 deck[52];
    for (int i = 0; i < 52; i++) deck[i] = (Uint8)i;
    for (int i = 51; i > 0; i--) {
        int j = (int)(rnd() % (Uint32)(i + 1));
        Uint8 t = deck[i]; deck[i] = deck[j]; deck[j] = t;
    }
    int score = s.score;
    memset(&s, 0, sizeof s);
    s.score = score;
    int k = 0;
    for (int c = 0; c < 7; c++)
        for (int i = 0; i <= c; i++) s.p[T0 + c].c[s.p[T0 + c].n++] = (Uint8)(deck[k++] | (i == c ? 64 : 0));
    while (k < 52) s.p[STOCK].c[s.p[STOCK].n++] = deck[k++];
    cur = STOCK;
    depth = 0;
    from = -1;
    npast = 0;
    armed = 0;
    clock_t_ = done_t = 0;
}
static void reset(int mode) {
    draw_n = mode == 1 ? 3 : 1;
    deal_no = 0;
    s.score = 0;
    deal();
    banner(draw_n == 3 ? "DRAW THREE" : "DRAW ONE");
}
static void remember(void) {
    if (npast == 64) { memmove(past, past + 1, sizeof past - sizeof past[0]); npast--; }
    past[npast++] = s;
}
/* May the run starting with card c go onto pile `to`? */
static bool fits(int c, int count, int to) {
    const Pile *p = &s.p[to];
    int top = p->n ? p->c[p->n - 1] : -1;
    if (to >= F0 && to < T0) return count == 1 && (top < 0 ? RANK(c) == 0 : SUIT(c) == SUIT(top) && RANK(c) == RANK(top) + 1);
    if (to >= T0) return top < 0 ? RANK(c) == 12 : UP(top) && RED(c) != RED(top) && RANK(c) == RANK(top) - 1;
    return false;
}
static void gain(int n) { s.score += n; if (s.score < 0) s.score = 0; A.score = s.score; }
static bool move(int a, int count, int b) {
    Pile *p = &s.p[a], *q = &s.p[b];
    if (a == b || count < 1 || p->n < count || !UP(p->c[p->n - count]) || !fits(p->c[p->n - count], count, b)) return false;
    remember();
    memcpy(q->c + q->n, p->c + p->n - count, (size_t)count);
    q->n = (Uint8)(q->n + count);
    p->n = (Uint8)(p->n - count);
    if (b >= F0 && b < T0) {
        gain(10);
        tone(523 + 40.0f * RANK(q->c[q->n - 1]), 523 + 40.0f * RANK(q->c[q->n - 1]), 90, WV_TRI, 0.25f, 0);
        gp_rumble_to(0, 0.3f, 90);
        burst(px(b) + CW / 2, py(b) + CH / 2, 16, 180, RGB(255, 214, 110));
    } else {
        if (a == WASTE) gain(5);
        if (a >= F0 && a < T0) gain(-15);
        tone(300, 220, 60, WV_NOISE, 0.12f, 0);
    }
    if (a >= T0 && p->n && !UP(p->c[p->n - 1])) {
        p->c[p->n - 1] |= 64;
        gain(5);
        tone(700, 900, 60, WV_SINE, 0.2f, 60);
    }
    return true;
}
static void turn(void) {
    if (s.p[STOCK].n) {
        remember();
        for (int i = 0; i < draw_n && s.p[STOCK].n; i++) s.p[WASTE].c[s.p[WASTE].n++] = (Uint8)(s.p[STOCK].c[--s.p[STOCK].n] | 64);
        tone(420, 300, 50, WV_NOISE, 0.12f, 0);
    } else if (s.p[WASTE].n && s.passes + 1 < passes_allowed()) {
        remember();
        s.passes++;
        while (s.p[WASTE].n) s.p[STOCK].c[s.p[STOCK].n++] = (Uint8)(s.p[WASTE].c[--s.p[WASTE].n] & 63);
        gain(-20);
        tone(200, 500, 160, WV_TRI, 0.15f, 0);
    } else tone(160, 140, 90, WV_SQUARE, 0.12f, 0);
}
static bool to_suit(int a) {
    if (!s.p[a].n) return false;
    for (int b = F0; b < T0; b++)
        if (move(a, 1, b)) return true;
    return false;
}
/* how many face-up cards a column shows */
static int ups(int pile) {
    int n = 0;
    while (n < s.p[pile].n && UP(s.p[pile].c[s.p[pile].n - 1 - n])) n++;
    return n;
}
static void step(float dt, const In in[2]) {
    const In *c = &in[0];
    if (done_t > 0) {
        done_t -= dt;
        if (rnd() % 3 == 0) burst(frange(100, W - 100), frange(60, H - 60), 14, 200, RGB((Uint8)(rnd() % 255), 200, 255));
        if (done_t <= 0) {
            deal_no++;
            A.level = deal_no + 1;
            deal();
            char b[48];
            snprintf(b, sizeof b, "DEAL %d: %d PASSES", deal_no + 1, passes_allowed());
            banner(b);
        }
        return;
    }
    clock_t_ += dt;
    bool moved = false;
    if (c->left) { cur = cur >= T0 ? (cur - T0 + 6) % 7 + T0 : (cur + 6) % 7; depth = 0; moved = true; }
    if (c->right) { cur = cur >= T0 ? (cur - T0 + 1) % 7 + T0 : (cur + 1) % 7; depth = 0; moved = true; }
    if (c->up) {
        if (cur >= T0 && from < 0 && depth + 1 < ups(cur)) depth++;
        else if (cur >= T0) { cur -= T0; depth = 0; }
        moved = true;
    }
    if (c->down) {
        if (cur < T0) { cur += T0; depth = 0; }
        else if (depth > 0) depth--;
        moved = true;
    }
    bool click = false;
    if (in[0].mouse_moved || in[0].mouse_hit) {
        for (int i = 0; i < PILES; i++) {
            float x = px(i), y = py(i), h = i >= T0 ? fan(&s.p[i], s.p[i].n ? s.p[i].n - 1 : 0) + CH : CH;
            if (in[0].mouse_x < x || in[0].mouse_x > x + CW || in[0].mouse_y < y || in[0].mouse_y > y + h) continue;
            cur = i;
            depth = 0;
            if (i >= T0)
                for (int k = s.p[i].n - 1; k >= 0; k--)
                    if (in[0].mouse_y >= y + fan(&s.p[i], k)) { if (UP(s.p[i].c[k]) && from < 0) depth = s.p[i].n - 1 - k; break; }
            click = in[0].mouse_hit;
        }
    }
    if (moved) { armed = 0; tone(900, 900, 20, WV_SINE, 0.08f, 0); }
    if (c->y_hit) { turn(); from = -1; }
    if (c->lb_hit && npast) { s = past[--npast]; A.score = s.score; from = -1; depth = 0; tone(300, 500, 100, WV_SINE, 0.2f, 0); }
    if (c->x_hit && cur != STOCK && cur != FINISH) { to_suit(cur); from = -1; depth = 0; }
    if (c->b_hit) from = -1;
    if (c->a_hit || click) {
        if (cur == STOCK) { turn(); from = -1; }
        else if (cur == FINISH) {
            if (armed) game_over("THE DEAL IS DONE");
            else armed = 1;
        } else if (from >= 0 && from != cur) {
            if (!move(from, fromn, cur)) tone(160, 140, 90, WV_SQUARE, 0.12f, 0);
            from = -1;
            depth = 0;
        } else if (from == cur) {
            /* a second press on the same card sends it home */
            if (fromn == 1) to_suit(cur);
            from = -1;
            depth = 0;
        } else if (s.p[cur].n && UP(s.p[cur].c[s.p[cur].n - 1])) {
            from = cur;
            fromn = cur >= T0 ? depth + 1 : 1;
            tone(600, 700, 50, WV_TRI, 0.2f, 0);
        }
    }
    int home = 0;
    for (int i = F0; i < T0; i++) home += s.p[i].n;
    if (home == 52) {
        gain(500 + (int)fmaxf(0, 600 - clock_t_) * 2);
        done_t = 3.5f;
        from = -1;
        banner("CLEARED!");
        tone(523, 523, 120, WV_TRI, 0.3f, 0);
        tone(659, 659, 120, WV_TRI, 0.3f, 130);
        tone(784, 1046, 400, WV_TRI, 0.3f, 260);
    }
}

static void suit(int k, float x, float y, float r, Col c) {
    if (k == 2) { /* diamond */
        SDL_FPoint p[4] = {{x, y - r * 1.2f}, {x + r * 0.9f, y}, {x, y + r * 1.2f}, {x - r * 0.9f, y}};
        poly(p, 4, c, 255);
    } else if (k == 1) { /* heart */
        disc(x - r * 0.48f, y - r * 0.3f, r * 0.55f, c, 255);
        disc(x + r * 0.48f, y - r * 0.3f, r * 0.55f, c, 255);
        SDL_FPoint p[3] = {{x - r, y - r * 0.12f}, {x + r, y - r * 0.12f}, {x, y + r}};
        poly(p, 3, c, 255);
    } else if (k == 0) { /* spade */
        disc(x - r * 0.46f, y + r * 0.2f, r * 0.52f, c, 255);
        disc(x + r * 0.46f, y + r * 0.2f, r * 0.52f, c, 255);
        SDL_FPoint p[3] = {{x - r * 0.95f, y + r * 0.1f}, {x, y - r * 1.1f}, {x + r * 0.95f, y + r * 0.1f}};
        poly(p, 3, c, 255);
        SDL_FPoint q[3] = {{x, y}, {x + r * 0.45f, y + r * 1.1f}, {x - r * 0.45f, y + r * 1.1f}};
        poly(q, 3, c, 255);
    } else { /* club */
        disc(x, y - r * 0.5f, r * 0.5f, c, 255);
        disc(x - r * 0.52f, y + r * 0.25f, r * 0.5f, c, 255);
        disc(x + r * 0.52f, y + r * 0.25f, r * 0.5f, c, 255);
        SDL_FPoint q[3] = {{x, y}, {x + r * 0.45f, y + r * 1.1f}, {x - r * 0.45f, y + r * 1.1f}};
        poly(q, 3, c, 255);
    }
}
static void card(int c, float x, float y) {
    rect(x + 3, y + 4, CW, CH, RGB(0, 0, 0), 60);
    if (!UP(c)) {
        rect(x, y, CW, CH, RGB(232, 226, 210), 255);
        rect(x + 5, y + 5, CW - 10, CH - 10, RGB(120, 46, 66), 255);
        for (int i = 0; i < 4; i++) frame_rect(x + 10 + i * 9, y + 10 + i * 12, CW - 20 - i * 18, CH - 20 - i * 24, RGB(232, 190, 120), 170);
        return;
    }
    rect(x, y, CW, CH, RGB(250, 246, 234), 255);
    frame_rect(x, y, CW, CH, RGB(140, 126, 110), 255);
    Col ink = RED(c) ? RGB(200, 40, 56) : RGB(32, 32, 44);
    static const char *R[13] = {"A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"};
    text(R[RANK(c)], x + 7, y + 7, 3, ink, 255);
    suit(SUIT(c), x + CW - 17, y + 17, 10, ink);
    if (RANK(c) >= 10) {
        frame_rect(x + 16, y + 40, CW - 32, CH - 54, ink, 130);
        textc(R[RANK(c)], x + CW / 2, y + 52, 4, ink, 255);
        suit(SUIT(c), x + CW / 2, y + 98, 12, ink);
    } else suit(SUIT(c), x + CW / 2, y + CH * 0.6f, RANK(c) ? 22 : 28, ink);
}
static void slot(float x, float y) {
    rect(x, y, CW, CH, RGB(0, 40, 30), 90);
    frame_rect(x, y, CW, CH, RGB(150, 214, 180), 110);
}
static void outline(float x, float y, float w, float h, Col c) {
    for (int i = 1; i <= 4; i++) frame_rect(x - i, y - i, w + 2 * i, h + 2 * i, c, 255);
}
static void draw(void) {
    backdrop(RGB(22, 92, 70), RGB(10, 48, 44));
    glow(W / 2.0f, 260, 520, RGB(90, 190, 140), 70);
    slot(px(STOCK), TOPY);
    if (s.p[STOCK].n) {
        for (int i = 0; i < 1 + s.p[STOCK].n / 12; i++) card(0, px(STOCK) - i * 2, TOPY - i * 2);
    } else ring(px(STOCK) + CW / 2, TOPY + CH / 2, 26, RGB(150, 214, 180), 200);
    slot(px(WASTE), TOPY);
    int shown = draw_n == 3 ? 3 : 1;
    if (shown > s.p[WASTE].n) shown = s.p[WASTE].n;
    for (int i = 0; i < shown; i++) card(s.p[WASTE].c[s.p[WASTE].n - shown + i], px(WASTE) + i * 17, TOPY);
    slot(px(FINISH), TOPY + 42);
    for (int i = F0; i < T0; i++) {
        slot(px(i), TOPY);
        if (s.p[i].n) card(s.p[i].c[s.p[i].n - 1], px(i), TOPY);
        else suit(i - F0, px(i) + CW / 2, TOPY + CH / 2, 22, RGB(60, 130, 104));
    }
    for (int i = T0; i < PILES; i++) {
        slot(px(i), TABY);
        for (int k = 0; k < s.p[i].n; k++) card(s.p[i].c[k], px(i), TABY + fan(&s.p[i], k));
    }
    /* the end button lies over the bottom half of its slot */
    rect(px(FINISH), TOPY + 42, CW, CH - 42, armed ? RGB(190, 60, 60) : RGB(20, 70, 56), 255);
    textc(armed ? "SURE?" : "END", px(FINISH) + CW / 2, TOPY + 90, 2.4f, RGB(230, 245, 236), 255);
    if (A.state == A_TITLE) return;
    if (from >= 0 && s.p[from].n >= fromn) {
        float y = py(from) + (from >= T0 ? fan(&s.p[from], s.p[from].n - fromn) : 0);
        float h = from >= T0 ? fan(&s.p[from], s.p[from].n - 1) - fan(&s.p[from], s.p[from].n - fromn) + CH : CH;
        outline(px(from) + (from == WASTE ? (shown - 1) * 17 : 0), y, CW, h, RGB(90, 180, 255));
    }
    float x = px(cur) + (cur == WASTE && shown ? (shown - 1) * 17 : 0), y = py(cur), h = CH;
    if (cur == FINISH) { y = TOPY + 42; h = CH - 42; }
    if (cur >= T0 && s.p[cur].n) {
        y = TABY + fan(&s.p[cur], s.p[cur].n - 1 - depth);
        h = TABY + fan(&s.p[cur], s.p[cur].n - 1) + CH - y;
    }
    outline(x, y, CW, h, RGB(255, 226, 90));
    char b[80];
    snprintf(b, sizeof b, "DEAL %d", deal_no + 1);
    text(b, 70, 14, 2, RGB(220, 240, 228), 255);
    snprintf(b, sizeof b, "SCORE %d", s.score);
    textc(b, W / 2.0f, 14, 2.4f, RGB(255, 226, 120), 255);
    snprintf(b, sizeof b, passes_allowed() > 9 ? "TIME %d:%02d" : "TIME %d:%02d   PASS %d/%d", (int)clock_t_ / 60, (int)clock_t_ % 60, s.passes + 1, passes_allowed());
    text(b, W - 70 - gp_text_w(b, 2), 14, 2, RGB(220, 240, 228), 255);
    textc(gp_prompt("SPACE PICK AND PUT   Q TO SUITS   E DRAW   SHIFT LET GO   R UNDO", "{A} PICK AND PUT   {X} TO SUITS   {Y} DRAW   {B} LET GO   LB UNDO"),
          W / 2.0f, H - 16, 1.6f, RGB(200, 230, 214), 230);
}
/* Where the bot would like to move something. */
static bool wish(int *a, int *n, int *b) {
    for (int i = T0; i < PILES + 1; i++) {
        int p = i < PILES ? i : WASTE;
        if (!s.p[p].n) continue;
        for (int t = F0; t < T0; t++)
            if (fits(s.p[p].c[s.p[p].n - 1], 1, t)) { *a = p; *n = 1; *b = t; return true; }
    }
    for (int i = T0; i < PILES; i++) {
        int u = ups(i);
        if (!u || s.p[i].n == u) continue; /* only a move that turns a card over */
        for (int t = T0; t < PILES; t++)
            if (t != i && fits(s.p[i].c[s.p[i].n - u], u, t)) { *a = i; *n = u; *b = t; return true; }
    }
    if (s.p[WASTE].n)
        for (int t = T0; t < PILES; t++)
            if (fits(s.p[WASTE].c[s.p[WASTE].n - 1], 1, t)) { *a = WASTE; *n = 1; *b = t; return true; }
    return false;
}
static void bot(In in[2]) {
    static int tick;
    if (++tick % 4 || done_t > 0) return;
    int a, n, b;
    bool have = wish(&a, &n, &b);
    int goal = !have ? STOCK : from < 0 ? a : b;
    if (from >= 0 && (!have || from != a)) { in[0].b = true; return; }
    int want = from < 0 && have ? n - 1 : 0;
    if (cur != goal) {
        if ((cur >= T0) != (goal >= T0)) { if (cur >= T0) in[0].my = -1; else in[0].my = 1; }
        else in[0].mx = goal % 7 > cur % 7 ? 1.0f : -1.0f;
    } else if (depth < want) in[0].my = -1;
    else in[0].a = true;
}
static int check(void) {
    int fails = 0;
    A.headless = true;
    a_start(1);
    int total = 0, seen[52] = {0};
    for (int i = 0; i < PILES; i++)
        for (int k = 0; k < s.p[i].n; k++) { total++; seen[s.p[i].c[k] & 63]++; }
    for (int i = 0; i < 52; i++) fails += seen[i] != 1;
    if (total != 52 || fails) { printf("check: the deal is not one pack\n"); fails++; }
    memset(s.p, 0, sizeof s.p);
    s.p[T0].n = 1; s.p[T0].c[0] = 12 | 64;                 /* K of spades */
    s.p[T0 + 1].n = 2; s.p[T0 + 1].c[0] = 5; s.p[T0 + 1].c[1] = (13 + 11) | 64; /* Q of hearts */
    if (move(T0 + 1, 1, F0) || !move(T0 + 1, 1, T0) || !UP(s.p[T0 + 1].c[0])) { printf("check: a red queen on a black king\n"); fails++; }
    s = past[--npast];
    if (s.p[T0 + 1].n != 2 || UP(s.p[T0 + 1].c[0])) { printf("check: undo\n"); fails++; }
    memset(s.p, 0, sizeof s.p);
    for (int k = 0; k < 4; k++)
        for (int r = 0; r < 13; r++) s.p[F0 + k].c[s.p[F0 + k].n++] = (Uint8)((k * 13 + r) | 64);
    In none[2] = {0};
    step(1.0f / 60, none);
    if (done_t <= 0 || s.score < 500) { printf("check: a full house does not win\n"); fails++; }
    for (int i = 0; i < 300; i++) step(1.0f / 60, none);
    if (deal_no != 1 || passes_allowed() != 3) { printf("check: no next deal\n"); fails++; }
    return fails;
}
static void where(float xy[4]) { xy[0] = (float)cur; xy[1] = (float)npast; xy[2] = (float)s.p[STOCK].n; }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "quiet-deal", .title = "QUIET DEAL", .tagline = "PATIENCE, ONE SUIT AT A TIME",
        .help_keys = "ARROWS/MOUSE CHOOSE   SPACE PICK   Q TO SUITS   E DRAW   R UNDO",
        .help_pad = "STICK CHOOSES   {A} PICK   {X} TO SUITS   {Y} DRAW   LB UNDO",
        .modes = {"DRAW ONE", "DRAW THREE"}, .accent = {120, 220, 170}, .tune = 5, .banner_y = 14, .cover_at = 20,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    return arcade_main(argc, argv, &g);
}
