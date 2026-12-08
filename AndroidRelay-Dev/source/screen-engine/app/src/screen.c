#include "screen.h"
#include "relay_guard_sample.h"
#include "relay_window_geometry.h"
#include "util/relay_command.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <SDL3/SDL.h>

#include "events.h"
#include "icon.h"
#include "options.h"
#include "util/log.h"
#include "util/sdl.h"
#ifdef __APPLE__
#include "relay_titlebar.h"
#include "relay_chrome_layout.h"
#include "relay_mirror_policy.h"
#include "relay_trackpad.h"
#include "relay_videotoolbox.h"
#include "relay_present_trace.h"
#endif

#define DISPLAY_MARGINS 96

#define DOWNCAST(SINK) container_of(SINK, struct sc_screen, frame_sink)

static void
set_aspect_ratio(struct sc_screen *screen, struct sc_size content_size) {
    assert(content_size.width && content_size.height);

    if (screen->window_aspect_ratio_lock) {
        float ar = (float) content_size.width / content_size.height;
#ifdef __APPLE__
        // With chrome around the picture the window is the picture plus its insets.
        struct sc_relay_insets insets = sc_relay_titlebar_insets(screen->window);
        if (insets.top || insets.bottom || insets.left || insets.right) {
            struct sc_size window = sc_sdl_get_window_size(screen->window);
            ar = sc_relay_total_aspect(window.width, window.height, insets, content_size.width, content_size.height);
        }
#endif
        bool ok = SDL_SetWindowAspectRatio(screen->window, ar, ar);
        if (!ok) {
            LOGW("Could not set window aspect ratio: %s", SDL_GetError());
        }
    }
}

static inline struct sc_size
get_oriented_size(struct sc_size size, enum sc_orientation orientation) {
    struct sc_size oriented_size;
    if (sc_orientation_is_swap(orientation)) {
        oriented_size.width = size.height;
        oriented_size.height = size.width;
    } else {
        oriented_size.width = size.width;
        oriented_size.height = size.height;
    }
    return oriented_size;
}

static inline bool
is_windowed(struct sc_screen *screen) {
    return !(SDL_GetWindowFlags(screen->window) & (SDL_WINDOW_FULLSCREEN
                                                 | SDL_WINDOW_MINIMIZED
                                                 | SDL_WINDOW_MAXIMIZED));
}

// get the preferred display bounds (i.e. the screen bounds with some margins)
static bool
get_preferred_display_bounds(struct sc_size *bounds) {
    SDL_Rect rect;
    SDL_DisplayID display = SDL_GetPrimaryDisplay();
    if (!display) {
        LOGW("Could not get primary display: %s", SDL_GetError());
        return false;
    }

    bool ok = SDL_GetDisplayUsableBounds(display, &rect);
    if (!ok) {
        LOGW("Could not get display usable bounds: %s", SDL_GetError());
        return false;
    }

    bounds->width = MAX(0, rect.w - DISPLAY_MARGINS);
    bounds->height = MAX(0, rect.h - DISPLAY_MARGINS);
    return true;
}

static bool
is_optimal_size(struct sc_size current_size, struct sc_size content_size) {
    // The size is optimal if we can recompute one dimension of the current
    // size from the other
    return current_size.height == (uint32_t) current_size.width
                                * content_size.height / content_size.width
        || current_size.width == (uint32_t) current_size.height
                               * content_size.width / content_size.height;
}

// return the optimal size of the window, with the following constraints:
//  - it attempts to keep at least one dimension of the current_size (i.e. it
//    crops the black borders)
//  - it keeps the aspect ratio
//  - it scales down to make it fit in the display_size
static struct sc_size
get_optimal_size(struct sc_size current_size, struct sc_size content_size,
                 bool within_display_bounds) {
    if (content_size.width == 0 || content_size.height == 0) {
        // avoid division by 0
        return current_size;
    }

    struct sc_size window_size;

    struct sc_size display_size;
    if (!within_display_bounds ||
            !get_preferred_display_bounds(&display_size)) {
        // do not constraint the size
        window_size = current_size;
    } else {
        window_size.width = MIN(current_size.width, display_size.width);
        window_size.height = MIN(current_size.height, display_size.height);
    }

    if (is_optimal_size(window_size, content_size)) {
        return window_size;
    }

    bool keep_width = (uint32_t) content_size.width * window_size.height
                    > (uint32_t) content_size.height * window_size.width;
    if (keep_width) {
        // remove black borders on top and bottom
        window_size.height = (uint32_t) content_size.height * window_size.width
                           / content_size.width;
    } else {
        // remove black borders on left and right (or none at all if it already
        // fits)
        window_size.width = (uint32_t) content_size.width * window_size.height
                          / content_size.height;
    }

    return window_size;
}

// initially, there is no current size, so use the frame size as current size
// req_width and req_height, if not 0, are the sizes requested by the user
static inline struct sc_size
get_initial_optimal_size(struct sc_size content_size, uint16_t req_width,
                         uint16_t req_height) {
    struct sc_size window_size;
    if (!req_width && !req_height) {
        window_size = get_optimal_size(content_size, content_size, true);
    } else {
        if (req_width) {
            window_size.width = req_width;
        } else {
            // compute from the requested height
            window_size.width = (uint32_t) req_height * content_size.width
                              / content_size.height;
        }
        if (req_height) {
            window_size.height = req_height;
        } else {
            // compute from the requested width
            window_size.height = (uint32_t) req_width * content_size.height
                               / content_size.width;
        }
    }
    return window_size;
}

static inline void
sc_screen_track_resize(struct sc_screen *screen, struct sc_size size) {
    LOGV("Track resize: %" PRIu16 "x%" PRIu16, size.width, size.height);
    screen->resize_tracker.time = sc_tick_now();
    screen->resize_tracker.size = size;
}

static inline bool
sc_screen_is_relative_mode(struct sc_screen *screen) {
    // screen->im.mp may be NULL if --no-control
    return screen->im.mp && screen->im.mp->relative_mode;
}

static void
compute_content_rect(struct sc_size window_size, struct sc_size content_size,
                     bool is_icon, enum sc_render_fit render_fit,
                     SDL_FRect *rect) {
    if (is_icon) {
        if (content_size.width <= window_size.width
                && content_size.height <= window_size.height) {
            // Center without upscaling
            rect->x = (window_size.width - content_size.width) / 2.f;
            rect->y = (window_size.height - content_size.height) / 2.f;
            rect->w = content_size.width;
            rect->h = content_size.height;
            return;
        }
    } else if (render_fit == SC_RENDER_FIT_UNSCALED) {
        // Cast to float first because input sizes are unsigned
        float x = ((float) window_size.width - content_size.width) / 2.f;
        float y = ((float) window_size.height - content_size.height) / 2.f;
        rect->x = MAX(0, x);
        rect->y = MAX(0, y);
        rect->w = content_size.width;
        rect->h = content_size.height;
        return;
    } else if (render_fit == SC_RENDER_FIT_STRETCHED) {
        rect->x = 0;
        rect->y = 0;
        rect->w = window_size.width;
        rect->h = window_size.height;
        return;
    }

    assert(is_icon || render_fit == SC_RENDER_FIT_LETTERBOX);

    // One fit for the renderer and the tests (relay_chrome_layout.h).
    struct sc_relay_rect fitted = sc_relay_letterbox(window_size.width, window_size.height,
                                                     content_size.width, content_size.height);
    rect->x = fitted.x; rect->y = fitted.y; rect->w = fitted.w; rect->h = fitted.h;
}

static void
sc_screen_update_content_rect(struct sc_screen *screen) {
    // Only upscale video frames, not icon
    bool is_icon = !screen->video || (screen->disconnected && !screen->relay_pause.host);

    struct sc_size window_size = sc_sdl_get_window_size(screen->window);
#ifdef __APPLE__
    struct sc_relay_insets insets = sc_relay_titlebar_insets(screen->window);
    uint32_t area_w, area_h;
    sc_relay_area(window_size.width, window_size.height, insets, &area_w, &area_h);
    window_size.width = area_w; window_size.height = area_h;
#else
    struct sc_relay_insets insets = {0, 0, 0, 0};
#endif
    compute_content_rect(window_size, screen->content_size, is_icon,
                         screen->render_fit, &screen->rect);
    screen->rect.x += insets.left;
    screen->rect.y += insets.top;
}

// Probe the very texture used by this renderer, at bounded resolution, while
// leaving its last presented frame untouched. Pixels never leave this process.
static Uint32 SDLCALL sc_relay_guard_tick(void *userdata, SDL_TimerID timer, Uint32 interval) {
    (void) userdata; (void) timer;
    sc_push_event(SC_EVENT_RELAY_GUARD_TICK);
    return interval;
}

static void sc_relay_guard_stop_timer(struct sc_screen *screen) {
    if (screen->relay_guard_timer) {
        SDL_RemoveTimer(screen->relay_guard_timer);
        screen->relay_guard_timer = 0;
    }
}

static int sc_relay_guard_visible(struct sc_screen *screen) {
    return sc_relay_guard_frame_visible(screen->frame);
}

static void sc_relay_guard_receipt(struct sc_screen *screen, const char *phase) {
    fprintf(stderr, "ANDROID_RELAY_GUARD_V1 %s %s\n", screen->relay_guard_token, phase);
    fflush(stderr);
}

static bool sc_relay_guard_holding_at(struct sc_screen *screen, bool rendered, uint64_t now) {
    if (!screen->relay_guard_phase) return false;
    if (now >= screen->relay_guard_deadline) {
        sc_relay_guard_receipt(screen, "expired");
        screen->relay_guard_phase = 0;
        sc_relay_guard_stop_timer(screen);
        return false;
    }
    if (!rendered || !screen->tex.texture || !screen->frame) return true;
    if (screen->relay_guard_frame != screen->relay_frame_serial) {
        screen->relay_guard_frame = screen->relay_frame_serial;
        int visible = sc_relay_guard_visible(screen);
        bool matched = visible >= 0 && visible == (screen->relay_guard_phase == 2);
        if (matched && !screen->relay_guard_consecutive) screen->relay_guard_sample_at = now;
        screen->relay_guard_consecutive = matched;
    }
    // A static frame can settle without reading its pixels twice. A newer
    // contradictory frame resets stability immediately, without a sampling delay.
    if (screen->relay_guard_consecutive
            && now - screen->relay_guard_sample_at >= SC_RELAY_MIRROR_GUARD_TEXTURE_MS) {
        if (screen->relay_guard_phase == 1 && !screen->relay_guard_black_reported) {
            screen->relay_guard_black_reported = true;
            sc_relay_guard_receipt(screen, "black");
        } else if (screen->relay_guard_phase == 2) {
            screen->relay_guard_phase = 0;
            screen->relay_guard_content_presented = true;
            sc_relay_guard_stop_timer(screen);
            return false;
        }
    }
    return true;
}

static bool sc_relay_guard_holding(struct sc_screen *screen, bool rendered) {
    return sc_relay_guard_holding_at(screen, rendered, SDL_GetTicks());
}

// Draw the frame texture into geometry with the screen's orientation, aligned to
// a physical pixel. The window and the on-demand image copy draw the same way.
static bool
sc_screen_draw_texture(SDL_Renderer *renderer, SDL_Texture *texture,
                       SDL_FRect geometry, enum sc_orientation orientation) {
    if (orientation == SC_ORIENTATION_0) {
        // always align to a physical pixel
        geometry.x = (int32_t) geometry.x;
        geometry.y = (int32_t) geometry.y;
        return SDL_RenderTexture(renderer, texture, NULL, &geometry);
    }
    unsigned cw_rotation = sc_orientation_get_rotation(orientation);
    double angle = 90 * cw_rotation;

    SDL_FRect *dstrect = NULL;
    SDL_FRect rect;
    if (sc_orientation_is_swap(orientation)) {
        rect.x = geometry.x + (geometry.w - geometry.h) / 2.f;
        rect.y = geometry.y + (geometry.h - geometry.w) / 2.f;
        rect.w = geometry.h;
        rect.h = geometry.w;
        dstrect = &rect;
    } else {
        dstrect = &geometry;
    }

    SDL_FlipMode flip = sc_orientation_is_mirror(orientation)
                          ? SDL_FLIP_HORIZONTAL : 0;

    // always align to a physical pixel
    dstrect->x = (int32_t) dstrect->x;
    dstrect->y = (int32_t) dstrect->y;
    return SDL_RenderTextureRotated(renderer, texture, NULL, dstrect, angle,
                                    NULL, flip);
}

SDL_Surface *
sc_screen_read_frame(struct sc_screen *screen) {
    SDL_Texture *texture = screen->tex.texture;
    if (!screen->video || screen->disconnected || !texture
            || screen->tex.texture_type != SC_TEXTURE_TYPE_FRAME
            || !screen->content_size.width || !screen->content_size.height) {
        return NULL;
    }
    // Drawn on demand from the texture the window shows (a zero-copy texture or
    // a copied one), at the frame's own resolution, then read back once.
    SDL_Renderer *renderer = screen->renderer;
    int w = screen->content_size.width, h = screen->content_size.height;
    SDL_Texture *target = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_RGBA32,
                                            SDL_TEXTUREACCESS_TARGET, w, h);
    if (!target) {
        return NULL;
    }
    SDL_Surface *surface = NULL;
    if (SDL_SetRenderTarget(renderer, target)) {
        SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
        SDL_RenderClear(renderer);
        SDL_FRect geometry = {0, 0, (float) w, (float) h};
        if (sc_screen_draw_texture(renderer, texture, geometry, screen->orientation)) {
            SDL_Surface *raw = SDL_RenderReadPixels(renderer, NULL);
            if (raw) {
                surface = SDL_ConvertSurface(raw, SDL_PIXELFORMAT_RGBA32);
                SDL_DestroySurface(raw);
            }
        }
        SDL_SetRenderTarget(renderer, NULL);
    }
    SDL_DestroyTexture(target);
    return surface;
}

static void sc_screen_apply_frame_geometry(struct sc_screen *screen, bool can_resize);

// render the texture to the renderer
//
// Set the update_content_rect flag if the window or content size may have
// changed, so that the content rectangle is recomputed
static void
sc_screen_render(struct sc_screen *screen, bool update_content_rect) {
    assert(screen->window_shown);

    if (update_content_rect) {
        sc_screen_update_content_rect(screen);
    }

    SDL_Renderer *renderer = screen->renderer;
#ifdef __APPLE__
    // A new frame's drawable carries the present trace; redraws of a shown frame do not.
    bool trace_new = screen->relay_present_trace && screen->video
                  && screen->frame && screen->tex.texture && !screen->disconnected
                  && screen->relay_frame_serial != screen->relay_present_trace_serial;
    if (trace_new) {
        sc_relay_present_trace_arm();
    }
#endif
    struct sc_screen_bg_color bg = screen->bg;
    SDL_SetRenderDrawColor(renderer, bg.r, bg.g, bg.b, 0);
    sc_sdl_render_clear(renderer);

    bool ok = false;
    SDL_Texture *texture = screen->tex.texture;
    if (!texture) {
        goto end;
    }

    float scale = SDL_GetWindowPixelDensity(screen->window);
    if (scale == 0) {
        // Just in case, but in practice the function can only fail when window
        // is invalid
        LOGE("Cannot get scale value: %s", SDL_GetError());
        scale = 1;
    }

    SDL_FRect geometry = {
        .x = screen->rect.x * scale,
        .y = screen->rect.y * scale,
        .w = screen->rect.w * scale,
        .h = screen->rect.h * scale,
    };
    ok = sc_screen_draw_texture(renderer, texture, geometry, screen->orientation);

    if (!ok) {
        LOGE("Could not render texture: %s", SDL_GetError());
    }

end:
    if (sc_relay_guard_holding(screen, ok)) {
#ifdef __APPLE__
        if (trace_new) sc_relay_present_trace_disarm();
#endif
        return;
    }
    if (screen->relay_guard_geometry_pending) {
        screen->relay_guard_geometry_pending = false;
#ifdef __APPLE__
        if (trace_new) sc_relay_present_trace_disarm();
#endif
        sc_screen_apply_frame_geometry(screen, screen->relay_guard_can_resize);
        sc_screen_render(screen, true);
        return;
    }
    bool presented = SDL_RenderPresent(renderer);
#ifdef __APPLE__
    // SDL takes the drawable while presenting; only that drawable is traced.
    if (trace_new) sc_relay_present_trace_disarm();
#endif
    if (!presented) {
        LOGE("Could not render: %s", SDL_GetError());
        return;
    }
    if (screen->relay_guard_content_presented) {
        screen->relay_guard_content_presented = false;
        sc_relay_guard_receipt(screen, "content");
    }
    if (ok && texture && screen->video && screen->frame && !screen->disconnected)
        sc_relay_frame_presented(&screen->relay_frame_evidence, screen->relay_frame_serial, stderr);
#ifdef __APPLE__
    if (trace_new && ok && texture) {
        screen->relay_present_trace_serial = screen->relay_frame_serial;
        sc_relay_present_trace_submitted(stderr);
    }
#endif
#ifdef __APPLE__
    if (ok && texture && screen->video && screen->frame && !screen->disconnected)
        sc_relay_titlebar_frame_presented(screen->window);
#endif
    // A decoded frame, successful texture draw and presentation are all
    // required. Opening a process/window or displaying an icon is not ready.
    if (ok && texture && screen->video && !screen->disconnected
            && screen->frame && screen->frame->width > 0
            && !screen->relay_first_frame_presented) {
        screen->relay_first_frame_presented = true;
        fputs("ANDROID_RELAY_FIRST_FRAME_V1\n", stderr);
        fflush(stderr);
    }
}

static void
sc_screen_request_resize_display(struct sc_screen *screen, uint16_t width,
                                 uint16_t height) {
    assert(screen->flex_display);
    assert(!screen->camera);
    if (sc_orientation_is_swap(screen->orientation)) {
        uint16_t tmp = width;
        width = height;
        height = tmp;
    }

    LOGV("resize_display(%" PRIu16 ", %" PRIu16 ")", width, height);
    sc_controller_resize_display(screen->controller, width, height);
}

static void
sc_screen_on_resize(struct sc_screen *screen, const SDL_WindowEvent *event) {
    // This event can be triggered before the window is shown
    if (!screen->window_shown) {
        return;
    }

    if (event->type == SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED) {
        sc_screen_render(screen, true);
    } else {
        assert(event->type == SDL_EVENT_WINDOW_RESIZED);
        if (screen->flex_display) {
            assert(!(event->data1 & ~0xFFFF));
            assert(!(event->data2 & ~0xFFFF));
            uint16_t width = event->data1;
            uint16_t height = event->data2;

            struct sc_resize_tracker *tracker = &screen->resize_tracker;
            if (tracker->time
                    && sc_tick_now() >= tracker->time + SC_TICK_FROM_MS(3000)) {
                // Remove obsolete request
                tracker->time = 0;
            }
            if (tracker->time && tracker->size.width == width
                              && tracker->size.height == height) {
                // This resize event is the result of a previous (recent) resize
                // request triggered by a change in the frame's dimensions.
                LOGV("Ignore local resize: %" PRIu16 "x%" PRIu16,
                     width, height);
                tracker->time = 0;
            } else {
                sc_screen_request_resize_display(screen, width, height);
            }
        }
    }
}

#if defined(__APPLE__) || defined(_WIN32)
# define CONTINUOUS_RESIZING_WORKAROUND
#endif

#ifdef CONTINUOUS_RESIZING_WORKAROUND
// On Windows and MacOS, resizing blocks the event loop, so resizing events are
// not triggered. As a workaround, handle them in an event handler.
//
// <https://bugzilla.libsdl.org/show_bug.cgi?id=2077>
// <https://stackoverflow.com/a/40693139/1987178>
static bool
event_watcher(void *data, SDL_Event *event) {
    struct sc_screen *screen = data;
    assert(screen->video);

    if ((event->type == SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED
            || event->type == SDL_EVENT_WINDOW_RESIZED)
            && sc_screen_event_is_for_window(screen, event)) {
        // In practice, it seems to always be called from the same thread in
        // that specific case. Anyway, it's just a workaround.
        sc_screen_on_resize(screen, &event->window);
    }

    return true;
}
#endif

static bool
sc_screen_frame_sink_open(struct sc_frame_sink *sink,
                          const AVCodecContext *ctx,
                          const struct sc_stream_session *session) {
    assert(ctx->pix_fmt == AV_PIX_FMT_YUV420P);

    struct sc_screen *screen = DOWNCAST(sink);

    if (ctx->width <= 0 || ctx->width > 0xFFFF
            || ctx->height <= 0 || ctx->height > 0xFFFF) {
        LOGE("Invalid video size: %dx%d", ctx->width, ctx->height);
        return false;
    }

    screen->current_session = *session;

    assert(session->video.width && session->video.height);
    if (session->video.width > 0xFFFF || session->video.height > 0xFFFF) {
        LOGE("Size too large: %" PRIu32 "x%" PRIu32, session->video.width,
                                                     session->video.height);
        return false;
    }

    struct sc_size *size = malloc(sizeof(*size));
    if (!size) {
        LOG_OOM();
        return false;
    }
    size->width = session->video.width;
    size->height = session->video.height;

    bool ok = sc_push_event_with_data(SC_EVENT_OPEN_WINDOW, size);
    if (!ok) {
        free(size);
        return false;
    }

#ifndef NDEBUG
    screen->open = true;
#endif

    // nothing to do, the screen is already open on the main thread
    return true;
}

static void
sc_screen_frame_sink_close(struct sc_frame_sink *sink) {
    struct sc_screen *screen = DOWNCAST(sink);
    (void) screen;
#ifndef NDEBUG
    screen->open = false;
#endif

    // nothing to do, the screen lifecycle is not managed by the frame producer
}

static bool
sc_screen_frame_sink_push(struct sc_frame_sink *sink, const AVFrame *frame) {
    struct sc_screen *screen = DOWNCAST(sink);
    assert(screen->video);

    sc_mutex_lock(&screen->mutex);
    bool previous_skipped = sc_frame_buffer_has_frame(&screen->fb);
    bool ok = sc_frame_buffer_push(&screen->fb, frame);
    screen->prevent_auto_resize = screen->current_session.video.client_resized;
    sc_mutex_unlock(&screen->mutex);
    if (!ok) {
        return false;
    }

    if (previous_skipped) {
        sc_fps_counter_add_skipped_frame(&screen->fps_counter);
        // The SC_EVENT_NEW_FRAME triggered for the previous frame will consume
        // this new frame instead
    } else {
        // Post the event on the UI thread
        bool ok = sc_push_event(SC_EVENT_NEW_FRAME);
        if (!ok) {
            return false;
        }
    }

    return true;
}

static bool
sc_screen_frame_sink_push_session(struct sc_frame_sink *sink,
                                  const struct sc_stream_session *session) {
    struct sc_screen *screen = DOWNCAST(sink);
    screen->current_session = *session;
    return true;
}

bool
sc_screen_init(struct sc_screen *screen,
               const struct sc_screen_params *params) {
    screen->controller = params->controller;
    screen->relay_video_suspension = (struct sc_relay_video_suspension) {0};
#ifdef __APPLE__
    screen->relay_video_visibility_observer = NULL;
#endif

    screen->resize_pending = false;
    screen->window_shown = false;
    screen->window_shown_early = false;
    memset(&screen->relay_inputs, 0, sizeof(screen->relay_inputs));
    memset(&screen->relay_frame_evidence, 0, sizeof(screen->relay_frame_evidence));
    screen->relay_first_frame_presented = false;
    screen->relay_guard_phase = 0;
    screen->relay_guard_timer = 0;
    screen->relay_guard_token[0] = '\0';
    screen->relay_guard_deadline = 0;
    screen->relay_guard_frame = screen->relay_frame_serial = 0;
    screen->relay_texture_retrying = false;
    screen->relay_guard_geometry_pending = false;
    screen->relay_guard_can_resize = false;
    screen->relay_guard_sample_at = 0;
    screen->relay_guard_consecutive = 0;
    screen->relay_guard_content_presented = false;
    screen->relay_guard_black_reported = false;
    screen->paused = false;
    screen->relay_pause = (struct sc_relay_pause) {0};
    screen->resume_frame = NULL;
    screen->orientation = SC_ORIENTATION_0;
    screen->disconnected = false;
    screen->disconnect_started = false;

    screen->video = params->video;
    screen->camera = params->camera;
    screen->window_aspect_ratio_lock = params->window_aspect_ratio_lock;
    screen->render_fit = params->render_fit;
    screen->flex_display = params->flex_display;

    screen->bg.r = (params->background_color >> 16) & 0xFF;
    screen->bg.g = (params->background_color >> 8) & 0xFF;
    screen->bg.b = params->background_color & 0xFF;

    screen->req.x = params->window_x;
    screen->req.y = params->window_y;
    screen->req.width = params->window_width;
    screen->req.height = params->window_height;
    screen->req.fullscreen = params->fullscreen;
    screen->req.start_fps_counter = params->start_fps_counter;

    screen->prevent_auto_resize = false;

    screen->resize_tracker.time = 0;
    screen->resize_tracker.size.width = 0;
    screen->resize_tracker.size.height = 0;

    bool ok = sc_mutex_init(&screen->mutex);
    if (!ok) {
        return false;
    }

    ok = sc_frame_buffer_init(&screen->fb);
    if (!ok) {
        goto error_destroy_mutex;
    }

    if (!sc_fps_counter_init(&screen->fps_counter)) {
        goto error_destroy_frame_buffer;
    }

    if (screen->video) {
        screen->orientation = params->orientation;
        if (screen->orientation != SC_ORIENTATION_0) {
            LOGI("Initial display orientation set to %s",
                 sc_orientation_get_name(screen->orientation));
        }
    }

    // Always create the window hidden to prevent blinking during initialization
    uint32_t window_flags = SDL_WINDOW_HIGH_PIXEL_DENSITY | SDL_WINDOW_HIDDEN;
    if (params->always_on_top) {
        window_flags |= SDL_WINDOW_ALWAYS_ON_TOP;
    }
    if (params->window_borderless) {
        window_flags |= SDL_WINDOW_BORDERLESS;
    }
    if (params->video) {
        // The window will be shown on first frame
        window_flags |= SDL_WINDOW_RESIZABLE;
    }

    const char *title = params->window_title;
    assert(title);

    int x = SDL_WINDOWPOS_UNDEFINED;
    int y = SDL_WINDOWPOS_UNDEFINED;
    int width = 256;
    int height = 256;
    if (params->window_x != SC_WINDOW_POSITION_UNDEFINED) {
        x = params->window_x;
    }
    if (params->window_y != SC_WINDOW_POSITION_UNDEFINED) {
        y = params->window_y;
    }
    if (params->window_width) {
        width = params->window_width;
    }
    if (params->window_height) {
        height = params->window_height;
    }

    // The window will be positioned and sized on first video frame
    screen->window =
        sc_sdl_create_window(title, x, y, width, height, window_flags);
    if (!screen->window) {
        LOGE("Could not create window: %s", SDL_GetError());
        goto error_destroy_fps_counter;
    }

    screen->renderer = SDL_CreateRenderer(screen->window, NULL);
    if (!screen->renderer) {
        LOGE("Could not create renderer: %s", SDL_GetError());
        goto error_destroy_window;
    }
#ifdef __APPLE__
    screen->relay_present_trace = sc_relay_present_trace_install(screen->renderer);
    screen->relay_present_trace_serial = 0;
#endif

#ifdef SC_DISPLAY_FORCE_OPENGL_CORE_PROFILE
    screen->gl_context = NULL;

    // starts with "opengl"
    const char *renderer_name = SDL_GetRendererName(screen->renderer);
    bool use_opengl = renderer_name && !strncmp(renderer_name, "opengl", 6);
    if (use_opengl) {
        // Persuade macOS to give us something better than OpenGL 2.1.
        // If we create a Core Profile context, we get the best OpenGL version.
        bool ok = SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK,
                                      SDL_GL_CONTEXT_PROFILE_CORE);
        if (!ok) {
            LOGW("Could not set a GL Core Profile Context");
        }

        LOGD("Creating OpenGL Core Profile context");
        screen->gl_context = SDL_GL_CreateContext(screen->window);
        if (!screen->gl_context) {
            LOGE("Could not create OpenGL context: %s", SDL_GetError());
            goto error_destroy_renderer;
        }
    }
#endif

    bool mipmaps = params->video;
    ok = sc_texture_init(&screen->tex, screen->renderer, mipmaps);
    if (!ok) {
        goto error_destroy_renderer;
    }

    // HID sends physical keys to Android's IME. Enabling the Mac IME here
    // consumes Korean/composed key-downs, while HID discards the text events.
    // Only SDK keyboards consume SDL text; keep HID keys on the raw path.
    if (params->kp && params->kp->ops->process_text) {
        ok = SDL_StartTextInput(screen->window);
        if (!ok) {
            LOGE("Could not enable text input: %s", SDL_GetError());
            goto error_destroy_texture;
        }
    }

    SDL_Surface *icon = sc_icon_load(SC_ICON_FILENAME_SCRCPY);
    if (icon) {
        if (!SDL_SetWindowIcon(screen->window, icon)) {
            LOGW("Could not set window icon: %s", SDL_GetError());
        }

        if (!params->video) {
            screen->content_size.width = icon->w;
            screen->content_size.height = icon->h;
            ok = sc_texture_set_from_surface(&screen->tex, icon);
            if (!ok) {
                LOGE("Could not set icon: %s", SDL_GetError());
            }
        }

        sc_icon_destroy(icon);
    } else {
        // not fatal
        LOGE("Could not load icon");

        if (!params->video) {
            // Make sure the content size is initialized
            screen->content_size.width = 256;
            screen->content_size.height = 256;
        }
    }

    screen->frame = av_frame_alloc();
    if (!screen->frame) {
        LOG_OOM();
        goto error_destroy_texture;
    }

    struct sc_input_manager_params im_params = {
        .controller = params->controller,
        .fp = params->fp,
        .screen = screen,
        .kp = params->kp,
        .mp = params->mp,
        .gp = params->gp,
        .camera = params->camera,
        .mouse_bindings = params->mouse_bindings,
        .legacy_paste = params->legacy_paste,
        .clipboard_autosync = params->clipboard_autosync,
        .shortcut_mods = params->shortcut_mods,
    };

    sc_input_manager_init(&screen->im, &im_params);

    // Initialize even if not used for simplicity
    sc_mouse_capture_init(&screen->mc, screen->window, params->shortcut_mods);

#ifdef CONTINUOUS_RESIZING_WORKAROUND
    if (screen->video) {
        ok = SDL_AddEventWatch(event_watcher, screen);
        if (!ok) {
            LOGW("Could not add event watcher for continuous resizing: %s",
                 SDL_GetError());
        }
    }
#endif

    memset(&screen->current_session, 0, sizeof(screen->current_session));

    static const struct sc_frame_sink_ops ops = {
        .open = sc_screen_frame_sink_open,
        .close = sc_screen_frame_sink_close,
        .push = sc_screen_frame_sink_push,
        .push_session = sc_screen_frame_sink_push_session,
    };

    screen->frame_sink.ops = &ops;

    const char *video_suspension = getenv("ANDROID_RELAY_VIDEO_SUSPENSION");
    screen->relay_video_suspension = (struct sc_relay_video_suspension) {
        .controller = screen->controller,
        .notify_owner = video_suspension && !strcmp(video_suspension, "owner")
                ? sc_relay_video_suspension_notify_owner : NULL,
        .window_id = SDL_GetWindowID(screen->window),
        .enabled = screen->video && video_suspension
                && ((!strcmp(video_suspension, "1") && screen->controller)
                    || !strcmp(video_suspension, "owner")),
    };
#ifdef __APPLE__
    if (screen->relay_video_suspension.enabled) {
        screen->relay_video_visibility_observer =
            sc_relay_video_visibility_watch(screen->relay_video_suspension.window_id);
    }
#endif

#ifndef NDEBUG
    screen->open = false;
#endif

    if (!screen->video) {
        // Show the window immediately
        screen->window_shown = true;
        sc_sdl_show_window(screen->window);

        if (sc_screen_is_relative_mode(screen)) {
            // Capture mouse immediately if video mirroring is disabled
            sc_mouse_capture_set_active(&screen->mc, true);
        }
    }

    #ifdef __APPLE__
    if (screen->video && !screen->camera && screen->controller) {
        sc_relay_titlebar_install(screen->window, screen->controller, screen);
        // The native loading window may be moved/resized before metadata arrives.
        screen->window_shown_early = !(SDL_GetWindowFlags(screen->window) & SDL_WINDOW_HIDDEN);
        if (screen->im.mp && screen->im.mp->ops->process_touch && !screen->im.mp->relative_mode) {
            sc_relay_trackpad_install(screen->window, &screen->rect);
        }
    }
    #endif
    return true;

error_destroy_texture:
    sc_texture_destroy(&screen->tex);
error_destroy_renderer:
#ifdef SC_DISPLAY_FORCE_OPENGL_CORE_PROFILE
    if (screen->gl_context) {
        SDL_GL_DestroyContext(screen->gl_context);
    }
#endif
    SDL_DestroyRenderer(screen->renderer);
error_destroy_window:
    SDL_DestroyWindow(screen->window);
error_destroy_fps_counter:
    sc_fps_counter_destroy(&screen->fps_counter);
error_destroy_frame_buffer:
    sc_frame_buffer_destroy(&screen->fb);
error_destroy_mutex:
    sc_mutex_destroy(&screen->mutex);

    return false;
}

static void
sc_screen_show_initial_window(struct sc_screen *screen) {
    if (screen->window_shown_early) {
        if (!is_windowed(screen)) {
            // The user changed the loading window's mode before metadata.
            // Fit its first picture when the existing restore path runs.
            screen->windowed_content_size = screen->content_size;
            screen->resize_pending = true;
        }
#ifdef __APPLE__
        // Geometry restoration already ran when the loading window was shown.
        // Fit only the picture, preserving the user's current origin/long side.
        else {
            sc_relay_window_fit_content(screen->window,
                screen->content_size.width, screen->content_size.height);
        }
#endif
        goto geometry_ready;
    }
    int x = screen->req.x != SC_WINDOW_POSITION_UNDEFINED
          ? screen->req.x : (int) SDL_WINDOWPOS_CENTERED;
    int y = screen->req.y != SC_WINDOW_POSITION_UNDEFINED
          ? screen->req.y : (int) SDL_WINDOWPOS_CENTERED;
    struct sc_point position = {
        .x = x,
        .y = y,
    };

    struct sc_size window_size =
        get_initial_optimal_size(screen->content_size, screen->req.width,
                                                       screen->req.height);

    if (screen->flex_display
            && window_size.width == screen->content_size.width
            && window_size.height == screen->content_size.height) {
        // Avoid sending an unnecessary initial "resize display" request to the
        // server if the size has not changed.
        sc_screen_track_resize(screen, window_size);
    }

    assert(is_windowed(screen));
    set_aspect_ratio(screen, screen->content_size);
    sc_sdl_set_window_size(screen->window, window_size);
    sc_sdl_set_window_position(screen->window, position);
#ifdef __APPLE__
    if (!screen->camera && !screen->flex_display) {
        sc_relay_window_restore_geometry(screen->window);
        sc_relay_window_fit_content(screen->window,
            screen->content_size.width, screen->content_size.height);
    }
#endif
geometry_ready:
    if (screen->req.fullscreen && !(SDL_GetWindowFlags(screen->window)
            & (SDL_WINDOW_FULLSCREEN | SDL_WINDOW_MAXIMIZED | SDL_WINDOW_MINIMIZED))) {
        sc_screen_toggle_fullscreen(screen);
    }

    if (screen->req.start_fps_counter) {
        sc_fps_counter_start(&screen->fps_counter);
    }

    screen->window_shown = true;
    if (!screen->window_shown_early) sc_sdl_show_window(screen->window);
    sc_screen_update_content_rect(screen);
}

void
sc_screen_hide_window(struct sc_screen *screen) {
    sc_sdl_hide_window(screen->window);
    screen->window_shown = false;
}

void
sc_screen_interrupt(struct sc_screen *screen) {
    sc_fps_counter_interrupt(&screen->fps_counter);
}

static void
sc_screen_interrupt_disconnect(struct sc_screen *screen) {
    if (screen->disconnect_started) {
        sc_disconnect_interrupt(&screen->disconnect);
    }
}

void
sc_screen_join(struct sc_screen *screen) {
    sc_fps_counter_join(&screen->fps_counter);
    if (screen->disconnect_started) {
        sc_disconnect_join(&screen->disconnect);
    }
}

void
sc_screen_destroy(struct sc_screen *screen) {
#ifdef __APPLE__
    sc_relay_video_visibility_unwatch(screen->relay_video_visibility_observer);
#endif
    sc_relay_guard_stop_timer(screen);
#ifndef NDEBUG
    assert(!screen->open);
#endif
    if (screen->disconnect_started) {
        sc_disconnect_destroy(&screen->disconnect);
    }
    sc_texture_destroy(&screen->tex);
    av_frame_free(&screen->frame);
#ifdef SC_DISPLAY_FORCE_OPENGL_CORE_PROFILE
    SDL_GL_DestroyContext(screen->gl_context);
#endif
    #ifdef __APPLE__
    sc_relay_trackpad_remove(screen->window);
    sc_relay_titlebar_remove(screen->window);
    #endif
    SDL_DestroyRenderer(screen->renderer);
    SDL_DestroyWindow(screen->window);
    sc_fps_counter_destroy(&screen->fps_counter);
    sc_frame_buffer_destroy(&screen->fb);
    sc_mutex_destroy(&screen->mutex);

    SDL_Event event;
    while (sc_dequeue_event(SC_EVENT_RELAY_AWAIT_FRAME, &event)) free(event.user.data1);
    bool has_event =
        sc_dequeue_event(SC_EVENT_DISCONNECTED_ICON_LOADED, &event);
    if (has_event) {
        assert(event.type == SC_EVENT_DISCONNECTED_ICON_LOADED);
        // The event was posted, but not handled, the icon must be freed
        SDL_Surface *dangling_icon = event.user.data1;
        sc_icon_destroy(dangling_icon);
    }

    has_event = sc_dequeue_event(SC_EVENT_OPEN_WINDOW, &event);
    if (has_event) {
        assert(event.type == SC_EVENT_OPEN_WINDOW);
        // The event was posted, but not handled, the size must be freed
        struct sc_size * size = event.user.data1;
        free(size);
    }
}

static void
resize_for_content(struct sc_screen *screen, struct sc_size old_content_size,
                   struct sc_size new_content_size) {
    assert(screen->video);
    (void) old_content_size;
    assert(is_windowed(screen));
#ifdef __APPLE__
    // Fullscreen restoration and client rotation use the same picture plus
    // chrome calculation as physical rotation.
    if (!screen->flex_display && sc_relay_window_fit_content(screen->window,
            new_content_size.width, new_content_size.height)) return;
#endif

    struct sc_size target_size = new_content_size;
    if (!screen->flex_display) {
        struct sc_size window_size = sc_sdl_get_window_size(screen->window);
        // Physical rotation keeps the user's window scale even if the
        // encoder also changed resolution during the same frame.
        target_size = sc_relay_window_for_content(window_size, new_content_size);
    }
    target_size = get_optimal_size(target_size, new_content_size, true);
    set_aspect_ratio(screen, new_content_size);
    sc_sdl_set_window_size(screen->window, target_size);
}

static void
set_content_size(struct sc_screen *screen, struct sc_size new_content_size,
                 bool resize) {
    assert(screen->video);

    if (resize) {
        if (is_windowed(screen)) {
            resize_for_content(screen, screen->content_size, new_content_size);
        } else if (screen->flex_display) {
            // Force a display resize, the client cannot resize in fullscreen
            struct sc_size size = sc_sdl_get_window_size(screen->window);
            sc_screen_request_resize_display(screen, size.width, size.height);
        } else if (!screen->resize_pending) {
            // Store the windowed size to be able to compute the optimal size
            // once fullscreen/maximized/minimized are disabled
            screen->windowed_content_size = screen->content_size;
            screen->resize_pending = true;
        }
    }

    screen->content_size = new_content_size;
}

static void
apply_pending_resize(struct sc_screen *screen) {
    assert(screen->video);

    assert(is_windowed(screen));
    if (screen->resize_pending) {
        resize_for_content(screen, screen->windowed_content_size,
                                   screen->content_size);
        screen->resize_pending = false;
    }
}

void
sc_screen_set_orientation(struct sc_screen *screen,
                          enum sc_orientation orientation) {
    assert(screen->video);

    if (orientation == screen->orientation) {
        return;
    }

    struct sc_size new_content_size =
        get_oriented_size(screen->frame_size, orientation);

    set_content_size(screen, new_content_size, true);

    screen->orientation = orientation;
    LOGI("Display orientation set to %s", sc_orientation_get_name(orientation));

    sc_screen_render(screen, true);
}

static void
sc_screen_apply_frame_geometry(struct sc_screen *screen, bool can_resize) {
    struct sc_size new_frame_size = {screen->frame->width, screen->frame->height};
    if (screen->frame_size.width != new_frame_size.width
            || screen->frame_size.height != new_frame_size.height) {

        // frame dimension changed
        screen->frame_size = new_frame_size;

        struct sc_size new_content_size =
            get_oriented_size(new_frame_size, screen->orientation);

        if (screen->flex_display) {
            sc_screen_track_resize(screen, new_content_size);
        }

        // Adaptive pixel counts keep the window stable. Physical rotation
        // changes its aspect immediately on both local and Internet video.
        bool rotated = sc_relay_orientation_changed(screen->content_size,
                                                     new_content_size);
        bool cocoa_resized = false;
#ifdef __APPLE__
        if (rotated && !screen->flex_display && !screen->camera) {
            struct sc_size old_content_size = screen->content_size;
            // Cocoa fitting can synchronously render during the resize.
            screen->content_size = new_content_size;
            sc_screen_update_content_rect(screen);
            cocoa_resized = sc_relay_window_fit_content(screen->window,
                new_content_size.width, new_content_size.height);
            if (cocoa_resized) {
                screen->resize_pending = false;
            } else {
                screen->content_size = old_content_size;
            }
        }
#endif
        set_content_size(screen, new_content_size, !cocoa_resized
                         && (screen->flex_display ? can_resize : rotated));
        sc_screen_update_content_rect(screen);
    }

}

static bool
sc_screen_apply_frame(struct sc_screen *screen, bool can_resize) {
    assert(screen->video);
    assert(screen->window_shown);

    AVFrame *frame = screen->frame;
    struct sc_size new_frame_size = {frame->width, frame->height};

    if (!new_frame_size.width || !new_frame_size.height) {
        LOGE("Invalid frame size: %" PRIu32 "x%" PRIu32,
             new_frame_size.width, new_frame_size.height);
        return false;
    }

    bool drawn = false;
#ifdef __APPLE__
    if (frame->format == AV_PIX_FMT_VIDEOTOOLBOX) {
        const char *reason = "frame";
        drawn = sc_texture_set_from_pixel_buffer(&screen->tex, frame, &reason);
        if (drawn) {
            sc_relay_zero_copy_drawn();
        } else {
            // Unsupported renderers download future frames in the decoder.
            // Transient frame failures copy only this frame and retry the next.
            sc_relay_zero_copy_refuse(reason);
            AVFrame *copy = av_frame_alloc();
            if (!copy || sc_relay_videotoolbox_download(copy, frame) < 0) {
                av_frame_free(&copy);
                if (!screen->relay_texture_retrying) {
                    LOGW("Frame upload failed; retaining the last presented image");
                    screen->relay_texture_retrying = true;
                }
                return true;
            }
            av_frame_unref(frame);
            av_frame_move_ref(frame, copy);
            av_frame_free(&copy);
        }
    }
#endif
    if (!drawn && !sc_texture_set_from_frame(&screen->tex, frame)) {
        if (!screen->relay_texture_retrying) {
            LOGW("Frame upload failed; retaining the last presented image");
            screen->relay_texture_retrying = true;
        }
        // The next decoded frame may retry. Do not tear down capture, input or
        // the network because a local texture allocation/upload was transient.
        return true;
    }
    if (screen->relay_texture_retrying) {
        LOGI("Frame upload recovered");
        screen->relay_texture_retrying = false;
    }
    screen->relay_guard_geometry_pending = screen->relay_guard_phase
        && (screen->frame_size.width != new_frame_size.width || screen->frame_size.height != new_frame_size.height);
    screen->relay_guard_can_resize = can_resize;
    if (!screen->relay_guard_phase) sc_screen_apply_frame_geometry(screen, can_resize);

    sc_fps_counter_add_rendered_frame(&screen->fps_counter);
    ++screen->relay_frame_serial;
    sc_screen_render(screen, false);
    return true;
}

static bool
sc_screen_update_frame(struct sc_screen *screen) {
    assert(screen->video);

    if (screen->paused) {
        if (!screen->resume_frame) {
            screen->resume_frame = av_frame_alloc();
            if (!screen->resume_frame) {
                LOG_OOM();
                return false;
            }
        } else {
            av_frame_unref(screen->resume_frame);
        }
        sc_mutex_lock(&screen->mutex);
        sc_frame_buffer_consume(&screen->fb, screen->resume_frame);
        sc_mutex_unlock(&screen->mutex);
        return true;
    }

    av_frame_unref(screen->frame);
    sc_mutex_lock(&screen->mutex);
    sc_frame_buffer_consume(&screen->fb, screen->frame);
    // read with lock held
    bool can_resize = !screen->prevent_auto_resize;
    sc_mutex_unlock(&screen->mutex);
    return sc_screen_apply_frame(screen, can_resize);
}

static void relay_release_input(void *owner, const SDL_Event *event);

static void
sc_screen_apply_pause(struct sc_screen *screen, bool paused) {
    assert(screen->video);

    if (!paused && !screen->paused) {
        // nothing to do
        return;
    }

    if (screen->paused && screen->resume_frame) {
        // If display screen was paused, refresh the frame immediately, even if
        // the new state is also paused.
        av_frame_free(&screen->frame);
        screen->frame = screen->resume_frame;
        screen->resume_frame = NULL;
        bool ok = sc_screen_apply_frame(screen, true);
        if (!ok) {
            LOGE("Resume frame update failed");
        }
    }

    if (!paused) {
        LOGI("Display screen unpaused");
    } else if (!screen->paused) {
        LOGI("Display screen paused");
    } else {
        LOGI("Display screen re-paused");
    }

    sc_relay_set_input_paused(&screen->relay_inputs, &screen->paused, paused, relay_release_input, screen);
}

void
sc_screen_set_paused(struct sc_screen *screen, bool paused) {
    sc_screen_apply_pause(screen, sc_relay_pause_manual(&screen->relay_pause, paused));
}

void
sc_screen_set_host_hold(struct sc_screen *screen, bool held) {
    bool paused = sc_relay_pause_host(&screen->relay_pause, held || screen->disconnected);
    if (paused != screen->paused) sc_screen_apply_pause(screen, paused);
}

void
sc_screen_hold_disconnected(struct sc_screen *screen) {
    screen->disconnected = true;
    sc_screen_set_host_hold(screen, true);
    SDL_Event event = {.type = SC_EVENT_DEVICE_DISCONNECTED};
    sc_input_manager_handle_event(&screen->im, &event);
    screen->relay_guard_phase = 0;
    sc_relay_guard_stop_timer(screen);
    if (sc_screen_is_relative_mode(screen)) sc_mouse_capture_set_active(&screen->mc, false);
}

void
sc_screen_toggle_fullscreen(struct sc_screen *screen) {
    assert(screen->video);

    bool req_fullscreen =
        !(SDL_GetWindowFlags(screen->window) & SDL_WINDOW_FULLSCREEN);

    bool ok = SDL_SetWindowFullscreen(screen->window, req_fullscreen);
    if (!ok) {
        LOGW("Could not switch fullscreen mode: %s", SDL_GetError());
        return;
    }

    LOGD("Requested %s mode", req_fullscreen ? "fullscreen" : "windowed");
}

void
sc_screen_resize_to_fit(struct sc_screen *screen) {
    assert(screen->video);

    if (!is_windowed(screen)) {
        return;
    }

    if (screen->render_fit == SC_RENDER_FIT_STRETCHED) {
        // nothing to do
        return;
    }

    struct sc_size window_size = sc_sdl_get_window_size(screen->window);

    if (screen->render_fit == SC_RENDER_FIT_UNSCALED) {
        struct sc_size content_size = screen->content_size;
        set_aspect_ratio(screen, content_size);
        sc_sdl_set_window_size(screen->window, content_size);

        int32_t x_offset = 0;
        if (content_size.width < window_size.width) {
            x_offset = (window_size.width - content_size.width) / 2;
        }
        int32_t y_offset = 0;
        if (content_size.height < window_size.height) {
            y_offset = (window_size.height - content_size.height) / 2;
        }
        assert(x_offset >= 0 && y_offset >= 0);
        if (x_offset || y_offset) {
            struct sc_point pos = sc_sdl_get_window_position(screen->window);
            pos.x += x_offset;
            pos.y += y_offset;
            sc_sdl_set_window_position(screen->window, pos);
        }

        LOGD("Resized to content size: %ux%u", content_size.width,
                                               content_size.height);
        return;
    }

    assert(screen->render_fit == SC_RENDER_FIT_LETTERBOX);

    struct sc_point point = sc_sdl_get_window_position(screen->window);

    struct sc_size optimal_size =
        get_optimal_size(window_size, screen->content_size, false);

    // Center the window related to the device screen
    assert(optimal_size.width <= window_size.width);
    assert(optimal_size.height <= window_size.height);

    struct sc_point new_position = {
        .x = point.x + (window_size.width - optimal_size.width) / 2,
        .y = point.y + (window_size.height - optimal_size.height) / 2,
    };

    set_aspect_ratio(screen, screen->content_size);
    sc_sdl_set_window_size(screen->window, optimal_size);
    sc_sdl_set_window_position(screen->window, new_position);
    LOGD("Resized to optimal size: %ux%u", optimal_size.width,
                                           optimal_size.height);
}

void
sc_screen_resize_to_pixel_perfect(struct sc_screen *screen) {
    assert(screen->video);

    if (!is_windowed(screen)) {
        return;
    }

    struct sc_size content_size = screen->content_size;
    set_aspect_ratio(screen, content_size);
    sc_sdl_set_window_size(screen->window, content_size);
    LOGD("Resized to pixel-perfect: %ux%u", content_size.width,
                                            content_size.height);
}

static void
sc_disconnect_on_icon_loaded(struct sc_disconnect *d, SDL_Surface *icon,
                             void *userdata) {
    (void) d;
    (void) userdata;

    bool ok = sc_push_event_with_data(SC_EVENT_DISCONNECTED_ICON_LOADED, icon);
    if (!ok) {
        sc_icon_destroy(icon);
    }
}

static void
sc_disconnect_on_timeout(struct sc_disconnect *d, void *userdata) {
    (void) d;
    (void) userdata;

    bool ok = sc_push_event(SC_EVENT_DISCONNECTED_TIMEOUT);
    (void) ok; // ignore failure
}

static void relay_release_input(void *owner, const SDL_Event *event) {
    struct sc_screen *screen = owner;
    sc_input_manager_handle_event(&screen->im, event);
}

bool
sc_screen_event_is_for_window(struct sc_screen *screen, const SDL_Event *event) {
    SDL_WindowID id;
    if (event->type >= SDL_EVENT_WINDOW_FIRST && event->type <= SDL_EVENT_WINDOW_LAST) {
        id = event->window.windowID;
    } else {
        switch (event->type) {
            case SDL_EVENT_KEY_DOWN:
            case SDL_EVENT_KEY_UP: id = event->key.windowID; break;
            case SDL_EVENT_TEXT_INPUT: id = event->text.windowID; break;
            case SDL_EVENT_TEXT_EDITING: id = event->edit.windowID; break;
            case SDL_EVENT_TEXT_EDITING_CANDIDATES: id = event->edit_candidates.windowID; break;
            case SDL_EVENT_MOUSE_MOTION: id = event->motion.windowID; break;
            case SDL_EVENT_MOUSE_BUTTON_DOWN:
            case SDL_EVENT_MOUSE_BUTTON_UP: id = event->button.windowID; break;
            case SDL_EVENT_MOUSE_WHEEL: id = event->wheel.windowID; break;
            case SDL_EVENT_FINGER_DOWN:
            case SDL_EVENT_FINGER_UP:
            case SDL_EVENT_FINGER_MOTION:
            case SDL_EVENT_FINGER_CANCELED: id = event->tfinger.windowID; break;
            case SDL_EVENT_DROP_FILE:
            case SDL_EVENT_DROP_TEXT:
            case SDL_EVENT_DROP_BEGIN:
            case SDL_EVENT_DROP_COMPLETE:
            case SDL_EVENT_DROP_POSITION: id = event->drop.windowID; break;
            default: return true;
        }
    }
    return id && id == SDL_GetWindowID(screen->window);
}

void
sc_screen_handle_event(struct sc_screen *screen, const SDL_Event *event) {
    // Check before presentation gates, release tracking and mouse capture.
    if (!sc_screen_event_is_for_window(screen, event)) {
        return;
    }
    if (!screen->disconnected) {
        sc_relay_video_suspension_handle_event(&screen->relay_video_suspension, event);
    }
#ifdef __APPLE__
    if (event->type >= SDL_EVENT_KEY_DOWN && event->type <= SDL_EVENT_DROP_COMPLETE
            && !sc_relay_terminal(event) && sc_relay_titlebar_blocks_input(screen->window)) return;
#endif
    sc_relay_track(&screen->relay_inputs, event);
    switch (event->type) {
        case SDL_EVENT_WINDOW_FOCUS_LOST:
            // Cocoa may clear mouse focus before the eventual UP, making it
            // ownerless. End only this window's tracked inputs now; a later
            // ownerless release stays rejected and cannot hold the next click.
            sc_relay_cancel_inputs(&screen->relay_inputs, relay_release_input, screen);
            break; // retain the relative mouse capture handler's focus cleanup
        case SC_EVENT_RELAY_AWAIT_FRAME:
            if (event->user.data1) {
                sc_relay_frame_arm(&screen->relay_frame_evidence, event->user.data1, screen->relay_frame_serial);
                free(event->user.data1);
            }
            return;
        case SC_EVENT_RELAY_UI:
#ifdef __APPLE__
            sc_relay_titlebar_update(screen->window, event->user.data1);
            if (sc_relay_titlebar_blocks_input(screen->window))
                sc_relay_cancel_inputs(&screen->relay_inputs, relay_release_input, screen);
#endif
            free(event->user.data1);
            return;
        case SC_EVENT_RELAY_SHOW_WINDOW:
            SDL_ShowWindow(screen->window);
            if (SDL_GetWindowFlags(screen->window) & SDL_WINDOW_MINIMIZED) {
                SDL_RestoreWindow(screen->window);
            }
            SDL_RaiseWindow(screen->window);
#ifdef __APPLE__
            sc_relay_window_present(screen->window);
#endif
            return;
        case SC_EVENT_RELAY_GUARD_TICK:
            if (screen->relay_guard_phase) sc_screen_render(screen, false);
            return;
        case SC_EVENT_RELAY_GUARD: {
            struct sc_relay_guard_request *request = event->user.data1;
            if (!request) return;
            if (request->command == SC_RELAY_COMMAND_GUARD_HOLD
                    && screen->relay_first_frame_presented && screen->video
                    && !screen->disconnected) {
                memcpy(screen->relay_guard_token, request->token, 17);
                screen->relay_guard_phase = 1;
                screen->relay_guard_deadline = SDL_GetTicks() + SC_RELAY_MIRROR_GUARD_LEASE_MS;
                screen->relay_guard_frame = screen->relay_frame_serial;
                screen->relay_guard_sample_at = 0;
                screen->relay_guard_consecutive = 0;
                screen->relay_guard_black_reported = false;
                screen->relay_guard_content_presented = false;
                sc_relay_guard_stop_timer(screen);
                screen->relay_guard_timer = SDL_AddTimer(SC_RELAY_MIRROR_GUARD_TICK_MS, sc_relay_guard_tick, NULL);
                if (screen->relay_guard_timer) sc_relay_guard_receipt(screen, "held");
                else { screen->relay_guard_phase = 0; sc_relay_guard_receipt(screen, "expired"); }
            } else if (!strcmp(screen->relay_guard_token, request->token)) {
                if (request->command == SC_RELAY_COMMAND_GUARD_CONTENT
                        && screen->relay_guard_phase == 1 && screen->relay_guard_black_reported) {
                    screen->relay_guard_phase = 2;
                    screen->relay_guard_frame = screen->relay_frame_serial;
                    screen->relay_guard_consecutive = 0;
                    screen->relay_guard_sample_at = 0;
                } else if (request->command == SC_RELAY_COMMAND_GUARD_END) {
                    screen->relay_guard_phase = 0;
                    sc_relay_guard_stop_timer(screen);
                    screen->relay_guard_content_presented = false;
                    sc_screen_render(screen, false);
                }
            }
            free(request);
            return;
        }
        case SC_EVENT_OPEN_WINDOW: {
            struct sc_size *size = event->user.data1;
            assert(size);

            screen->frame_size = *size;
            free(size);
            screen->content_size = get_oriented_size(screen->frame_size,
                                                     screen->orientation);
            sc_screen_show_initial_window(screen);

            if (sc_screen_is_relative_mode(screen)) {
                // Capture mouse on start
                sc_mouse_capture_set_active(&screen->mc, true);
            }

            sc_screen_render(screen, false);
            return;
        }
        case SC_EVENT_NEW_FRAME: {
            bool ok = sc_screen_update_frame(screen);
            if (!ok) {
                LOGE("Frame update failed\n");
            }
            return;
        }
        case SDL_EVENT_WINDOW_EXPOSED:
            sc_screen_render(screen, true);
            return;
// If defined, then the actions are already performed by the event watcher
#ifndef CONTINUOUS_RESIZING_WORKAROUND
        case SDL_EVENT_WINDOW_RESIZED:
        case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
            sc_screen_on_resize(screen, &event->window);
            return;
#endif
        case SDL_EVENT_WINDOW_RESTORED:
            if (screen->video && is_windowed(screen)) {
                apply_pending_resize(screen);
                sc_screen_render(screen, true);
            }
            return;
        case SDL_EVENT_WINDOW_ENTER_FULLSCREEN:
            LOGD("Switched to fullscreen mode");
            assert(screen->video);
            return;
        case SDL_EVENT_WINDOW_LEAVE_FULLSCREEN:
            LOGD("Switched to windowed mode");
            assert(screen->video);
            if (is_windowed(screen)) {
                apply_pending_resize(screen);
                sc_screen_render(screen, true);
            }
            return;
        case SC_EVENT_DEVICE_DISCONNECTED:
            assert(!screen->disconnected);
            screen->disconnected = true;
            if (!screen->window_shown) {
                // No window open
                return;
            }

            sc_input_manager_handle_event(&screen->im, event);

            sc_texture_reset(&screen->tex);
            sc_screen_render(screen, true);

            sc_tick deadline = sc_tick_now() + SC_TICK_FROM_SEC(2);
            static const struct sc_disconnect_callbacks cbs = {
                .on_icon_loaded = sc_disconnect_on_icon_loaded,
                .on_timeout = sc_disconnect_on_timeout,
            };
            bool ok =
                sc_disconnect_start(&screen->disconnect, deadline, &cbs, NULL);
            if (ok) {
                screen->disconnect_started = true;
            }

            return;
    }

    if (!screen->disconnected && sc_screen_is_relative_mode(screen)
            && sc_mouse_capture_handle_event(&screen->mc, event)) {
        // The mouse capture handler consumed the event
        return;
    }

    sc_input_manager_handle_event(&screen->im, event);
}

void
sc_screen_handle_disconnection(struct sc_screen *screen) {
    if (!screen->window_shown) {
        // No window open, quit immediately
        return;
    }

    if (!screen->disconnect_started) {
        // If sc_disconnect_start() failed, quit immediately
        return;
    }

    SDL_Event event;
    while (SDL_WaitEvent(&event)) {
        if (!sc_screen_event_is_for_window(screen, &event)) {
            continue;
        }
        switch (event.type) {
            case SDL_EVENT_WINDOW_EXPOSED:
                sc_screen_render(screen, true);
                break;
            case SC_EVENT_DISCONNECTED_ICON_LOADED: {
                SDL_Surface *icon_disconnected = event.user.data1;
                assert(icon_disconnected);

                bool ok = sc_texture_set_from_surface(&screen->tex,
                                                      icon_disconnected);
                if (ok) {
                    screen->content_size.width = icon_disconnected->w;
                    screen->content_size.height = icon_disconnected->h;
                    sc_screen_render(screen, true);
                } else {
                    // not fatal
                    LOGE("Could not set disconnected icon");
                }

                sc_icon_destroy(icon_disconnected);
                break;
            }
            case SC_EVENT_DISCONNECTED_TIMEOUT:
                LOGD("Closing after device disconnection");
                return;
            case SC_EVENT_RELAY_PARENT_CLOSED:
                sc_screen_interrupt_disconnect(screen);
                return;
            case SDL_EVENT_QUIT:
                fputs("ANDROID_RELAY_WINDOW_CLOSED_V1\n", stderr);
                fflush(stderr);
                LOGD("User requested to quit");
                sc_screen_interrupt_disconnect(screen);
                return;
            default:
                sc_input_manager_handle_event(&screen->im, &event);
        }
    }
}

struct sc_point
sc_screen_convert_window_to_frame_coords(struct sc_screen *screen,
                                         float window_x, float window_y) {
    assert(screen->video);

    enum sc_orientation orientation = screen->orientation;

    int32_t w = screen->content_size.width;
    int32_t h = screen->content_size.height;

    // screen->rect must be initialized to avoid a division by zero
    assert(screen->rect.w && screen->rect.h);

    // Preserve fractional SDL points until mapping to a framebuffer pixel.
    // Use double for the calculation so the last inside point cannot round up
    // to width/height. Accepted drags outside the rectangle remain unclamped.
    int32_t x = ((double) window_x - screen->rect.x) * w / screen->rect.w;
    int32_t y = ((double) window_y - screen->rect.y) * h / screen->rect.h;

    struct sc_point result;
    switch (orientation) {
        case SC_ORIENTATION_0:
            result.x = x;
            result.y = y;
            break;
        case SC_ORIENTATION_90:
            result.x = y;
            result.y = w - 1 - x;
            break;
        case SC_ORIENTATION_180:
            result.x = w - 1 - x;
            result.y = h - 1 - y;
            break;
        case SC_ORIENTATION_270:
            result.x = h - 1 - y;
            result.y = x;
            break;
        case SC_ORIENTATION_FLIP_0:
            result.x = w - 1 - x;
            result.y = y;
            break;
        case SC_ORIENTATION_FLIP_90:
            result.x = h - 1 - y;
            result.y = w - 1 - x;
            break;
        case SC_ORIENTATION_FLIP_180:
            result.x = x;
            result.y = h - 1 - y;
            break;
        default:
            assert(orientation == SC_ORIENTATION_FLIP_270);
            result.x = y;
            result.y = x;
            break;
    }

    return result;
}
