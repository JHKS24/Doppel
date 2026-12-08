#ifndef SC_MOUSE_SDK_H
#define SC_MOUSE_SDK_H

#include "common.h"

#include <stdbool.h>

#include "controller.h"
#include "trait/mouse_processor.h"

struct sc_mouse_sdk {
    struct sc_mouse_processor mouse_processor; // mouse processor trait

    struct sc_controller *controller;
    bool mouse_hover;
    // Fractional wire units belong to one pointer target and end at a click.
    struct sc_position scroll_position;
    uint8_t scroll_buttons;
    bool scroll_target_valid;
    double scroll_remainder_x, scroll_remainder_y;
};

void
sc_mouse_sdk_init(struct sc_mouse_sdk *m, struct sc_controller *controller,
                  bool mouse_hover);

#endif
