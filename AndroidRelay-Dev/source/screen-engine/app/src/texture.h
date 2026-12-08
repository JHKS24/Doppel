#ifndef SC_DISPLAY_H
#define SC_DISPLAY_H

#include "common.h"

#include <stdbool.h>
#include <stdint.h>
#include <libavutil/frame.h>
#include <SDL3/SDL.h>

#include "coords.h"
#include "opengl.h"

enum sc_texture_type {
    SC_TEXTURE_TYPE_FRAME,
    SC_TEXTURE_TYPE_ICON,
};

struct sc_texture {
    SDL_Renderer *renderer; // owned by the caller
    SDL_Texture *texture;
    // Only valid if texture != NULL
    struct sc_size texture_size;
    enum sc_texture_type texture_type;
    enum AVColorSpace color_space;
    enum AVColorRange color_range;

    struct sc_opengl gl;

    bool mipmaps;
    uint32_t texture_id; // only set if mipmaps is enabled

    // Zero-copy drawing: the hardware frame whose CVPixelBuffer backs the
    // current texture, held so the decoder cannot reuse it while it is shown.
    AVFrame *pinned_frame;
};

bool
sc_texture_init(struct sc_texture *tex, SDL_Renderer *renderer, bool mipmaps);

void
sc_texture_destroy(struct sc_texture *tex);

bool
sc_texture_set_from_frame(struct sc_texture *tex, const AVFrame *frame);

bool
sc_texture_set_from_surface(struct sc_texture *tex, SDL_Surface *surface);

void
sc_texture_reset(struct sc_texture *tex);

#ifdef __APPLE__
// Draw a VideoToolbox frame without a copy (Metal renderer, 8-bit NV12
// IOSurface buffer). On false, *reason names why, the texture is unchanged
// and the caller uses sc_texture_set_from_frame with a downloaded frame.
bool
sc_texture_set_from_pixel_buffer(struct sc_texture *tex, const AVFrame *frame,
                                 const char **reason);
#endif

#endif
