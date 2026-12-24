#ifndef SC_RELAY_FRAME_EVIDENCE_H
#define SC_RELAY_FRAME_EVIDENCE_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

struct sc_relay_frame_evidence {
    uint64_t after_frame;
    char token[17];
};

static inline void
sc_relay_frame_arm(struct sc_relay_frame_evidence *state, const char *token,
                   uint64_t current_frame) {
    memcpy(state->token, token, sizeof(state->token));
    state->after_frame = current_frame;
}

static inline bool
sc_relay_frame_presented(struct sc_relay_frame_evidence *state,
                        uint64_t current_frame, FILE *output) {
    if (!state->token[0] || current_frame <= state->after_frame) return false;
    fprintf(output, "ANDROID_RELAY_FRAME_V1 %s\n", state->token);
    fflush(output);
    state->token[0] = '\0';
    return true;
}

#endif
