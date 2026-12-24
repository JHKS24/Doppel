#ifndef INTERACTION_ADAPTER_H
#define INTERACTION_ADAPTER_H
#include "interaction_core.h"

typedef enum {
    IC_EMIT_ACCEPTED = 1, IC_EMIT_REJECTED = 2, IC_EMIT_INDETERMINATE = 3
} ic_emit_outcome;
typedef ic_emit_outcome (*ic_emit_fn)(void *context, const uint8_t *wire,
                                     size_t size, bool reliable_ordered);
ic_result ic_admit_motion(ic_sender *sender, ic_emit_fn emit, void *context);
ic_result ic_admit_critical(ic_sender *sender, ic_kind kind, uint16_t button,
                            ic_emit_fn emit, void *context);

typedef struct {
    ic_receiver receiver;
    uint64_t owner, lease_ms, last_now_ms, deadline_ms, heartbeat_serial;
    bool armed;
} ic_guard;
ic_result ic_guard_init(ic_guard *guard, uint64_t owner, ic_binding binding,
                         ic_config config, uint64_t lease_ms, uint64_t now_ms);
ic_result ic_guard_accept(ic_guard *guard, uint64_t owner, const ic_packet *packet,
                           uint64_t now_ms, ic_effects *effects);
ic_result ic_guard_poll(ic_guard *guard, uint64_t owner, uint64_t now_ms,
                         ic_effects *effects);
ic_result ic_guard_heartbeat(ic_guard *guard, uint64_t owner, ic_binding binding,
                              uint64_t serial, uint64_t now_ms, ic_effects *effects);
ic_result ic_guard_rebind(ic_guard *guard, uint64_t owner, ic_binding binding,
                           uint64_t now_ms, ic_effects *effects);
ic_result ic_guard_close(ic_guard *guard, uint64_t owner, ic_effects *effects);
#endif
