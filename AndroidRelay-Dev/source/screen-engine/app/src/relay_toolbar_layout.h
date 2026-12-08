#ifndef SC_RELAY_TOOLBAR_LAYOUT_H
#define SC_RELAY_TOOLBAR_LAYOUT_H
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

enum sc_relay_toolbar_item {
    SC_RELAY_ITEM_BACK, SC_RELAY_ITEM_HOME, SC_RELAY_ITEM_RECENTS, SC_RELAY_ITEM_ROTATE,
    SC_RELAY_ITEM_COVER, SC_RELAY_ITEM_MORE, SC_RELAY_ITEM_DRAWER, SC_RELAY_ITEM_WAKE_SLEEP,
    SC_RELAY_ITEM_VOLUME_DOWN, SC_RELAY_ITEM_VOLUME_UP, SC_RELAY_ITEM_VOLUME_MUTE,
    SC_RELAY_ITEM_AUDIO,
    SC_RELAY_ITEM_FORWARD, SC_RELAY_ITEM_ROTATION_GUARD,
    SC_RELAY_ITEM_COUNT
};

static const char *const sc_relay_toolbar_names[SC_RELAY_ITEM_COUNT] = {
    "back", "home", "recents", "rotate", "cover", "more", "drawer", "wakeSleep",
    "volumeDown", "volumeUp", "volumeMute", "audio", "forward", "rotationGuard"
};

struct sc_relay_toolbar_entry { int item; bool right; bool visible; };
struct sc_relay_toolbar_layout { struct sc_relay_toolbar_entry entries[SC_RELAY_ITEM_COUNT]; };

static inline bool sc_relay_toolbar_default_right(int item) {
    return !(item == SC_RELAY_ITEM_BACK || item == SC_RELAY_ITEM_FORWARD || item == SC_RELAY_ITEM_HOME || item == SC_RELAY_ITEM_RECENTS);
}

static inline bool sc_relay_toolbar_required(int item) { return item == SC_RELAY_ITEM_MORE; }

static inline void sc_relay_toolbar_default(struct sc_relay_toolbar_layout *layout) {
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        layout->entries[i] = (struct sc_relay_toolbar_entry){i, sc_relay_toolbar_default_right(i), i <= SC_RELAY_ITEM_DRAWER};
    }
}

static inline int sc_relay_toolbar_item_from_name(const char *name, size_t length) {
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        if (strlen(sc_relay_toolbar_names[i]) == length && !strncmp(sc_relay_toolbar_names[i], name, length)) return i;
    }
    return -1;
}

static inline bool sc_relay_toolbar_parse(const char *text, struct sc_relay_toolbar_layout *layout) {
    struct sc_relay_toolbar_layout result; int count = 0; bool seen[SC_RELAY_ITEM_COUNT] = {false};
    const char *p = text ? text : "";
    while (*p) {
        const char *end = strchr(p, ','); size_t len = end ? (size_t)(end - p) : strlen(p);
        const char *c1 = memchr(p, ':', len);
        if (c1) {
            const char *c2 = memchr(c1 + 1, ':', len - (size_t)(c1 + 1 - p));
            if (c2 && c2 + 2 == p + len && (c1[1] == 'L' || c1[1] == 'R') && c1 + 2 == c2 && (c2[1] == '0' || c2[1] == '1')) {
                int item = sc_relay_toolbar_item_from_name(p, (size_t)(c1 - p));
                if (item >= 0 && !seen[item]) {
                    seen[item] = true;
                    result.entries[count++] = (struct sc_relay_toolbar_entry){item, c1[1] == 'R', c2[1] == '1'};
                }
            }
        }
        if (!end) break;
        p = end + 1;
    }
    if (!count) return false;
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        if (!seen[i]) result.entries[count++] = (struct sc_relay_toolbar_entry){i, sc_relay_toolbar_default_right(i), i <= SC_RELAY_ITEM_DRAWER};
    }
    for (int i = 0; i < count; ++i) if (sc_relay_toolbar_required(result.entries[i].item)) result.entries[i].visible = true;
    *layout = result;
    return true;
}

static inline void sc_relay_toolbar_format(const struct sc_relay_toolbar_layout *layout, char *out, size_t size) {
    size_t used = 0; if (size) out[0] = 0;
    for (int i = 0; i < SC_RELAY_ITEM_COUNT && used < size; ++i) {
        const struct sc_relay_toolbar_entry *e = &layout->entries[i];
        int n = snprintf(out + used, size - used, "%s%s:%c:%d", i ? "," : "", sc_relay_toolbar_names[e->item], e->right ? 'R' : 'L', e->visible ? 1 : 0);
        if (n < 0 || (size_t)n >= size - used) return;
        used += (size_t)n;
    }
}

static inline int sc_relay_toolbar_index(const struct sc_relay_toolbar_layout *layout, int item) {
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) if (layout->entries[i].item == item) return i;
    return -1;
}

static inline bool sc_relay_toolbar_move(struct sc_relay_toolbar_layout *layout, int item, int step) {
    int at = sc_relay_toolbar_index(layout, item);
    if (at < 0 || !layout->entries[at].visible || (step != -1 && step != 1)) return false;
    bool right = layout->entries[at].right;
    for (int i = at + step; i >= 0 && i < SC_RELAY_ITEM_COUNT; i += step) {
        if (layout->entries[i].visible && layout->entries[i].right == right) {
            struct sc_relay_toolbar_entry t = layout->entries[at]; layout->entries[at] = layout->entries[i]; layout->entries[i] = t;
            return true;
        }
    }
    return false;
}

static inline bool sc_relay_toolbar_set_visible(struct sc_relay_toolbar_layout *layout, int item, bool visible, bool right) {
    int at = sc_relay_toolbar_index(layout, item);
    if (at < 0 || layout->entries[at].visible == visible || (!visible && sc_relay_toolbar_required(item))) return false;
    struct sc_relay_toolbar_entry e = layout->entries[at]; e.visible = visible; if (visible) e.right = right;
    for (int i = at; i + 1 < SC_RELAY_ITEM_COUNT; ++i) layout->entries[i] = layout->entries[i + 1];
    int insert = SC_RELAY_ITEM_COUNT - 1;
    if (visible) {
        insert = 0;
        for (int i = 0; i < SC_RELAY_ITEM_COUNT - 1; ++i) if (layout->entries[i].visible && layout->entries[i].right == e.right) insert = i + 1;
        if (insert > SC_RELAY_ITEM_COUNT - 1) insert = SC_RELAY_ITEM_COUNT - 1;
    }
    for (int i = SC_RELAY_ITEM_COUNT - 1; i > insert; --i) layout->entries[i] = layout->entries[i - 1];
    layout->entries[insert] = e;
    return true;
}

static inline bool sc_relay_toolbar_place(struct sc_relay_toolbar_layout *layout, int item, bool right) {
    int at = sc_relay_toolbar_index(layout, item);
    if (at < 0 || !layout->entries[at].visible || layout->entries[at].right == right) return false;
    layout->entries[at].visible = false;
    return sc_relay_toolbar_set_visible(layout, item, true, right);
}

static const int sc_relay_toolbar_collapse_order[] = {
    SC_RELAY_ITEM_ROTATION_GUARD, SC_RELAY_ITEM_FORWARD,
    SC_RELAY_ITEM_AUDIO, SC_RELAY_ITEM_VOLUME_MUTE, SC_RELAY_ITEM_WAKE_SLEEP, SC_RELAY_ITEM_DRAWER, SC_RELAY_ITEM_ROTATE,
    SC_RELAY_ITEM_VOLUME_DOWN, SC_RELAY_ITEM_VOLUME_UP, SC_RELAY_ITEM_RECENTS, SC_RELAY_ITEM_HOME, SC_RELAY_ITEM_BACK,
};

static inline float sc_relay_toolbar_need(const bool in_bar[SC_RELAY_ITEM_COUNT], const float length[SC_RELAY_ITEM_COUNT], float gap) {
    float total = 0; int n = 0;
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) if (in_bar[i]) { total += length[i]; ++n; }
    return n > 1 ? total + (float)(n - 1) * gap : total;
}

static inline void sc_relay_toolbar_fit(const struct sc_relay_toolbar_layout *layout, const float length[SC_RELAY_ITEM_COUNT],
                                        float gap, float available, bool in_bar[SC_RELAY_ITEM_COUNT]) {
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) in_bar[i] = false;
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) if (layout->entries[i].visible) in_bar[layout->entries[i].item] = true;
    for (size_t k = 0; k < sizeof sc_relay_toolbar_collapse_order / sizeof *sc_relay_toolbar_collapse_order; ++k) {
        if (sc_relay_toolbar_need(in_bar, length, gap) <= available) return;
        in_bar[sc_relay_toolbar_collapse_order[k]] = false;
    }
}
#endif
