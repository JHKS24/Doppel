#ifndef SC_RELAY_INPUT_RECT_H
#define SC_RELAY_INPUT_RECT_H

#include <SDL3/SDL_rect.h>
#include <math.h>

static inline bool
sc_relay_input_in_video(const SDL_FRect *rect, double x, double y) {
    return rect && isfinite(x) && isfinite(y) && rect->w > 0 && rect->h > 0
        && x >= rect->x && x < (double) rect->x + rect->w
        && y >= rect->y && y < (double) rect->y + rect->h;
}

#endif
