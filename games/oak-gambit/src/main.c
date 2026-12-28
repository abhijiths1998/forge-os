/* Oak Gambit: chess against the machine or a friend. All the rules (castling,
 * en passant, promotion, repetition and the fifty-move rule). The ladder gets
 * stronger with every game you do not lose. */
#include "../../common/arcade.h"

/* ------------------------------------------------------------------ rules */
enum { EMPTY, PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING };
#define BLACK 8
#define TYPE(p) ((p) & 7)
#define SIDE(p) (((p) & BLACK) >> 3)
#define ON(f, r) ((unsigned)(f) < 8 && (unsigned)(r) < 8)
typedef struct {
    Uint8 sq[64];
    Uint8 side, castle; /* castle bits: WK WQ BK BQ */
    int8_t ep;          /* the square a pawn skipped, or -1 */
    Uint8 half;
} Pos;
typedef struct { Uint8 from, to, promo, flag; } Move; /* flag 1: en passant, 2: castle */

static void add(Move *m, int *n, int from, int to, int promo, int flag) { m[(*n)++] = (Move){(Uint8)from, (Uint8)to, (Uint8)promo, (Uint8)flag}; }
static const int KN[8][2] = {{1, 2}, {2, 1}, {2, -1}, {1, -2}, {-1, -2}, {-2, -1}, {-2, 1}, {-1, 2}};
static const int DIR[8][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}};

static bool attacked(const Pos *p, int s, int by) {
    int f = s & 7, r = s >> 3, pr = r + (by ? 1 : -1); /* where such a pawn stands */
    for (int d = -1; d <= 1; d += 2)
        if (ON(f + d, pr) && p->sq[pr * 8 + f + d] == (PAWN | by << 3)) return true;
    for (int i = 0; i < 8; i++) {
        int x = f + KN[i][0], y = r + KN[i][1];
        if (ON(x, y) && p->sq[y * 8 + x] == (KNIGHT | by << 3)) return true;
        x = f + DIR[i][0]; y = r + DIR[i][1];
        if (ON(x, y) && p->sq[y * 8 + x] == (KING | by << 3)) return true;
        for (; ON(x, y); x += DIR[i][0], y += DIR[i][1]) {
            int q = p->sq[y * 8 + x];
            if (!q) continue;
            if (SIDE(q) == by && (TYPE(q) == QUEEN || TYPE(q) == (i < 4 ? ROOK : BISHOP))) return true;
            break;
        }
    }
    return false;
}
static int king_of(const Pos *p, int side) {
    for (int i = 0; i < 64; i++)
        if (p->sq[i] == (KING | side << 3)) return i;
    return 0;
}
static bool in_check(const Pos *p, int side) { return attacked(p, king_of(p, side), !side); }

static void pawn_to(Move *m, int *n, int from, int to, int flag) {
    if (to >> 3 == 0 || to >> 3 == 7)
        for (int k = QUEEN; k >= KNIGHT; k--) add(m, n, from, to, k, flag);
    else add(m, n, from, to, 0, flag);
}
static int pseudo(const Pos *p, Move *m) {
    int n = 0, us = p->side;
    for (int s = 0; s < 64; s++) {
        int q = p->sq[s], t = TYPE(q), f = s & 7, r = s >> 3;
        if (!q || SIDE(q) != us) continue;
        if (t == PAWN) {
            int d = us ? -1 : 1, y = r + d;
            if (ON(f, y) && !p->sq[y * 8 + f]) {
                pawn_to(m, &n, s, y * 8 + f, 0);
                if (r == (us ? 6 : 1) && !p->sq[(y + d) * 8 + f]) add(m, &n, s, (y + d) * 8 + f, 0, 0);
            }
            for (int dx = -1; dx <= 1; dx += 2) {
                if (!ON(f + dx, y)) continue;
                int to = y * 8 + f + dx;
                if (p->sq[to] && SIDE(p->sq[to]) != us) pawn_to(m, &n, s, to, 0);
                else if (to == p->ep) add(m, &n, s, to, 0, 1);
            }
        } else if (t == KNIGHT || t == KING) {
            for (int i = 0; i < 8; i++) {
                int x = f + (t == KNIGHT ? KN[i][0] : DIR[i][0]), y = r + (t == KNIGHT ? KN[i][1] : DIR[i][1]);
                if (ON(x, y) && (!p->sq[y * 8 + x] || SIDE(p->sq[y * 8 + x]) != us)) add(m, &n, s, y * 8 + x, 0, 0);
            }
            if (t == KING && s == (us ? 60 : 4) && !attacked(p, s, !us)) {
                int rook = ROOK | us << 3;
                if ((p->castle & (1 << us * 2)) && !p->sq[s + 1] && !p->sq[s + 2] && p->sq[s + 3] == rook && !attacked(p, s + 1, !us)) add(m, &n, s, s + 2, 0, 2);
                if ((p->castle & (2 << us * 2)) && !p->sq[s - 1] && !p->sq[s - 2] && !p->sq[s - 3] && p->sq[s - 4] == rook && !attacked(p, s - 1, !us)) add(m, &n, s, s - 2, 0, 2);
            }
        } else {
            for (int i = t == BISHOP ? 4 : 0; i < (t == ROOK ? 4 : 8); i++)
                for (int x = f + DIR[i][0], y = r + DIR[i][1]; ON(x, y); x += DIR[i][0], y += DIR[i][1]) {
                    int c = p->sq[y * 8 + x];
                    if (!c || SIDE(c) != us) add(m, &n, s, y * 8 + x, 0, 0);
                    if (c) break;
                }
        }
    }
    return n;
}
static void apply(Pos *p, Move m) {
    int q = p->sq[m.from], us = p->side;
    p->half = !p->sq[m.to] && TYPE(q) != PAWN ? (Uint8)(p->half + 1) : 0;
    p->sq[m.to] = m.promo ? (Uint8)(m.promo | us << 3) : (Uint8)q;
    p->sq[m.from] = 0;
    if (m.flag == 1) p->sq[m.to + (us ? 8 : -8)] = 0;
    if (m.flag == 2) {
        int a = m.to > m.from ? m.from + 3 : m.from - 4, b = m.to > m.from ? m.from + 1 : m.from - 1;
        p->sq[b] = p->sq[a];
        p->sq[a] = 0;
    }
    p->ep = TYPE(q) == PAWN && abs(m.to - m.from) == 16 ? (int8_t)((m.from + m.to) / 2) : -1;
    static const int corner[4] = {7, 0, 63, 56};
    for (int i = 0; i < 4; i++)
        if (m.from == corner[i] || m.to == corner[i]) p->castle &= (Uint8)~(1 << i);
    if (TYPE(q) == KING) p->castle &= (Uint8)~(3 << us * 2);
    p->side = !us;
}
static int legal(const Pos *p, Move *out) {
    Move m[256];
    int n = pseudo(p, m), k = 0;
    for (int i = 0; i < n; i++) {
        Pos c = *p;
        apply(&c, m[i]);
        if (!in_check(&c, p->side)) out[k++] = m[i];
    }
    return k;
}
static long perft(const Pos *p, int d) {
    Move m[256];
    int n = legal(p, m);
    if (d == 1) return n;
    long sum = 0;
    for (int i = 0; i < n; i++) {
        Pos c = *p;
        apply(&c, m[i]);
        sum += perft(&c, d - 1);
    }
    return sum;
}
static void fen(Pos *p, const char *s) {
    memset(p, 0, sizeof *p);
    p->ep = -1;
    int f = 0, r = 7;
    for (; *s && *s != ' '; s++) {
        if (*s == '/') { r--; f = 0; }
        else if (*s >= '1' && *s <= '8') f += *s - '0';
        else {
            const char *at = strchr("PNBRQKpnbrqk", *s);
            if (at) { int i = (int)(at - "PNBRQKpnbrqk"); p->sq[r * 8 + f++] = (Uint8)(i % 6 + 1 + (i >= 6 ? BLACK : 0)); }
        }
    }
    if (*s) s++;
    p->side = *s == 'b';
    if (*s) s += 2;
    for (; *s && *s != ' '; s++) p->castle |= *s == 'K' ? 1 : *s == 'Q' ? 2 : *s == 'k' ? 4 : *s == 'q' ? 8 : 0;
    if (*s && s[1] >= 'a' && s[1] <= 'h') p->ep = (int8_t)((s[2] - '1') * 8 + s[1] - 'a');
}
#define START "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -"

/* ------------------------------------------------------------------ the machine */
static const int VAL[7] = {0, 100, 315, 330, 500, 900, 0};
static int evaluate(const Pos *p) {
    int score = 0, material = 0;
    for (int i = 0; i < 64; i++)
        if (TYPE(p->sq[i]) > PAWN && TYPE(p->sq[i]) < KING) material += VAL[TYPE(p->sq[i])];
    bool endgame = material < 2600;
    for (int i = 0; i < 64; i++) {
        int q = p->sq[i], t = TYPE(q);
        if (!q) continue;
        int f = i & 7, r = SIDE(q) ? 7 - (i >> 3) : i >> 3;
        int centre = 6 - (abs(2 * f - 7) + abs(2 * r - 7)) / 2;
        int v = VAL[t];
        if (t == PAWN) v += r * r * (endgame ? 4 : 1) + (f >= 3 && f <= 4 && r >= 3 ? 18 : 0);
        else if (t == KNIGHT || t == BISHOP) v += centre * 7 - (r == 0 ? 18 : 0);
        else if (t == ROOK) v += r == 6 ? 20 : f >= 2 && f <= 5 ? 6 : 0;
        else if (t == QUEEN) v += centre * 2;
        else v += endgame ? centre * 9 : (r == 0 ? 20 : -r * 12) + (f <= 2 || f >= 6 ? 22 : 0);
        score += SIDE(q) ? -v : v;
    }
    return p->side ? -score : score;
}
static long nodes, node_cap;
static int order_key(const Pos *p, Move m) { return p->sq[m.to] ? 10 * VAL[TYPE(p->sq[m.to])] - VAL[TYPE(p->sq[m.from])] + 10000 : m.promo ? 9000 : 0; }
static void order(const Pos *p, Move *m, int n) {
    for (int i = 1; i < n; i++) {
        Move x = m[i];
        int k = order_key(p, x), j = i - 1;
        for (; j >= 0 && order_key(p, m[j]) < k; j--) m[j + 1] = m[j];
        m[j + 1] = x;
    }
}
static int search(const Pos *p, int depth, int a, int b) {
    nodes++;
    bool quiesce = depth <= 0;
    if (quiesce) {
        int e = evaluate(p);
        if (e >= b || depth < -5) return e;
        if (e > a) a = e;
    }
    Move m[256];
    int n = pseudo(p, m), moved = 0;
    order(p, m, n);
    for (int i = 0; i < n; i++) {
        if (quiesce && !p->sq[m[i].to] && !m[i].promo) continue;
        Pos c = *p;
        apply(&c, m[i]);
        if (in_check(&c, p->side)) continue;
        moved++;
        int v = -search(&c, depth - 1, -b, -a);
        if (v >= b) return v;
        if (v > a) a = v;
    }
    if (!quiesce && !moved) return in_check(p, p->side) ? -30000 - depth : 0;
    return a;
}
/* Deepens until the depth asked or the node budget; `loose` adds chance, which
 * is what makes the first rungs beatable. */
static Move think(const Pos *p, int depth, long cap, int loose, Uint32 seed) {
    Move m[256], best;
    int n = legal(p, m);
    order(p, m, n);
    best = m[0];
    nodes = 0;
    node_cap = cap;
    for (int d = 1; d <= depth && nodes < node_cap; d++) {
        int top = -100000, i;
        Move pick = m[0];
        Uint32 s = seed;
        for (i = 0; i < n; i++) {
            Pos c = *p;
            apply(&c, m[i]);
            int v = -search(&c, d - 1, -100000, loose ? 100000 : -top);
            s = s * 1103515245u + 12345;
            if (loose) v += (int)((s >> 16) % (Uint32)(loose * 2 + 1)) - loose;
            if (v > top) { top = v; pick = m[i]; }
            if (d > 2 && nodes >= node_cap) break;
        }
        best = pick;
        /* the best first next time */
        for (i = 0; i < n; i++)
            if (m[i].from == pick.from && m[i].to == pick.to && m[i].promo == pick.promo) {
                memmove(m + 1, m, sizeof(Move) * (size_t)i);
                m[0] = pick;
                break;
            }
    }
    return best;
}

/* ------------------------------------------------------------------ the game */
#define SQ 66.0f
#define BX 72.0f
#define BY 50.0f
static Pos pos, history[600];
static Uint64 seen[600];
static int plies, game_mode, rung, cursor, picked, promo_pick, nlegal, taken[2][16], ntaken[2], ntaken_at[600][2];
static Move moves[256], last_move;
static float over_t, move_t, think_t;
static char verdict[48];
static SDL_Thread *worker;
static SDL_atomic_t done;
static struct { Pos p; int depth, loose; long cap; Uint32 seed; Move out; } job;

static int work(void *u) {
    (void)u;
    job.out = think(&job.p, job.depth, job.cap, job.loose, job.seed);
    SDL_AtomicSet(&done, 1);
    return 0;
}
static void stop_worker(void) {
    if (worker) SDL_WaitThread(worker, NULL);
    worker = NULL;
    SDL_AtomicSet(&done, 0);
}
static Uint64 key_of(const Pos *p) {
    Uint64 h = 1469598103934665603ull;
    for (int i = 0; i < 64; i++) h = (h ^ p->sq[i]) * 1099511628211ull;
    return ((h ^ p->side) * 1099511628211ull ^ p->castle) * 1099511628211ull ^ (Uint64)(p->ep + 1);
}
static void new_board(void) {
    stop_worker();
    fen(&pos, START);
    plies = 0;
    seen[0] = key_of(&pos);
    cursor = 12;
    picked = -1;
    promo_pick = -1;
    over_t = move_t = think_t = 0;
    verdict[0] = 0;
    ntaken[0] = ntaken[1] = 0;
    last_move = (Move){0, 0, 0, 0};
    nlegal = legal(&pos, moves);
}
static void reset(int mode) {
    game_mode = mode;
    rung = mode == 1 ? 5 : 1;
    A.level = rung;
    new_board();
    if (mode != 2) banner(mode ? "THE MASTER" : "RUNG 1 OF 5");
}
static bool two(void) { return game_mode == 2; }
static void finish(void) {
    Uint64 k = key_of(&pos);
    int same = 0;
    for (int i = 0; i <= plies; i++) same += seen[i] == k;
    bool mate = !nlegal && in_check(&pos, pos.side);
    if (mate) snprintf(verdict, sizeof verdict, "CHECKMATE");
    else if (!nlegal) snprintf(verdict, sizeof verdict, "STALEMATE");
    else if (pos.half >= 100) snprintf(verdict, sizeof verdict, "DRAW: FIFTY MOVES");
    else if (same >= 3) snprintf(verdict, sizeof verdict, "DRAW: REPEATED");
    else {
        int heavy = 0, light = 0;
        for (int i = 0; i < 64; i++) {
            int t = TYPE(pos.sq[i]);
            heavy += t == PAWN || t == ROOK || t == QUEEN;
            light += t == KNIGHT || t == BISHOP;
        }
        if (heavy || light > 1) return;
        snprintf(verdict, sizeof verdict, "DRAW: TOO LITTLE LEFT");
    }
    over_t = 2.6f;
    picked = -1;
    if (two()) {
        if (mate) {
            snprintf(A.who, sizeof A.who, pos.side ? "P1" : "P2");
            A.score = 1000 - (plies > 600 ? 600 : plies);
        }
    } else if (mate && pos.side == 1) {
        A.score += 1000 * rung + (plies < 120 ? (120 - plies) * 5 : 0);
        tone(523, 1046, 400, WV_TRI, 0.3f, 0);
    } else if (!mate) A.score += 250 * rung;
}
static void play(Move m) {
    if (plies >= 598) { snprintf(verdict, sizeof verdict, "DRAW: TOO LONG"); over_t = 2; return; }
    history[plies] = pos;
    ntaken_at[plies][0] = ntaken[0];
    ntaken_at[plies][1] = ntaken[1];
    int gone = m.flag == 1 ? (PAWN | !pos.side << 3) : pos.sq[m.to];
    if (gone && ntaken[pos.side] < 16) taken[pos.side][ntaken[pos.side]++] = gone;
    apply(&pos, m);
    seen[++plies] = key_of(&pos);
    last_move = m;
    move_t = 0.22f;
    nlegal = legal(&pos, moves);
    if (gone) {
        tone(220, 90, 130, WV_NOISE, 0.25f, 0);
        for (int p = 0; p < 2; p++) gp_rumble_to(p, 0.4f, 120);
    } else tone(520, 380, 60, WV_TRI, 0.3f, 0);
    if (nlegal && in_check(&pos, pos.side)) {
        tone(880, 1320, 160, WV_SQUARE, 0.12f, 60);
        banner("CHECK");
    }
    finish();
}
static void undo(void) {
    stop_worker();
    int back = two() || pos.side ? 1 : 2;
    if (plies < back || over_t > 0) return;
    plies -= back;
    pos = history[plies];
    ntaken[0] = ntaken_at[plies][0];
    ntaken[1] = ntaken_at[plies][1];
    last_move = (Move){0, 0, 0, 0};
    picked = -1;
    think_t = 0;
    nlegal = legal(&pos, moves);
    tone(300, 500, 100, WV_SINE, 0.2f, 0);
}
static void step(float dt, const In in[2]) {
    if (move_t > 0) move_t -= dt;
    if (over_t > 0) {
        over_t -= dt;
        if (over_t > 0) return;
        bool mate = !nlegal && in_check(&pos, pos.side), lost = mate && pos.side == 0 && !two();
        if (two()) game_over(mate ? (pos.side ? "WHITE WINS" : "BLACK WINS") : "A DRAW");
        else if (lost) game_over("CHECKMATED");
        else if (game_mode == 1 || rung >= 5) game_over(mate ? "YOU WIN" : "A DRAW");
        else {
            A.level = ++rung;
            new_board();
            char b[32];
            snprintf(b, sizeof b, "RUNG %d OF 5", rung);
            banner(b);
        }
        return;
    }
    if (!two() && pos.side == 1) {
        think_t += dt;
        if (!worker && !SDL_AtomicGet(&done)) {
            static const int depth[6] = {0, 1, 2, 3, 4, 6}, loose[6] = {0, 90, 45, 18, 6, 0};
            static const long cap[6] = {0, 3000, 30000, 200000, 700000, 2500000};
            job.p = pos;
            job.depth = A.headless && depth[rung] > 2 ? 2 : depth[rung];
            job.loose = loose[rung];
            job.cap = A.headless ? 3000 : cap[rung];
            job.seed = rnd();
            if (A.headless || !(worker = SDL_CreateThread(work, "think", NULL))) work(NULL);
        }
        if (SDL_AtomicGet(&done) && (think_t > 0.5f || A.headless)) {
            stop_worker();
            think_t = 0;
            play(job.out);
        }
        /* a move can still be taken back while the machine thinks */
        if (in[0].y_hit) undo();
        return;
    }
    /* one pad can pass back and forth; with two, each has its own side */
    In c = in[two() && gp_count() > 1 ? pos.side : 0];
    if (two() && gp_count() < 2) {
        c.up |= in[1].up; c.down |= in[1].down; c.left |= in[1].left; c.right |= in[1].right;
        c.a_hit |= in[1].a_hit; c.b_hit |= in[1].b_hit; c.y_hit |= in[1].y_hit;
    }
    int flip = two() && pos.side && gp_count() < 2 ? -1 : 1;
    if (promo_pick >= 0) {
        if (c.left) promo_pick = (promo_pick + 3) % 4;
        if (c.right) promo_pick = (promo_pick + 1) % 4;
        if (c.b_hit) { promo_pick = -1; return; }
        if (!c.a_hit && !in[0].mouse_hit) return;
        for (int i = 0; i < nlegal; i++)
            if (moves[i].from == picked && moves[i].to == cursor && moves[i].promo == QUEEN - promo_pick) {
                promo_pick = -1;
                picked = -1;
                play(moves[i]);
                return;
            }
        return;
    }
    int f = cursor & 7, r = cursor >> 3;
    if (c.left) f = (f + 8 - flip) % 8;
    if (c.right) f = (f + 8 + flip) % 8;
    if (c.up) r = (r + 8 + flip) % 8;
    if (c.down) r = (r + 8 - flip) % 8;
    if (r * 8 + f != cursor) { cursor = r * 8 + f; tone(900, 900, 25, WV_SINE, 0.1f, 0); }
    bool click = false;
    if (in[0].mouse_moved || in[0].mouse_hit) {
        int mf = (int)floorf((in[0].mouse_x - BX) / SQ), mr = 7 - (int)floorf((in[0].mouse_y - BY) / SQ);
        if (ON(mf, mr)) {
            if (flip < 0) { mf = 7 - mf; mr = 7 - mr; }
            cursor = mr * 8 + mf;
            click = in[0].mouse_hit;
        }
    }
    if (c.y_hit) { undo(); return; }
    if (c.b_hit) picked = -1;
    if (c.a_hit || click) {
        int q = pos.sq[cursor];
        if (q && SIDE(q) == pos.side) {
            picked = picked == cursor ? -1 : cursor;
            tone(600, 700, 50, WV_TRI, 0.2f, 0);
            return;
        }
        for (int i = 0; i < nlegal; i++)
            if (moves[i].from == picked && moves[i].to == cursor) {
                if (moves[i].promo) { promo_pick = 0; return; }
                picked = -1;
                play(moves[i]);
                return;
            }
        tone(160, 140, 90, WV_SQUARE, 0.12f, 0);
    }
}

/* ------------------------------------------------------------------ drawing */
static void shape(const SDL_FPoint *v, int n, float x, float y, float s, Col body, Col rim) {
    SDL_FPoint p[8];
    for (int i = 0; i < n; i++) p[i] = (SDL_FPoint){x + v[i].x * s, y + v[i].y * s};
    poly(p, n, body, 255);
    for (int i = 0; i < n; i++) line(p[i].x, p[i].y, p[(i + 1) % n].x, p[(i + 1) % n].y, rim, 255);
}
#define SHAPE(...) do { const SDL_FPoint v[] = {__VA_ARGS__}; shape(v, (int)(sizeof v / sizeof *v), x, y, s, body, rim); } while (0)
static void piece(int q, float x, float y, float s) {
    Col body = SIDE(q) ? RGB(58, 40, 44) : RGB(246, 232, 206), rim = SIDE(q) ? RGB(214, 172, 132) : RGB(70, 48, 40);
    disc(x, y + 25 * s, 21 * s, RGB(0, 0, 0), 50);
    switch (TYPE(q)) {
    case PAWN:
        SHAPE({-11, 17}, {-5, -2}, {5, -2}, {11, 17});
        disc(x, y - 9 * s, 10 * s, rim, 255);
        disc(x, y - 9 * s, 8.5f * s, body, 255);
        break;
    case ROOK:
        SHAPE({-13, 17}, {-10, -10}, {10, -10}, {13, 17});
        for (int i = -1; i <= 1; i++) SHAPE({i * 11 - 4, -10}, {i * 11 - 4, -21}, {i * 11 + 4, -21}, {i * 11 + 4, -10});
        break;
    case KNIGHT:
        SHAPE({-11, 17}, {-9, 2}, {3, -6}, {13, 17});
        SHAPE({-9, 3}, {-3, -16}, {3, -22}, {5, -14});
        SHAPE({-3, -15}, {8, -12}, {17, 2}, {11, 7}, {-2, -1});
        disc(x + 4 * s, y - 8 * s, 2 * s, rim, 255);
        break;
    case BISHOP:
        SHAPE({-12, 17}, {-5, 4}, {5, 4}, {12, 17});
        SHAPE({0, -20}, {10, -6}, {6, 6}, {-6, 6}, {-10, -6});
        disc(x, y - 22 * s, 3.5f * s, rim, 255);
        line(x - 3 * s, y - 2 * s, x + 5 * s, y - 12 * s, rim, 255);
        break;
    case QUEEN:
        SHAPE({-13, 17}, {-9, 0}, {9, 0}, {13, 17});
        for (int i = -2; i <= 2; i++) {
            SHAPE({i * 4 - 4, 0}, {i * 8, -17 + abs(i) * 2}, {i * 4 + 4, 0});
            disc(x + i * 8 * s, y + (-18 + abs(i) * 2) * s, 3.3f * s, rim, 255);
        }
        break;
    case KING:
        SHAPE({-13, 17}, {-10, -4}, {0, -9}, {10, -4}, {13, 17});
        rect(x - 3 * s, y - 24 * s, 6 * s, 17 * s, rim, 255);
        rect(x - 9 * s, y - 20 * s, 18 * s, 6 * s, rim, 255);
        break;
    default: break;
    }
    rect(x - 16 * s, y + 17 * s, 32 * s, 7 * s, body, 255);
    frame_rect(x - 16 * s, y + 17 * s, 32 * s, 7 * s, rim, 255);
}
static void square_at(int s, int flip, float *x, float *y) {
    int f = s & 7, r = s >> 3;
    if (flip < 0) { f = 7 - f; r = 7 - r; }
    *x = BX + f * SQ;
    *y = BY + (7 - r) * SQ;
}
static void draw(void) {
    backdrop(RGB(26, 20, 24), RGB(48, 30, 28));
    glow(BX + 4 * SQ, BY + 4 * SQ, 520, RGB(150, 100, 60), 70);
    rect(BX - 16, BY - 16, SQ * 8 + 32, SQ * 8 + 32, RGB(84, 52, 36), 255);
    frame_rect(BX - 16, BY - 16, SQ * 8 + 32, SQ * 8 + 32, RGB(214, 162, 100), 255);
    int flip = two() && pos.side && gp_count() < 2 ? -1 : 1;
    bool checked = in_check(&pos, pos.side);
    for (int s = 0; s < 64; s++) {
        float x, y;
        square_at(s, flip, &x, &y);
        rect(x, y, SQ, SQ, ((s & 7) + (s >> 3)) % 2 ? RGB(216, 188, 148) : RGB(148, 104, 76), 255);
        if (last_move.from != last_move.to && (s == last_move.from || s == last_move.to)) rect(x, y, SQ, SQ, RGB(255, 214, 80), 80);
        if (s == picked) rect(x, y, SQ, SQ, RGB(110, 190, 255), 150);
        if (checked && pos.sq[s] == (KING | pos.side << 3)) glow(x + SQ / 2, y + SQ / 2, SQ * 0.8f, RGB(255, 60, 40), 255);
    }
    for (int i = 0; i < 8; i++) {
        char b[2] = {(char)('A' + (flip < 0 ? 7 - i : i)), 0};
        textc(b, BX + i * SQ + SQ / 2, BY + 8 * SQ + 3, 1.6f, RGB(240, 214, 170), 255);
        b[0] = (char)('1' + (flip < 0 ? 7 - i : i));
        textc(b, BX - 9, BY + (7 - i) * SQ + SQ / 2 - 6, 1.6f, RGB(240, 214, 170), 255);
    }
    for (int s = 0; s < 64; s++) {
        if (!pos.sq[s]) continue;
        float x, y;
        square_at(s, flip, &x, &y);
        if (move_t > 0 && plies && s == last_move.to) {
            float fx, fy, k = move_t / 0.22f;
            square_at(last_move.from, flip, &fx, &fy);
            x += (fx - x) * k;
            y += (fy - y) * k;
        }
        piece(pos.sq[s], x + SQ / 2, y + SQ / 2 - (s == picked ? 5 : 0), 1);
    }
    if (A.state == A_TITLE) return;
    for (int i = 0; i < nlegal && picked >= 0; i++)
        if (moves[i].from == picked) {
            float x, y;
            square_at(moves[i].to, flip, &x, &y);
            if (pos.sq[moves[i].to]) {
                ring(x + SQ / 2, y + SQ / 2, SQ / 2 - 3, RGB(40, 120, 220), 255);
                ring(x + SQ / 2, y + SQ / 2, SQ / 2 - 5, RGB(40, 120, 220), 255);
            } else disc(x + SQ / 2, y + SQ / 2, 9, RGB(40, 110, 200), 180);
        }
    float x, y;
    square_at(cursor, flip, &x, &y);
    for (int i = 0; i < 4; i++) frame_rect(x + i, y + i, SQ - 2 * i, SQ - 2 * i, RGB(255, 255, 255), 255);
    Col cream = RGB(246, 232, 206), tan = RGB(214, 162, 100);
    text(two() ? "TWO PLAYERS" : game_mode ? "THE MASTER" : "THE LADDER", 640, 56, 2.6f, tan, 255);
    char b[48];
    if (!two() && !game_mode) { snprintf(b, sizeof b, "RUNG %d OF 5", rung); text(b, 640, 84, 2, cream, 200); }
    text(pos.side ? "BLACK TO MOVE" : "WHITE TO MOVE", 640, 118, 2.4f, cream, 255);
    if (!two() && pos.side && over_t <= 0) {
        text("THINKING", 640, 146, 2, tan, 255);
        for (int i = 0; i < 3; i++) disc(752 + i * 14, 153, 4, tan, (int)(120 + 120 * sinf(A.t * 6 - i)));
    }
    for (int side = 0; side < 2; side++) {
        text(side ? "BLACK HAS TAKEN" : "WHITE HAS TAKEN", 640, side ? 196 : 300, 1.8f, cream, 150);
        for (int i = 0; i < ntaken[side]; i++) piece(taken[side][i], 656 + (i % 8) * 34, (side ? 232 : 336) + (i / 8) * 36, 0.55f);
    }
    if (!two()) { snprintf(b, sizeof b, "SCORE %d", A.score); text(b, 640, 420, 2.4f, cream, 255); }
    text(gp_prompt("SPACE PICK AND PUT", "{A} PICK AND PUT"), 640, 484, 1.8f, cream, 190);
    text(gp_prompt("SHIFT LET GO", "{B} LET GO"), 640, 508, 1.8f, cream, 190);
    text(gp_prompt("E TAKE BACK", "{Y} TAKE BACK"), 640, 532, 1.8f, cream, 190);
    if (promo_pick >= 0) {
        rect(BX + SQ, BY + SQ * 3, SQ * 6, SQ * 2, RGB(20, 14, 16), 240);
        textc("PROMOTE TO", BX + 4 * SQ, BY + SQ * 3 + 8, 2, cream, 255);
        for (int i = 0; i < 4; i++) {
            float px = BX + SQ * 2 + i * SQ * 1.33f;
            if (i == promo_pick) rect(px - 32, BY + SQ * 3 + 36, 64, 78, RGB(110, 190, 255), 140);
            piece((QUEEN - i) | pos.side << 3, px, BY + SQ * 4 + 6, 1);
        }
    }
    if (over_t > 0) {
        rect(BX, BY + SQ * 3.4f, SQ * 8, SQ * 1.2f, RGB(20, 14, 16), 225);
        textc(verdict, BX + 4 * SQ, BY + SQ * 3.4f + 24, 3.6f, cream, 255);
    }
}
/* The bot plays White with a little search of its own. */
static void bot(In in[2]) {
    static int tick, want_from = -1, want_to;
    if (++tick % 6 || over_t > 0 || (!two() && pos.side)) return;
    if (promo_pick >= 0) { in[0].a = true; return; }
    bool ok = false;
    for (int i = 0; i < nlegal; i++) ok = ok || (moves[i].from == want_from && moves[i].to == want_to);
    if (!ok) {
        Move m = think(&pos, 2, 20000, 30, rnd());
        want_from = m.from;
        want_to = m.to;
    }
    int goal = picked == want_from ? want_to : want_from, flip = two() && pos.side && gp_count() < 2 ? -1 : 1;
    int df = (goal & 7) - (cursor & 7), dr = (goal >> 3) - (cursor >> 3);
    if (df) in[0].mx = df * flip > 0 ? 1.0f : -1.0f;
    else if (dr) in[0].my = dr * flip > 0 ? -1.0f : 1.0f;
    else {
        in[0].a = true;
        if (goal == want_to) want_from = -1;
    }
}
static int check(void) {
    int fails = 0;
    Pos p;
    fen(&p, START);
    if (perft(&p, 4) != 197281) { printf("check: perft of the start is %ld\n", perft(&p, 4)); fails++; }
    fen(&p, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -");
    if (perft(&p, 3) != 97862) { printf("check: castling position is %ld\n", perft(&p, 3)); fails++; }
    fen(&p, "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - -");
    if (perft(&p, 4) != 43238) { printf("check: en passant position is %ld\n", perft(&p, 4)); fails++; }
    fen(&p, "6k1/5ppp/8/8/8/8/8/R5K1 w - -");
    Move m = think(&p, 3, 100000, 0, 1);
    if (m.from != 0 || m.to != 56) { printf("check: misses mate in one\n"); fails++; }
    A.headless = true;
    a_start(0);
    fen(&pos, "6k1/5ppp/8/8/8/8/8/R5K1 w - -");
    nlegal = legal(&pos, moves);
    play(m);
    if (strcmp(verdict, "CHECKMATE") || A.score < 1000) { printf("check: mate does not score\n"); fails++; }
    In none[2] = {0};
    for (int i = 0; i < 200; i++) step(1.0f / 60, none);
    if (rung != 2 || pos.sq[4] != KING) { printf("check: the ladder does not climb\n"); fails++; }
    play(moves[0]);
    for (int i = 0; i < 5 && pos.side; i++) step(1.0f / 60, none);
    int before = plies;
    undo();
    if (before != 2 || plies != 0) { printf("check: take back (%d, %d)\n", before, plies); fails++; }
    return fails;
}
static void where(float xy[4]) { xy[0] = (float)cursor; xy[1] = (float)plies; xy[2] = (float)picked; }
int main(int argc, char **argv) {
    static const Arcade g = {
        .id = "oak-gambit", .title = "OAK GAMBIT", .tagline = "CHESS, FIVE RUNGS UP",
        .help_keys = "ARROWS/MOUSE CHOOSE   SPACE PICK   SHIFT LET GO   E TAKE BACK",
        .help_pad = "STICK CHOOSES   {A} PICK   {B} LET GO   {Y} TAKE BACK",
        .modes = {"THE LADDER", "THE MASTER", "2 PLAYERS"}, .accent = {214, 162, 100}, .tune = 21, .banner_y = 14, .cover_at = 9,
        .reset = reset, .step = step, .draw = draw, .bot = bot, .check = check, .where = where};
    int r = arcade_main(argc, argv, &g);
    stop_worker();
    return r;
}
