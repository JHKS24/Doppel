#ifndef SC_RELAY_V4_LAYOUT_H
#define SC_RELAY_V4_LAYOUT_H
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#define SC_RELAY_V4_STRIP 34
#define SC_RELAY_V4_GAP 6
#define SC_RELAY_V4_SPACER 8
#define SC_RELAY_V4_NAME_MIN 56

enum sc_relay_v4_width { SC_RELAY_V4_NARROW, SC_RELAY_V4_NORMAL, SC_RELAY_V4_WIDE };
enum sc_relay_v4_mode { SC_RELAY_V4_ICON, SC_RELAY_V4_TEXT, SC_RELAY_V4_BOTH };
enum sc_relay_v4_bar { SC_RELAY_V4_TITLE, SC_RELAY_V4_TOOLS, SC_RELAY_V4_NAV, SC_RELAY_V4_BAR_COUNT };
enum { SC_RELAY_V4_NAME, SC_RELAY_V4_LINK, SC_RELAY_V4_FPS };
enum { SC_RELAY_V4_COVER, SC_RELAY_V4_ROTATE, SC_RELAY_V4_SHOT, SC_RELAY_V4_DRAWER, SC_RELAY_V4_MORE };
enum { SC_RELAY_V4_BACK, SC_RELAY_V4_HOME, SC_RELAY_V4_RECENTS };
#define SC_RELAY_V4_MAX_ITEMS 5

static const int sc_relay_v4_counts[SC_RELAY_V4_BAR_COUNT] = {3, 5, 3};
static const char *const sc_relay_v4_bar_names[SC_RELAY_V4_BAR_COUNT] = {"title", "tools", "nav"};
static const char *const sc_relay_v4_names[SC_RELAY_V4_BAR_COUNT][SC_RELAY_V4_MAX_ITEMS] = {
    {"name", "link", "fps", NULL, NULL}, {"cover", "rotate", "shot", "drawer", "more"}, {"back", "home", "recents", NULL, NULL}};
static const char *const sc_relay_v4_width_names[3] = {"narrow", "normal", "wide"};
static const char sc_relay_v4_mode_letters[3] = {'i', 't', 'b'};

struct sc_relay_v4_entry { int item; bool shown; enum sc_relay_v4_mode mode; };
struct sc_relay_v4_look {
    enum sc_relay_v4_width top, bottom;
    bool hint;
    struct sc_relay_v4_entry bars[SC_RELAY_V4_BAR_COUNT][SC_RELAY_V4_MAX_ITEMS];
};

static inline bool sc_relay_v4_required(int bar, int item) { return bar == SC_RELAY_V4_TOOLS && item == SC_RELAY_V4_MORE; }

static inline struct sc_relay_v4_entry sc_relay_v4_default_entry(int bar, int item) {
    struct sc_relay_v4_entry e = {item, true, SC_RELAY_V4_ICON};
    if (bar == SC_RELAY_V4_TITLE) {
        e.mode = item == SC_RELAY_V4_LINK ? SC_RELAY_V4_ICON : SC_RELAY_V4_TEXT;
        e.shown = item != SC_RELAY_V4_FPS;
    }
    return e;
}

static inline void sc_relay_v4_default(struct sc_relay_v4_look *look) {
    memset(look, 0, sizeof *look);
    look->top = SC_RELAY_V4_NORMAL; look->bottom = SC_RELAY_V4_NORMAL; look->hint = true;
    for (int bar = 0; bar < SC_RELAY_V4_BAR_COUNT; ++bar)
        for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) look->bars[bar][i] = sc_relay_v4_default_entry(bar, i);
}

static inline bool sc_relay_v4_same(const char *s, size_t n, const char *w) { return w && strlen(w) == n && !strncmp(s, w, n); }

static inline int sc_relay_v4_item_from(int bar, const char *s, size_t n) {
    for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) if (sc_relay_v4_same(s, n, sc_relay_v4_names[bar][i])) return i;
    return -1;
}

static inline void sc_relay_v4_parse_bar(struct sc_relay_v4_look *look, int bar, const char *s, size_t n) {
    struct sc_relay_v4_entry result[SC_RELAY_V4_MAX_ITEMS]; bool seen[SC_RELAY_V4_MAX_ITEMS] = {false}; int count = 0;
    const char *p = s, *stop = s + n;
    while (p < stop) {
        const char *end = memchr(p, '+', (size_t)(stop - p)); if (!end) end = stop;
        size_t len = (size_t)(end - p);
        if (len >= 5 && p[len - 4] == '.' && p[len - 2] == '.' && (p[len - 3] == '0' || p[len - 3] == '1')) {
            int item = sc_relay_v4_item_from(bar, p, len - 4);
            const char *m = memchr(sc_relay_v4_mode_letters, p[len - 1], 3);
            if (item >= 0 && !seen[item] && m) {
                seen[item] = true;
                result[count++] = (struct sc_relay_v4_entry){item, p[len - 3] == '1', (enum sc_relay_v4_mode)(m - sc_relay_v4_mode_letters)};
            }
        }
        p = end + 1;
    }
    for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) if (!seen[i]) result[count++] = sc_relay_v4_default_entry(bar, i);
    for (int i = 0; i < count; ++i) {
        if (sc_relay_v4_required(bar, result[i].item)) result[i].shown = true;
        look->bars[bar][i] = result[i];
    }
}

static inline bool sc_relay_v4_parse(const char *text, struct sc_relay_v4_look *look) {
    sc_relay_v4_default(look);
    if (!text || !*text) return false;
    const char *p = text;
    while (*p) {
        const char *end = strchr(p, '|'); size_t len = end ? (size_t)(end - p) : strlen(p);
        const char *colon = memchr(p, ':', len);
        if (colon) {
            size_t kn = (size_t)(colon - p); const char *v = colon + 1; size_t vn = len - kn - 1;
            if (sc_relay_v4_same(p, kn, "top") || sc_relay_v4_same(p, kn, "bottom")) {
                for (int w = 0; w < 3; ++w) if (sc_relay_v4_same(v, vn, sc_relay_v4_width_names[w])) {
                    if (*p == 't') look->top = (enum sc_relay_v4_width)w; else look->bottom = (enum sc_relay_v4_width)w;
                }
            } else if (sc_relay_v4_same(p, kn, "hint")) {
                if (vn == 1 && (*v == '0' || *v == '1')) look->hint = *v == '1';
            } else {
                for (int bar = 0; bar < SC_RELAY_V4_BAR_COUNT; ++bar)
                    if (sc_relay_v4_same(p, kn, sc_relay_v4_bar_names[bar])) sc_relay_v4_parse_bar(look, bar, v, vn);
            }
        }
        if (!end) break;
        p = end + 1;
    }
    return true;
}

static inline void sc_relay_v4_format(const struct sc_relay_v4_look *look, char *out, size_t size) {
    size_t used = 0; if (size) out[0] = 0;
#define SC_RELAY_V4_PUT(...) do { int n_ = snprintf(out + used, size - used, __VA_ARGS__); \
        if (n_ < 0 || (size_t)n_ >= size - used) return; used += (size_t)n_; } while (0)
    SC_RELAY_V4_PUT("top:%s|bottom:%s|hint:%d", sc_relay_v4_width_names[look->top], sc_relay_v4_width_names[look->bottom], look->hint ? 1 : 0);
    for (int bar = 0; bar < SC_RELAY_V4_BAR_COUNT; ++bar) {
        SC_RELAY_V4_PUT("|%s:", sc_relay_v4_bar_names[bar]);
        for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) {
            const struct sc_relay_v4_entry *e = &look->bars[bar][i];
            SC_RELAY_V4_PUT("%s%s.%d.%c", i ? "+" : "", sc_relay_v4_names[bar][e->item], e->shown ? 1 : 0, sc_relay_v4_mode_letters[e->mode]);
        }
    }
#undef SC_RELAY_V4_PUT
}

static inline int sc_relay_v4_index(const struct sc_relay_v4_look *look, int bar, int item) {
    for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) if (look->bars[bar][i].item == item) return i;
    return -1;
}
static inline const struct sc_relay_v4_entry *sc_relay_v4_entry_of(const struct sc_relay_v4_look *look, int bar, int item) {
    int at = sc_relay_v4_index(look, bar, item); return at < 0 ? NULL : &look->bars[bar][at];
}
static inline bool sc_relay_v4_shown(const struct sc_relay_v4_look *look, int bar, int item) {
    const struct sc_relay_v4_entry *e = sc_relay_v4_entry_of(look, bar, item); return e && e->shown;
}

static inline bool sc_relay_v4_move(struct sc_relay_v4_look *look, int bar, int item, int step) {
    int at = sc_relay_v4_index(look, bar, item), to = at + step;
    if (at < 0 || (step != -1 && step != 1) || to < 0 || to >= sc_relay_v4_counts[bar]) return false;
    struct sc_relay_v4_entry t = look->bars[bar][at]; look->bars[bar][at] = look->bars[bar][to]; look->bars[bar][to] = t;
    return true;
}
static inline bool sc_relay_v4_set_shown(struct sc_relay_v4_look *look, int bar, int item, bool shown) {
    int at = sc_relay_v4_index(look, bar, item);
    if (at < 0 || look->bars[bar][at].shown == shown || (!shown && sc_relay_v4_required(bar, item))) return false;
    look->bars[bar][at].shown = shown; return true;
}
static inline bool sc_relay_v4_set_mode(struct sc_relay_v4_look *look, int bar, int item, enum sc_relay_v4_mode mode) {
    int at = sc_relay_v4_index(look, bar, item);
    if (at < 0 || look->bars[bar][at].mode == mode) return false;
    look->bars[bar][at].mode = mode; return true;
}

static inline float sc_relay_v4_tool_box(enum sc_relay_v4_width w) { return w == SC_RELAY_V4_NARROW ? 24 : w == SC_RELAY_V4_WIDE ? 38 : 30; }
static inline float sc_relay_v4_nav_slot(enum sc_relay_v4_width w) { return w == SC_RELAY_V4_NARROW ? 44 : w == SC_RELAY_V4_WIDE ? 92 : 64; }

static inline float sc_relay_v4_button_width(float box, enum sc_relay_v4_mode mode, float text) {
    if (mode == SC_RELAY_V4_ICON) return box;
    float label = text + 2 * SC_RELAY_V4_GAP;
    float width = mode == SC_RELAY_V4_TEXT ? label : box + text + SC_RELAY_V4_GAP;
    return width < box ? box : width;
}

static const int sc_relay_v4_collapse_order[3] = {SC_RELAY_V4_SHOT, SC_RELAY_V4_ROTATE, SC_RELAY_V4_DRAWER};

struct sc_relay_v4_title_fit {
    float tool_icon_width;
    float name;
    bool tool_in_bar[SC_RELAY_V4_MAX_ITEMS];
    bool fps;
    enum sc_relay_v4_mode link_mode;
    bool link;
};

static inline float sc_relay_v4_title_need(const struct sc_relay_v4_title_fit *f, float name, float link, float fps,
                                           const float tool[SC_RELAY_V4_MAX_ITEMS]) {
    float total = 0; int n = 0;
    if (name >= 0) { total += name; ++n; }
    if (f->link) { total += link; ++n; }
    if (f->fps) { total += fps; ++n; }
    float tools = 0; int tn = 0;
    for (int i = 0; i < SC_RELAY_V4_MAX_ITEMS; ++i) if (f->tool_in_bar[i]) {
        tools += f->tool_icon_width > 0 ? f->tool_icon_width : tool[i];
        ++tn;
    }
    total += tools;
    if (n > 1) total += (float)(n - 1) * SC_RELAY_V4_GAP;
    if (tn > 1) total += (float)(tn - 1) * 2;
    if (n && tn) total += SC_RELAY_V4_SPACER;
    return total;
}

static inline struct sc_relay_v4_title_fit sc_relay_v4_fit_title(const struct sc_relay_v4_look *look, float available,
        float name_text, float link_full, float link_icon, float fps_text, const float tool[SC_RELAY_V4_MAX_ITEMS]) {
    struct sc_relay_v4_title_fit f; memset(&f, 0, sizeof f);
    const struct sc_relay_v4_entry *link = sc_relay_v4_entry_of(look, SC_RELAY_V4_TITLE, SC_RELAY_V4_LINK);
    f.link = link && link->shown; f.link_mode = link ? link->mode : SC_RELAY_V4_BOTH;
    f.fps = sc_relay_v4_shown(look, SC_RELAY_V4_TITLE, SC_RELAY_V4_FPS);
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_TOOLS]; ++i) f.tool_in_bar[i] = sc_relay_v4_shown(look, SC_RELAY_V4_TOOLS, i);
    bool name_shown = sc_relay_v4_shown(look, SC_RELAY_V4_TITLE, SC_RELAY_V4_NAME) && name_text > 0;
    float name_min = name_text < SC_RELAY_V4_NAME_MIN ? name_text : SC_RELAY_V4_NAME_MIN;
    if (!name_shown) name_text = name_min = 0;
    float rest = available - sc_relay_v4_title_need(&f, name_shown ? 0 : -1, link_full, fps_text, tool);
    if (!name_shown) { if (rest >= 0) return f; }
    else if (rest >= name_min) { f.name = rest < name_text ? rest : name_text; return f; }
    for (int k = 0; k < 3; ++k) {
        int item = sc_relay_v4_collapse_order[k];
        if (!f.tool_in_bar[item]) continue;
        f.tool_in_bar[item] = false;
        rest = available - sc_relay_v4_title_need(&f, name_shown ? 0 : -1, link_full, fps_text, tool);
        if (name_shown ? rest >= name_min : rest >= 0) { f.name = name_shown ? (rest < name_text ? rest : name_text) : 0; return f; }
    }
    f.name = 0;
    if (sc_relay_v4_title_need(&f, -1, link_full, fps_text, tool) <= available) return f;
    f.fps = false;
    if (sc_relay_v4_title_need(&f, -1, link_full, fps_text, tool) <= available) return f;
    if (f.link) f.link_mode = SC_RELAY_V4_ICON;
    if (sc_relay_v4_title_need(&f, -1, link_icon, 0, tool) > available)
        f.tool_icon_width = sc_relay_v4_tool_box(look->top);
    return f;
}

static inline float sc_relay_v4_title_minimum(const struct sc_relay_v4_look *look, float link_icon, const float tool[SC_RELAY_V4_MAX_ITEMS]) {
    struct sc_relay_v4_title_fit f; memset(&f, 0, sizeof f);
    f.tool_icon_width = sc_relay_v4_tool_box(look->top);
    f.link = sc_relay_v4_shown(look, SC_RELAY_V4_TITLE, SC_RELAY_V4_LINK);
    f.tool_in_bar[SC_RELAY_V4_COVER] = sc_relay_v4_shown(look, SC_RELAY_V4_TOOLS, SC_RELAY_V4_COVER);
    f.tool_in_bar[SC_RELAY_V4_MORE] = true;
    return sc_relay_v4_title_need(&f, -1, link_icon, 0, tool);
}

struct sc_relay_v4_strip_fit { enum sc_relay_v4_width width; bool hint; bool icons_only; };

static inline float sc_relay_v4_nav_need(const struct sc_relay_v4_look *look, enum sc_relay_v4_width w, bool icons_only,
                                         const float text[3]) {
    float total = 0; int n = 0;
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_NAV]; ++i) {
        const struct sc_relay_v4_entry *e = &look->bars[SC_RELAY_V4_NAV][i];
        if (!e->shown) continue;
        total += sc_relay_v4_button_width(sc_relay_v4_nav_slot(w), icons_only ? SC_RELAY_V4_ICON : e->mode, text[e->item]); ++n;
    }
    return total + (n > 1 ? (float)(n - 1) * SC_RELAY_V4_GAP : 0);
}

static inline bool sc_relay_v4_strip_fits(float available, float group, bool hint, float hint_text) {
    float half = available / 2, need = group / 2 + SC_RELAY_V4_SPACER + (hint ? hint_text + SC_RELAY_V4_SPACER : 0);
    return need <= half;
}

static inline struct sc_relay_v4_strip_fit sc_relay_v4_fit_strip(const struct sc_relay_v4_look *look, float available,
                                                                 const float text[3], float hint_text) {
    struct sc_relay_v4_strip_fit f = {look->bottom, look->hint, false};
    if (sc_relay_v4_strip_fits(available, sc_relay_v4_nav_need(look, f.width, false, text), f.hint, hint_text)) return f;
    f.hint = false;
    for (int w = (int)look->bottom; w >= 0; --w) {
        f.width = (enum sc_relay_v4_width)w;
        if (sc_relay_v4_strip_fits(available, sc_relay_v4_nav_need(look, f.width, false, text), false, 0)) return f;
    }
    f.width = SC_RELAY_V4_NARROW; f.icons_only = true;
    return f;
}

static inline const char *sc_relay_v4_path_symbol(const char *path) {
    if (!path) return "link";
    if (!strcmp(path, "wifi")) return "wifi";
    if (!strcmp(path, "hotspot")) return "personalhotspot";
    if (!strcmp(path, "internet") || !strcmp(path, "5g") || !strcmp(path, "lte")) return "antenna.radiowaves.left.and.right";
    if (!strcmp(path, "lan") || !strcmp(path, "usb")) return "cable.connector";
    return "link";
}
#endif
