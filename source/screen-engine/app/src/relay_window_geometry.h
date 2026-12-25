#ifndef SC_RELAY_WINDOW_GEOMETRY_H
#define SC_RELAY_WINDOW_GEOMETRY_H
#include <stdbool.h>
#include "coords.h"

static inline bool
sc_relay_aspect_changed(struct sc_size previous, struct sc_size next) {
    uint64_t a = (uint64_t) previous.width * next.height;
    uint64_t b = (uint64_t) next.width * previous.height;
    return (a > b ? a - b : b - a) * 100 > (a > b ? a : b);
}

static inline struct sc_size
sc_relay_window_for_content(struct sc_size window, struct sc_size content) {
    uint32_t edge = window.width > window.height ? window.width : window.height;
    if (!content.width || !content.height) return window;
    if (content.width > content.height) {
        return (struct sc_size) {edge, edge * content.height / content.width};
    }
    return (struct sc_size) {edge * content.width / content.height, edge};
}
#endif
