#pragma once
#include <glib.h>
typedef struct { float cx, cy, hw, hh, radius; } MeniscusPane;   /* hw/hh are half sizes; <= 1 means absent */
typedef struct { float x, y, r; } MeniscusDrop;
typedef struct { float x, y, age, amp; } MeniscusRipple;         /* amp <= 0 means absent */
typedef struct {
    float width, height;      /* logical units, the page's innerWidth/innerHeight */
    float scale;              /* the page's `scale` */
    float time;               /* the page's T */
    float palette[4][3];      /* 0..1, already faded by the caller */
    MeniscusPane panes[4];
    MeniscusDrop drops[8];
    MeniscusRipple ripples[8];
} MeniscusScene;
typedef struct { const char *name; const char *colours[4]; } MeniscusTheme;
extern const MeniscusTheme meniscus_themes[5];                   /* reef ember glacier kelp ink */
typedef struct _MeniscusGl MeniscusGl;
MeniscusGl *meniscus_gl_new(GError **error);                     /* needs a current GL context */
void meniscus_gl_free(MeniscusGl *gl);                           /* same */
void meniscus_gl_draw(MeniscusGl *gl, const MeniscusScene *scene,
                      unsigned target_fbo, int target_w, int target_h);
