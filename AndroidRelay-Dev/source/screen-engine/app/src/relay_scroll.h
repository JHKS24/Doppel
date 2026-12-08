#ifndef SC_RELAY_SCROLL_H
#define SC_RELAY_SCROLL_H

#include <stdint.h>

#define SC_RELAY_PRECISE_SCROLL_MOUSE_ID UINT32_C(0x41524c59)

static inline float
sc_relay_scroll_scale(uint32_t mouse_id, float wheel_sensitivity) {
    return mouse_id == SC_RELAY_PRECISE_SCROLL_MOUSE_ID ? 1.f : wheel_sensitivity;
}

#endif
