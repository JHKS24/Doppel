#ifndef SC_RELAY_SECURE_BUTTONS_H
#define SC_RELAY_SECURE_BUTTONS_H

#include <math.h>
#include <stdbool.h>
#include <stdlib.h>

#include "options.h"
#include "relay_chrome_layout.h"
#include "relay_guard_sample.h"

#define SC_RELAY_DARK_SHARE 25
#define SC_RELAY_DARK_WHOLE_SHARE 90
#define SC_RELAY_DARK_RISE 15
#define SC_RELAY_DARK_STILL 3

struct sc_relay_share { double x, y, w, h; };

static inline bool
sc_relay_share_fits(double phone_w, double phone_h, double frame_w, double frame_h) {
    return phone_w > 0 && phone_h > 0 && frame_w > 0 && frame_h > 0
        && fabs(frame_w * phone_h - frame_h * phone_w) <= .03 * frame_h * phone_w;
}

static inline struct sc_relay_rect
sc_relay_share_rect(struct sc_relay_share s, enum sc_orientation orientation, struct sc_relay_rect picture) {
    const double left = s.x, top = s.y, right = 1 - s.x - s.w, bottom = 1 - s.y - s.h;
    struct sc_relay_share r = s;
    switch (orientation) {
        case SC_ORIENTATION_0: break;
        case SC_ORIENTATION_90: r = (struct sc_relay_share){bottom, left, s.h, s.w}; break;
        case SC_ORIENTATION_180: r = (struct sc_relay_share){right, bottom, s.w, s.h}; break;
        case SC_ORIENTATION_270: r = (struct sc_relay_share){top, right, s.h, s.w}; break;
        case SC_ORIENTATION_FLIP_0: r = (struct sc_relay_share){right, top, s.w, s.h}; break;
        case SC_ORIENTATION_FLIP_90: r = (struct sc_relay_share){bottom, right, s.h, s.w}; break;
        case SC_ORIENTATION_FLIP_180: r = (struct sc_relay_share){left, bottom, s.w, s.h}; break;
        case SC_ORIENTATION_FLIP_270: r = (struct sc_relay_share){top, left, s.h, s.w}; break;
    }
    return (struct sc_relay_rect){(float) (picture.x + r.x * picture.w), (float) (picture.y + r.y * picture.h),
                                  (float) (r.w * picture.w), (float) (r.h * picture.h)};
}

static inline int
sc_relay_black_percent(const AVFrame *f, const void *context) {
    const struct sc_relay_share *s = context;
    if (!f || (f->format != AV_PIX_FMT_YUV420P && f->format != AV_PIX_FMT_YUVJ420P && f->format != AV_PIX_FMT_NV12)
            || f->width <= 0 || f->height <= 0 || !f->data[0] || llabs((long long) f->linesize[0]) < f->width) return -1;
    const bool full = f->color_range == AVCOL_RANGE_JPEG || f->format == AV_PIX_FMT_YUVJ420P;
    const uint8_t limit = full ? 9 : 24;
    enum { COLUMNS = 32, ROWS = 24 };
    unsigned black = 0;
    for (int row = 0; row < ROWS; ++row) for (int column = 0; column < COLUMNS; ++column) {
        int x = (int) ((s->x + s->w * (column + .5) / COLUMNS) * f->width);
        int y = (int) ((s->y + s->h * (row + .5) / ROWS) * f->height);
        x = x < 0 ? 0 : x >= f->width ? f->width - 1 : x;
        y = y < 0 ? 0 : y >= f->height ? f->height - 1 : y;
        if (f->data[0][(ptrdiff_t) y * f->linesize[0] + x] <= limit) ++black;
    }
    return (int) (black * 100 / (COLUMNS * ROWS));
}

static inline int
sc_relay_black_share(const AVFrame *f, struct sc_relay_share area) {
    return sc_relay_frame_sample(f, sc_relay_black_percent, &area);
}

enum sc_relay_dark_news { SC_RELAY_DARK_SAME, SC_RELAY_DARK_LIT, SC_RELAY_DARK_PART, SC_RELAY_DARK_WHOLE };

struct sc_relay_dark {
    enum sc_relay_dark_news told;
    int share;
    int last;
};

static inline enum sc_relay_dark_news
sc_relay_dark_step(struct sc_relay_dark *dark, int share, bool *again) {
    const bool still = abs(share - dark->last) <= SC_RELAY_DARK_STILL;
    dark->last = share;
    *again = false;
    if (share < SC_RELAY_DARK_SHARE) {
        const bool was = dark->told == SC_RELAY_DARK_PART || dark->told == SC_RELAY_DARK_WHOLE;
        dark->told = SC_RELAY_DARK_LIT; dark->share = share;
        return was ? SC_RELAY_DARK_LIT : SC_RELAY_DARK_SAME;
    }
    if (!still) { *again = true; return SC_RELAY_DARK_SAME; }
    const enum sc_relay_dark_news now = share >= SC_RELAY_DARK_WHOLE_SHARE ? SC_RELAY_DARK_WHOLE : SC_RELAY_DARK_PART;
    const int gain = share - dark->share;
    const bool rose = gain > SC_RELAY_DARK_STILL && gain * 100 >= (100 - dark->share) * SC_RELAY_DARK_RISE;
    if (share < dark->share) dark->share = share;
    if (dark->told == now && !rose) return SC_RELAY_DARK_SAME;
    dark->told = now; dark->share = share;
    return now;
}

#endif
