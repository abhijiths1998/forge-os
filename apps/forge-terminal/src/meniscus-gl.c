#include "meniscus-gl.h"

#include <epoxy/gl.h>
#include <math.h>
#include <string.h>

const MeniscusTheme meniscus_themes[5] = {
    { "reef",    { "#04252e", "#0b7f86", "#ff6848", "#ffe6c8" } },
    { "ember",   { "#2b0611", "#b3163b", "#ff8324", "#ffeab5" } },
    { "glacier", { "#062043", "#2b78d0", "#93d5ee", "#ffffff" } },
    { "kelp",    { "#0b2513", "#347f38", "#d3e048", "#fff7cf" } },
    { "ink",     { "#080808", "#4c4c4c", "#b5b5b5", "#ffffff" } },
};

static const char *VS =
"#version 300 es\n"
"in vec2 a;void main(){gl_Position=vec4(a,0,1);}";

static const char *BG =
"#version 300 es\n"
"precision highp float;out vec4 o;uniform vec2 R;uniform float T,S;uniform vec3 C[4];uniform vec4 P[8];\n"
"void main(){vec2 p=vec2(gl_FragCoord.x,gl_FragCoord.y)/S;p.y=R.y-p.y;float lit=0.;\n"
"for(int i=0;i<8;i++){if(P[i].w<=0.)continue;vec2 d=p-P[i].xy;float r=length(d)+.01,q=(r-P[i].z*430.)/34.;\n"
" float w=exp(-q*q)*P[i].w*exp(-P[i].z*1.7);p-=d/r*w*30.*q;lit+=w*.2;}\n"
"vec2 q=(p-.5*R)/max(R.x,R.y*1.1)*2.2;\n"
"for(int i=1;i<5;i++){float f=float(i);q.x+=.62/f*sin(f*1.55*q.y+T*.14+f*1.3);q.y+=.55/f*cos(f*1.4*q.x+T*.11+f*2.1);}\n"
"float f=.5+.5*sin(q.x*1.9+q.y*1.5+.6);\n"
"vec3 c=mix(C[0],C[1],smoothstep(.02,.45,f));c=mix(c,C[2],smoothstep(.5,.78,f));c=mix(c,C[3],smoothstep(.88,1.,f));\n"
"float g=.5+.5*sin(q.y*4.6-q.x*2.7);c*=.66+.42*g;c=mix(C[0],c,.82);\n"
"o=vec4(c+C[3]*lit,1);}";

static const char *FG =
"#version 300 es\n"
"precision highp float;out vec4 o;uniform vec2 R;uniform float S,K,B,D,F;uniform vec4 N[4];uniform float Q[4];uniform vec3 E[8];uniform sampler2D X;uniform vec3 C0;\n"
"float box(vec2 p,vec2 b,float r){vec2 q=abs(p)-b+r;return min(max(q.x,q.y),0.)+length(max(q,0.))-r;}\n"
"float sm(float a,float b,float k){float h=max(k-abs(a-b),0.)/k;return min(a,b)-h*h*k*.25;}\n"
"float sd(vec2 p){float d=1e4;\n"
"for(int i=0;i<4;i++)if(N[i].z>1.&&N[i].w>1.)d=sm(d,box(p-N[i].xy,N[i].zw,min(Q[i],min(N[i].z,N[i].w))),K);\n"
"for(int i=0;i<8;i++)if(E[i].z>0.)d=sm(d,length(p-E[i].xy)-E[i].z,K+18.);return d;}\n"
"vec3 tx(vec2 p,float l){vec2 u=vec2(p.x,R.y-p.y)/R;return textureLod(X,u,l).rgb;}\n"
"vec3 soft(vec2 p,float l){if(l<.2)return tx(p,0.);float s=exp2(l)*1.1;\n"
"return(tx(p+vec2(s,s*.4),l)+tx(p+vec2(-s*.4,s),l)+tx(p-vec2(s,s*.4),l)+tx(p+vec2(s*.4,-s),l))*.25;}\n"
"void main(){vec2 p=gl_FragCoord.xy/S;p.y=R.y-p.y;float d=sd(p);\n"
"float sh=sd(p-vec2(0,16));vec3 bg=tx(p,0.)*(1.-.32*exp(-max(sh,0.)/26.));\n"
"if(d>1.5){o=vec4(bg,1);return;}\n"
"vec2 e=vec2(1.,0);vec2 n=vec2(sd(p+e.xy)-sd(p-e.xy),sd(p+e.yx)-sd(p-e.yx));n/=max(length(n),1e-3);\n"
"const float W=30.;float t=clamp(-d/W,0.,1.),u=1.-t;\n"
"float bend=B*u*u*(1.6-.6*u)*1.5;\n"
"float body=smoothstep(.1,1.,t);float l=F*(.35+.65*body);\n"
"vec3 g;g.r=soft(p-n*bend*(1.-D),l).r;g.g=soft(p-n*bend,l).g;g.b=soft(p-n*bend*(1.+D),l).b;\n"
"g=mix(g*1.06,mix(g,C0,.28)*.46,body);\n"
"vec2 L=normalize(vec2(-.55,-.83));float a=dot(n,L);\n"
"float rim=smoothstep(2.1,.3,abs(d+1.2));\n"
"float spec=pow(max(a,0.),2.2)+.65*pow(max(-a,0.),3.);\n"
"g+=rim*(.1+.85*spec);\n"
"g+=smoothstep(.0,.55,u)*u*u*u*.24*spec;\n"
"float inner=exp(-pow((d+13.)/3.4,2.));g+=inner*.16*pow(max(-a,0.),2.);\n"
"g*=1.-.16*exp(-pow((d+7.)/5.,2.))*max(a,0.);\n"
"o=vec4(mix(g,bg,smoothstep(-.7,.7,d)),1);}";

typedef struct {
    /* BG uniforms */
    GLint bg_R, bg_T, bg_S, bg_C, bg_P;
    /* FG uniforms */
    GLint fg_R, fg_S, fg_K, fg_B, fg_D, fg_F, fg_N, fg_Q, fg_E, fg_X, fg_C0;
} Prog;

struct _MeniscusGl {
    GLuint vao;
    GLuint vbo;
    GLuint prog_bg;
    GLuint prog_fg;
    Prog u; /* locations */
    GLuint tex;
    GLuint light_fb;
    int bw, bh;
    GLuint glass_tex;
    GLuint glass_fb;
    int gw, gh;
};

static void set_err(GError **error, const char *what)
{
    g_set_error_literal(error, G_FILE_ERROR, G_FILE_ERROR_FAILED, what);
}

static char *shader_log(GLuint id, gboolean program)
{
    GLint len = 0;
    if (program)
        glGetProgramiv(id, GL_INFO_LOG_LENGTH, &len);
    else
        glGetShaderiv(id, GL_INFO_LOG_LENGTH, &len);
    char *log = g_malloc0((gsize)len + 1);
    if (program)
        glGetProgramInfoLog(id, len, NULL, log);
    else
        glGetShaderInfoLog(id, len, NULL, log);
    return log;
}

static GLuint compile_shader(GLenum type, const char *src, GError **error)
{
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char *log = shader_log(s, FALSE);
        g_set_error(error, G_FILE_ERROR, G_FILE_ERROR_FAILED,
                    "shader compile failed: %s", log ? log : "(no log)");
        g_free(log);
        glDeleteShader(s);
        return 0;
    }
    return s;
}

static GLuint link_program(const char *vs, const char *fs, GError **error)
{
    GLuint v = compile_shader(GL_VERTEX_SHADER, vs, error);
    if (!v)
        return 0;
    GLuint f = compile_shader(GL_FRAGMENT_SHADER, fs, error);
    if (!f) {
        glDeleteShader(v);
        return 0;
    }
    GLuint p = glCreateProgram();
    glAttachShader(p, v);
    glAttachShader(p, f);
    glBindAttribLocation(p, 0, "a");
    glLinkProgram(p);
    glDeleteShader(v);
    glDeleteShader(f);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char *log = shader_log(p, TRUE);
        g_set_error(error, G_FILE_ERROR, G_FILE_ERROR_FAILED,
                    "program link failed: %s", log ? log : "(no log)");
        g_free(log);
        glDeleteProgram(p);
        return 0;
    }
    return p;
}

static void resolve_locs(MeniscusGl *g)
{
    g->u.bg_R = glGetUniformLocation(g->prog_bg, "R");
    g->u.bg_T = glGetUniformLocation(g->prog_bg, "T");
    g->u.bg_S = glGetUniformLocation(g->prog_bg, "S");
    g->u.bg_C = glGetUniformLocation(g->prog_bg, "C[0]");
    g->u.bg_P = glGetUniformLocation(g->prog_bg, "P[0]");

    g->u.fg_R = glGetUniformLocation(g->prog_fg, "R");
    g->u.fg_S = glGetUniformLocation(g->prog_fg, "S");
    g->u.fg_K = glGetUniformLocation(g->prog_fg, "K");
    g->u.fg_B = glGetUniformLocation(g->prog_fg, "B");
    g->u.fg_D = glGetUniformLocation(g->prog_fg, "D");
    g->u.fg_F = glGetUniformLocation(g->prog_fg, "F");
    g->u.fg_N = glGetUniformLocation(g->prog_fg, "N[0]");
    g->u.fg_Q = glGetUniformLocation(g->prog_fg, "Q[0]");
    g->u.fg_E = glGetUniformLocation(g->prog_fg, "E[0]");
    g->u.fg_X = glGetUniformLocation(g->prog_fg, "X");
    g->u.fg_C0 = glGetUniformLocation(g->prog_fg, "C0");
}

static gboolean check_fb(GError **error)
{
    GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (st != GL_FRAMEBUFFER_COMPLETE) {
        g_set_error(error, G_FILE_ERROR, G_FILE_ERROR_FAILED,
                    "framebuffer incomplete: 0x%04x", (unsigned)st);
        return FALSE;
    }
    return TRUE;
}

static gboolean ensure_tex_fb(GLuint *tex, GLuint *fb, int *tw, int *th,
                              int w, int h, GLenum min_filter, GLenum wrap,
                              GError **error)
{
    if (*tw == w && *th == h && *tex != 0)
        return TRUE;
    if (*tex == 0)
        glGenTextures(1, tex);
    glBindTexture(GL_TEXTURE_2D, *tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, min_filter);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, wrap);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, wrap);
    if (*fb == 0)
        glGenFramebuffers(1, fb);
    glBindFramebuffer(GL_FRAMEBUFFER, *fb);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, *tex, 0);
    if (!check_fb(error))
        return FALSE;
    *tw = w;
    *th = h;
    return TRUE;
}

MeniscusGl *meniscus_gl_new(GError **error)
{
    if (epoxy_gl_version() < 30) {
        set_err(error, "GLES/GL 3.0 context required");
        return NULL;
    }
    MeniscusGl *g = g_new0(MeniscusGl, 1);
    g->prog_bg = link_program(VS, BG, error);
    if (!g->prog_bg) {
        meniscus_gl_free(g);
        return NULL;
    }
    g->prog_fg = link_program(VS, FG, error);
    if (!g->prog_fg) {
        meniscus_gl_free(g);
        return NULL;
    }
    resolve_locs(g);

    glGenVertexArrays(1, &g->vao);
    glGenBuffers(1, &g->vbo);
    glBindVertexArray(g->vao);
    glBindBuffer(GL_ARRAY_BUFFER, g->vbo);
    static const float quad[6] = { -1.f, -1.f, 3.f, -1.f, -1.f, 3.f };
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, (void *)0);

    /* Create and verify the light framebuffer up front so a framebuffer
     * failure is reported from meniscus_gl_new too. */
    if (!ensure_tex_fb(&g->tex, &g->light_fb, &g->bw, &g->bh, 2, 2,
                       GL_LINEAR_MIPMAP_LINEAR, GL_MIRRORED_REPEAT, error)) {
        meniscus_gl_free(g);
        return NULL;
    }

    /* Leave a clean state for the caller (e.g. GTK). */
    glBindVertexArray(0);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glUseProgram(0);
    glBindTexture(GL_TEXTURE_2D, 0);
    return g;
}

void meniscus_gl_free(MeniscusGl *gl)
{
    if (!gl)
        return;
    if (gl->prog_bg)
        glDeleteProgram(gl->prog_bg);
    if (gl->prog_fg)
        glDeleteProgram(gl->prog_fg);
    if (gl->tex)
        glDeleteTextures(1, &gl->tex);
    if (gl->light_fb)
        glDeleteFramebuffers(1, &gl->light_fb);
    if (gl->glass_tex)
        glDeleteTextures(1, &gl->glass_tex);
    if (gl->glass_fb)
        glDeleteFramebuffers(1, &gl->glass_fb);
    if (gl->vbo)
        glDeleteBuffers(1, &gl->vbo);
    if (gl->vao)
        glDeleteVertexArrays(1, &gl->vao);
    g_free(gl);
}

static void build_ripples(const MeniscusScene *scene, float rp[32])
{
    memset(rp, 0, sizeof(float) * 32);
    for (int i = 0; i < 8; i++) {
        const MeniscusRipple *r = &scene->ripples[i];
        if (r->amp <= 0.f)
            continue;
        rp[i * 4 + 0] = r->x;
        rp[i * 4 + 1] = r->y;
        rp[i * 4 + 2] = r->age;
        rp[i * 4 + 3] = r->amp;
    }
}

static void build_panes(const MeniscusScene *scene, float rects[16], float rads[4], float drops[24])
{
    memset(rects, 0, sizeof(float) * 16);
    memset(rads, 0, sizeof(float) * 4);
    memset(drops, 0, sizeof(float) * 24);
    for (int i = 0; i < 4; i++) {
        const MeniscusPane *p = &scene->panes[i];
        rects[i * 4 + 0] = p->cx;
        rects[i * 4 + 1] = p->cy;
        rects[i * 4 + 2] = p->hw;
        rects[i * 4 + 3] = p->hh;
        rads[i] = p->radius;
    }
    for (int i = 0; i < 8; i++) {
        const MeniscusDrop *d = &scene->drops[i];
        if (d->r <= 0.f)
            continue;
        drops[i * 3 + 0] = d->x;
        drops[i * 3 + 1] = d->y;
        drops[i * 3 + 2] = d->r;
    }
}

void meniscus_gl_draw(MeniscusGl *gl, const MeniscusScene *scene,
                      unsigned target_fbo, int target_w, int target_h)
{
    if (!gl || !scene || target_w <= 0 || target_h <= 0)
        return;

    float scale = scene->scale > 0.f ? scene->scale : 1.f;
    float W = scene->width;
    float H = scene->height;
    int w = (int)lroundf(W * scale);
    int h = (int)lroundf(H * scale);
    if (w < 2) w = 2;
    if (h < 2) h = 2;

    float bs = fminf(1.f, scale * 0.6f);
    int bw = (int)lroundf(W * bs);
    int bh = (int)lroundf(H * bs);
    if (bw < 2) bw = 2;
    if (bh < 2) bh = 2;

    /* Build data arrays (stack). */
    float rp[32];
    float rects[16];
    float rads[4];
    float drops[24];
    build_ripples(scene, rp);
    build_panes(scene, rects, rads, drops);

    GLint prev_view[4] = {0, 0, 0, 0};
    glGetIntegerv(GL_VIEWPORT, prev_view);

    glActiveTexture(GL_TEXTURE0);
    glDisable(GL_BLEND);
    glDisable(GL_SCISSOR_TEST);
    glDisable(GL_DEPTH_TEST);

    /* Ensure light texture/fbo. */
    GError *err = NULL;
    if (!ensure_tex_fb(&gl->tex, &gl->light_fb, &gl->bw, &gl->bh, bw, bh,
                       GL_LINEAR_MIPMAP_LINEAR, GL_MIRRORED_REPEAT, &err)) {
        g_warning("meniscus: light fbo: %s", err ? err->message : "unknown");
        g_clear_error(&err);
        goto cleanup;
    }

    /* Pass 1: flowing light into light texture. */
    glBindFramebuffer(GL_FRAMEBUFFER, gl->light_fb);
    glViewport(0, 0, bw, bh);
    glUseProgram(gl->prog_bg);
    glBindVertexArray(gl->vao);
    glUniform2f(gl->u.bg_R, W, H);
    glUniform1f(gl->u.bg_T, scene->time);
    glUniform1f(gl->u.bg_S, bs);
    glUniform3fv(gl->u.bg_C, 4, &scene->palette[0][0]);
    glUniform4fv(gl->u.bg_P, 8, rp);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindTexture(GL_TEXTURE_2D, gl->tex);
    glGenerateMipmap(GL_TEXTURE_2D);

    /* Pass 2: glass. */
    const float K = fmaxf(0.5f, 34.f * 0.95f);
    const float B = 54.f;
    const float D = 26.f / 260.f;
    const float F = 42.f / 16.f;
    gboolean direct = (w == target_w && h == target_h);

    if (!direct) {
        if (!ensure_tex_fb(&gl->glass_tex, &gl->glass_fb, &gl->gw, &gl->gh, w, h,
                           GL_LINEAR, GL_CLAMP_TO_EDGE, &err)) {
            g_warning("meniscus: glass fbo: %s", err ? err->message : "unknown");
            g_clear_error(&err);
            goto cleanup;
        }
        glBindFramebuffer(GL_FRAMEBUFFER, gl->glass_fb);
    } else {
        glBindFramebuffer(GL_FRAMEBUFFER, target_fbo);
    }
    glViewport(0, 0, w, h);
    glUseProgram(gl->prog_fg);
    glBindVertexArray(gl->vao);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, gl->tex);
    glUniform2f(gl->u.fg_R, W, H);
    glUniform1f(gl->u.fg_S, scale);
    glUniform1f(gl->u.fg_K, K);
    glUniform1f(gl->u.fg_B, B);
    glUniform1f(gl->u.fg_D, D);
    glUniform1f(gl->u.fg_F, F);
    glUniform4fv(gl->u.fg_N, 4, rects);
    glUniform1fv(gl->u.fg_Q, 4, rads);
    glUniform3fv(gl->u.fg_E, 8, drops);
    glUniform3fv(gl->u.fg_C0, 1, &scene->palette[0][0]);
    glUniform1i(gl->u.fg_X, 0);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    if (!direct) {
        /* Blit own glass buffer to target. */
        glBindFramebuffer(GL_READ_FRAMEBUFFER, gl->glass_fb);
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, target_fbo);
        glBlitFramebuffer(0, 0, w, h, 0, 0, target_w, target_h,
                          GL_COLOR_BUFFER_BIT, GL_LINEAR);
    }

cleanup:
    /* Restore clean state for GTK / caller as specified by brief. */
    glBindFramebuffer(GL_FRAMEBUFFER, target_fbo);
    glViewport(prev_view[0], prev_view[1], prev_view[2], prev_view[3]);
    glUseProgram(0);
    glBindVertexArray(0);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, 0);
    glDisable(GL_BLEND);
    glDisable(GL_SCISSOR_TEST);
    glDisable(GL_DEPTH_TEST);
}
