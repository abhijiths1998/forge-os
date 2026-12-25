// Blur behind parts of a window (ext-background-effect-v1: KWin 6.8). Does
// nothing on compositors without it.
#ifndef FORGE_BLUR_H_
#define FORGE_BLUR_H_

#include <gtk/gtk.h>

#include <vector>

struct BlurRect {
  int x, y, width, height, radius;
};

// Blurs what's behind these parts of the window (logical px); none removes it.
void forge_blur_set(GtkWindow* window, const std::vector<BlurRect>& rects);

#endif  // FORGE_BLUR_H_
