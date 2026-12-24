#ifndef SC_RELAY_PAUSE_H
#define SC_RELAY_PAUSE_H
#include <stdbool.h>
struct sc_relay_pause { bool manual; bool host; };
static inline bool sc_relay_pause_manual(struct sc_relay_pause *state, bool pause) {
    state->manual = pause;
    return state->manual || state->host;
}
static inline bool sc_relay_pause_host(struct sc_relay_pause *state, bool hold) {
    state->host = hold;
    return state->manual || state->host;
}
#endif
