#ifndef SC_RELAY_WINDOW_GEOMETRY_H
#define SC_RELAY_WINDOW_GEOMETRY_H
#include <stdbool.h>
#include "coords.h"

static inline bool
sc_relay_orientation_changed(struct sc_size previous, struct sc_size next) {
    return (previous.width > previous.height) != (next.width > next.height);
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
