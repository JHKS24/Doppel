#ifndef SC_RELAY_CHROME_LAYOUT_H
#define SC_RELAY_CHROME_LAYOUT_H
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "relay_mirror_policy.h"
#include "relay_v4_layout.h"

enum sc_relay_style { SC_RELAY_STYLE_TOOLBAR, SC_RELAY_STYLE_EDGE, SC_RELAY_STYLE_DEVICE_FRAME, SC_RELAY_STYLE_V4 };
enum sc_relay_place { SC_RELAY_PLACE_TOP, SC_RELAY_PLACE_BOTTOM, SC_RELAY_PLACE_LEFT, SC_RELAY_PLACE_RIGHT, SC_RELAY_PLACE_FLOAT,
                      SC_RELAY_PLACE_NONE = -1 };
enum sc_relay_nav { SC_RELAY_NAV_THREE, SC_RELAY_NAV_GESTURE };
enum sc_relay_camera { SC_RELAY_CAMERA_AUTO, SC_RELAY_CAMERA_TOP, SC_RELAY_CAMERA_LEFT, SC_RELAY_CAMERA_NONE };
enum sc_relay_bezel { SC_RELAY_BEZEL_AUTO, SC_RELAY_BEZEL_BLACK, SC_RELAY_BEZEL_SILVER };
enum sc_relay_drawer { SC_RELAY_DRAWER_AUTO, SC_RELAY_DRAWER_LEFT, SC_RELAY_DRAWER_RIGHT };

#define SC_RELAY_BAR_THICKNESS SC_RELAY_MIRROR_TOOLBAR_HEIGHT
#define SC_RELAY_BEZEL_WIDTH 12
#define SC_RELAY_CHIN_THREE 28
#define SC_RELAY_CHIN_GESTURE 18

struct sc_relay_chrome {
    enum sc_relay_style style;
    enum sc_relay_place placement;
    int landscape_placement;
    double float_x, float_y;
    bool edge_auto_hide;
    double edge_delay;
    enum sc_relay_place edge;
    enum sc_relay_nav nav;
    bool side_buttons;
    enum sc_relay_camera camera;
    enum sc_relay_bezel bezel;
    enum sc_relay_drawer drawer;
    struct sc_relay_v4_look v4;
};

struct sc_relay_insets { float top, bottom, left, right; };

static inline void sc_relay_chrome_default(struct sc_relay_chrome *c) {
    *c = (struct sc_relay_chrome){
        .style = SC_RELAY_STYLE_TOOLBAR, .placement = SC_RELAY_PLACE_TOP, .landscape_placement = SC_RELAY_PLACE_NONE,
        .float_x = 0.5, .float_y = 0.92, .edge_auto_hide = true, .edge_delay = 0.2, .edge = SC_RELAY_PLACE_BOTTOM,
        .nav = SC_RELAY_NAV_THREE, .side_buttons = true, .camera = SC_RELAY_CAMERA_AUTO, .bezel = SC_RELAY_BEZEL_AUTO,
        .drawer = SC_RELAY_DRAWER_AUTO,
    };
    sc_relay_v4_default(&c->v4);
}

static inline const char *sc_relay_place_name(int place) {
    switch (place) {
        case SC_RELAY_PLACE_TOP: return "top"; case SC_RELAY_PLACE_BOTTOM: return "bottom";
        case SC_RELAY_PLACE_LEFT: return "left"; case SC_RELAY_PLACE_RIGHT: return "right";
        case SC_RELAY_PLACE_FLOAT: return "float"; default: return "-";
    }
}
static inline int sc_relay_place_from(const char *s, size_t n, bool allow_float) {
    static const char *const names[] = {"top", "bottom", "left", "right", "float"};
    for (int i = 0; i < (allow_float ? 5 : 4); ++i) if (strlen(names[i]) == n && !strncmp(names[i], s, n)) return i;
    return SC_RELAY_PLACE_NONE;
}
static inline bool sc_relay_word(const char *s, size_t n, const char *w) { return strlen(w) == n && !strncmp(s, w, n); }

static inline bool sc_relay_chrome_parse(const char *text, struct sc_relay_chrome *c) {
    sc_relay_chrome_default(c);
    if (!text || !*text) return false;
    const char *p = text;
    while (*p) {
        const char *end = strchr(p, ';'); size_t len = end ? (size_t)(end - p) : strlen(p);
        const char *eq = memchr(p, '=', len);
        if (eq) {
            size_t kn = (size_t)(eq - p); const char *v = eq + 1; size_t vn = len - kn - 1;
            if (sc_relay_word(p, kn, "style")) {
                if (sc_relay_word(v, vn, "toolbar")) c->style = SC_RELAY_STYLE_TOOLBAR;
                else if (sc_relay_word(v, vn, "edge")) c->style = SC_RELAY_STYLE_EDGE;
                else if (sc_relay_word(v, vn, "deviceFrame")) c->style = SC_RELAY_STYLE_DEVICE_FRAME;
                else if (sc_relay_word(v, vn, "v4")) c->style = SC_RELAY_STYLE_V4;
            } else if (sc_relay_word(p, kn, "placement")) {
                int place = sc_relay_place_from(v, vn, true); if (place != SC_RELAY_PLACE_NONE) c->placement = (enum sc_relay_place)place;
            } else if (sc_relay_word(p, kn, "landscape")) {
                c->landscape_placement = sc_relay_place_from(v, vn, true);
            } else if (sc_relay_word(p, kn, "float")) {
                char buf[64]; if (vn < sizeof buf) {
                    memcpy(buf, v, vn); buf[vn] = 0; char *comma = strchr(buf, ',');
                    if (comma) { *comma = 0; double x = atof(buf), y = atof(comma + 1);
                        c->float_x = x < 0 ? 0 : x > 1 ? 1 : x; c->float_y = y < 0 ? 0 : y > 1 ? 1 : y; }
                }
            } else if (sc_relay_word(p, kn, "edge")) {
                char buf[64]; if (vn < sizeof buf) {
                    memcpy(buf, v, vn); buf[vn] = 0;
                    char *a = buf, *b = strchr(a, ','); char *d = NULL, *e = NULL;
                    if (b) { *b++ = 0; d = b; e = strchr(d, ','); if (e) *e++ = 0; }
                    if (a[0] == '0' || a[0] == '1') c->edge_auto_hide = a[0] == '1';
                    if (d) { double delay = atof(d); c->edge_delay = delay < 0 ? 0 : delay > 1 ? 1 : delay; }
                    if (e) { int place = sc_relay_place_from(e, strlen(e), false); if (place != SC_RELAY_PLACE_NONE) c->edge = (enum sc_relay_place)place; }
                }
            } else if (sc_relay_word(p, kn, "frame")) {
                char buf[64]; if (vn < sizeof buf) {
                    memcpy(buf, v, vn); buf[vn] = 0; char *f[4] = {buf, NULL, NULL, NULL};
                    for (int i = 1; i < 4; ++i) { char *q = strchr(f[i - 1], ','); if (!q) break; *q = 0; f[i] = q + 1; }
                    if (f[0]) { if (!strcmp(f[0], "gesture")) c->nav = SC_RELAY_NAV_GESTURE; else if (!strcmp(f[0], "threeButton")) c->nav = SC_RELAY_NAV_THREE; }
                    if (f[1] && (f[1][0] == '0' || f[1][0] == '1')) c->side_buttons = f[1][0] == '1';
                    if (f[2]) { if (!strcmp(f[2], "top")) c->camera = SC_RELAY_CAMERA_TOP; else if (!strcmp(f[2], "left")) c->camera = SC_RELAY_CAMERA_LEFT;
                                else if (!strcmp(f[2], "none")) c->camera = SC_RELAY_CAMERA_NONE; else if (!strcmp(f[2], "auto")) c->camera = SC_RELAY_CAMERA_AUTO; }
                    if (f[3]) { if (!strcmp(f[3], "black")) c->bezel = SC_RELAY_BEZEL_BLACK; else if (!strcmp(f[3], "silver")) c->bezel = SC_RELAY_BEZEL_SILVER;
                                else if (!strcmp(f[3], "auto")) c->bezel = SC_RELAY_BEZEL_AUTO; }
                }
            } else if (sc_relay_word(p, kn, "v4")) {
                char buf[512]; if (vn < sizeof buf) { memcpy(buf, v, vn); buf[vn] = 0; sc_relay_v4_parse(buf, &c->v4); }
            } else if (sc_relay_word(p, kn, "drawer")) {
                if (sc_relay_word(v, vn, "left")) c->drawer = SC_RELAY_DRAWER_LEFT;
                else if (sc_relay_word(v, vn, "right")) c->drawer = SC_RELAY_DRAWER_RIGHT;
                else if (sc_relay_word(v, vn, "auto")) c->drawer = SC_RELAY_DRAWER_AUTO;
            }
        }
        if (!end) break;
        p = end + 1;
    }
    return true;
}

static inline void sc_relay_chrome_format(const struct sc_relay_chrome *c, char *out, size_t size) {
    static const char *const style[] = {"toolbar", "edge", "deviceFrame", "v4"};
    static const char *const camera[] = {"auto", "top", "left", "none"};
    static const char *const bezel[] = {"auto", "black", "silver"};
    static const char *const drawer[] = {"auto", "left", "right"};
    snprintf(out, size, "style=%s;placement=%s;landscape=%s;float=%g,%g;edge=%d,%g,%s;frame=%s,%d,%s,%s;drawer=%s",
        style[c->style], sc_relay_place_name(c->placement), sc_relay_place_name(c->landscape_placement),
        c->float_x, c->float_y, c->edge_auto_hide ? 1 : 0, c->edge_delay, sc_relay_place_name(c->edge),
        c->nav == SC_RELAY_NAV_GESTURE ? "gesture" : "threeButton", c->side_buttons ? 1 : 0, camera[c->camera], bezel[c->bezel],
        drawer[c->drawer]);
    if (c->style == SC_RELAY_STYLE_V4) {
        size_t used = strlen(out);
        if (used + 4 < size) { memcpy(out + used, ";v4=", 5); sc_relay_v4_format(&c->v4, out + used + 4, size - used - 4); }
    }
}

static inline int sc_relay_chrome_bar(const struct sc_relay_chrome *c, bool landscape) {
    if (c->style != SC_RELAY_STYLE_TOOLBAR) return SC_RELAY_PLACE_NONE;
    return landscape && c->landscape_placement != SC_RELAY_PLACE_NONE ? c->landscape_placement : c->placement;
}

static inline float sc_relay_chrome_chin(const struct sc_relay_chrome *c) {
    return c->nav == SC_RELAY_NAV_THREE ? SC_RELAY_CHIN_THREE : SC_RELAY_CHIN_GESTURE;
}

static inline struct sc_relay_insets sc_relay_chrome_insets(const struct sc_relay_chrome *c, bool landscape) {
    struct sc_relay_insets in = {0, 0, 0, 0};
    switch (c->style) {
        case SC_RELAY_STYLE_EDGE: break;
        case SC_RELAY_STYLE_V4: in.bottom = SC_RELAY_V4_STRIP; break;
        case SC_RELAY_STYLE_DEVICE_FRAME:
            in = (struct sc_relay_insets){SC_RELAY_BEZEL_WIDTH, SC_RELAY_BEZEL_WIDTH, SC_RELAY_BEZEL_WIDTH, SC_RELAY_BEZEL_WIDTH};
            if (landscape) in.right += sc_relay_chrome_chin(c); else in.bottom += sc_relay_chrome_chin(c);
            break;
        case SC_RELAY_STYLE_TOOLBAR:
            switch (sc_relay_chrome_bar(c, landscape)) {
                case SC_RELAY_PLACE_BOTTOM: in.bottom = SC_RELAY_BAR_THICKNESS; break;
                case SC_RELAY_PLACE_LEFT: in.left = SC_RELAY_BAR_THICKNESS; break;
                case SC_RELAY_PLACE_RIGHT: in.right = SC_RELAY_BAR_THICKNESS; break;
                default: break;
            }
            break;
    }
    return in;
}

static inline void sc_relay_chrome_store_name(const char *given, const char *fallback, char *out, size_t size) {
    static const char prefix[] = "local.androidrelay.";
    bool ok = given && strlen(given) < size && strlen(given) < 128 && !strncmp(given, prefix, sizeof prefix - 1)
        && strlen(given) > sizeof prefix - 1;
    for (const char *p = given; ok && *p; ++p) {
        char ch = *p;
        ok = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '-';
    }
    snprintf(out, size, "%s", ok ? given : fallback);
}


struct sc_relay_rect { float x, y, w, h; };

static inline struct sc_relay_rect sc_relay_letterbox(uint32_t w, uint32_t h, uint32_t content_w, uint32_t content_h) {
    struct sc_relay_rect r = {0, 0, (float) w, (float) h};
    if (!content_w || !content_h) return r;
    if (h == (uint64_t) w * content_h / content_w || w == (uint64_t) h * content_w / content_h) return r;
    bool keep_width = (uint64_t) content_w * h > (uint64_t) content_h * w;
    if (keep_width) { r.h = (float) w * content_h / content_w; r.y = (h - r.h) / 2.f; }
    else { r.w = (float) h * content_w / content_h; r.x = (w - r.w) / 2.f; }
    return r;
}

static inline void sc_relay_area(uint32_t window_w, uint32_t window_h, struct sc_relay_insets in, uint32_t *w, uint32_t *h) {
    float aw = (float) window_w - in.left - in.right, ah = (float) window_h - in.top - in.bottom;
    *w = aw >= 1 ? (uint32_t) aw : window_w;
    *h = ah >= 1 ? (uint32_t) ah : window_h;
}

static inline struct sc_relay_rect sc_relay_picture_rect(uint32_t window_w, uint32_t window_h, struct sc_relay_insets in,
                                                         uint32_t content_w, uint32_t content_h) {
    uint32_t aw, ah; sc_relay_area(window_w, window_h, in, &aw, &ah);
    struct sc_relay_rect r = sc_relay_letterbox(aw, ah, content_w, content_h);
    r.x += in.left; r.y += in.top;
    return r;
}

static inline float sc_relay_total_aspect(uint32_t window_w, uint32_t window_h, struct sc_relay_insets in,
                                          uint32_t content_w, uint32_t content_h) {
    struct sc_relay_rect r = sc_relay_picture_rect(window_w, window_h, in, content_w, content_h);
    float h = r.h + in.top + in.bottom;
    return h > 0 ? (r.w + in.left + in.right) / h : (float) content_w / (content_h ? content_h : 1);
}

static inline void sc_relay_window_to_content(struct sc_relay_rect r, uint32_t content_w, uint32_t content_h,
                                              int32_t x, int32_t y, int32_t *out_x, int32_t *out_y) {
    *out_x = (int32_t) ((int64_t) (x - r.x) * content_w / r.w);
    *out_y = (int32_t) ((int64_t) (y - r.y) * content_h / r.h);
}

static inline void sc_relay_window_with_insets(struct sc_relay_insets in, uint32_t content_w, uint32_t content_h,
                                               uint32_t *window_w, uint32_t *window_h) {
    *window_w = content_w + (uint32_t) (in.left + in.right);
    *window_h = content_h + (uint32_t) (in.top + in.bottom);
}

static inline struct sc_relay_rect sc_relay_float_frame(double fx, double fy, float window_w, float window_h, float bar_w, float bar_h) {
    struct sc_relay_rect r = {(float) (window_w * fx - bar_w / 2), (float) (window_h * (1 - fy) - bar_h / 2), bar_w, bar_h};
    float max_x = window_w - bar_w > 0 ? window_w - bar_w : 0, max_y = window_h - bar_h > 0 ? window_h - bar_h : 0;
    r.x = r.x < 0 ? 0 : r.x > max_x ? max_x : r.x;
    r.y = r.y < 0 ? 0 : r.y > max_y ? max_y : r.y;
    return r;
}
static inline void sc_relay_float_origin(struct sc_relay_rect bar, float window_w, float window_h, double *fx, double *fy) {
    *fx = window_w > 0 ? (bar.x + bar.w / 2) / window_w : 0.5;
    *fy = window_h > 0 ? 1 - (bar.y + bar.h / 2) / window_h : 0.92;
}


enum sc_relay_edge_event { SC_RELAY_EDGE_ENTER_STRIP, SC_RELAY_EDGE_EXIT_STRIP, SC_RELAY_EDGE_ENTER_BAR, SC_RELAY_EDGE_EXIT_BAR,
                           SC_RELAY_EDGE_DELAY_ELAPSED };
enum sc_relay_edge_action { SC_RELAY_EDGE_NONE, SC_RELAY_EDGE_SCHEDULE_SHOW, SC_RELAY_EDGE_SCHEDULE_HIDE, SC_RELAY_EDGE_CANCEL };
struct sc_relay_edge_state { bool visible, in_strip, in_bar; };

static inline struct sc_relay_edge_state sc_relay_edge_init(bool auto_hide) { return (struct sc_relay_edge_state){!auto_hide, false, false}; }

static inline enum sc_relay_edge_action sc_relay_edge_apply(struct sc_relay_edge_state *s, enum sc_relay_edge_event e, bool auto_hide) {
    if (!auto_hide) { s->visible = true; return SC_RELAY_EDGE_NONE; }
    switch (e) {
        case SC_RELAY_EDGE_ENTER_STRIP: s->in_strip = true; return s->visible ? SC_RELAY_EDGE_CANCEL : SC_RELAY_EDGE_SCHEDULE_SHOW;
        case SC_RELAY_EDGE_EXIT_STRIP: s->in_strip = false; if (!s->visible) return SC_RELAY_EDGE_CANCEL;
            return s->in_bar ? SC_RELAY_EDGE_NONE : SC_RELAY_EDGE_SCHEDULE_HIDE;
        case SC_RELAY_EDGE_ENTER_BAR: s->in_bar = true; return SC_RELAY_EDGE_CANCEL;
        case SC_RELAY_EDGE_EXIT_BAR: s->in_bar = false;
            return s->visible && !s->in_strip ? SC_RELAY_EDGE_SCHEDULE_HIDE : SC_RELAY_EDGE_NONE;
        case SC_RELAY_EDGE_DELAY_ELAPSED:
            if (!s->visible && s->in_strip) s->visible = true;
            else if (s->visible && !s->in_strip && !s->in_bar) s->visible = false;
            return SC_RELAY_EDGE_NONE;
    }
    return SC_RELAY_EDGE_NONE;
}
#endif
