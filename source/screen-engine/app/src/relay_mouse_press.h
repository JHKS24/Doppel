#ifndef SC_RELAY_MOUSE_PRESS_H
#define SC_RELAY_MOUSE_PRESS_H
#include <stdbool.h>
#include <stdint.h>

struct sc_relay_mouse_press { uint32_t consumed; };
enum sc_relay_mouse_decision { SC_RELAY_MOUSE_PASS, SC_RELAY_MOUSE_CONSUME, SC_RELAY_MOUSE_FIRE };
static inline enum sc_relay_mouse_decision
sc_relay_mouse_press_event(struct sc_relay_mouse_press *state, int button,
                          bool down, bool focused, bool mapped, bool admitted) {
    if (button < 3 || button > 31) return SC_RELAY_MOUSE_PASS;
    uint32_t bit = UINT32_C(1) << button;
    bool held = (state->consumed & bit) != 0;
    if (!down) {
        state->consumed &= ~bit;
        return held ? SC_RELAY_MOUSE_CONSUME : SC_RELAY_MOUSE_PASS;
    }
    if (held) return SC_RELAY_MOUSE_CONSUME;
    if (!focused || !mapped) return SC_RELAY_MOUSE_PASS;
    state->consumed |= bit;
    return admitted ? SC_RELAY_MOUSE_FIRE : SC_RELAY_MOUSE_CONSUME;
}
#endif
