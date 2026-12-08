#include "interaction_adapter.h"
#include <limits.h>
#include <string.h>

static ic_result emit_candidate(ic_sender *s, const ic_sender *candidate,
                                const ic_packet *packet, ic_emit_fn emit, void *ctx) {
    uint8_t wire[IC_WIRE_SIZE];
    ic_result result = ic_encode(packet, s->config, wire, sizeof(wire));
    if (result != IC_OK) return result;
    switch (emit(ctx, wire, sizeof(wire), packet->kind != IC_MOTION)) {
        case IC_EMIT_ACCEPTED: *s = *candidate; return IC_OK;
        case IC_EMIT_REJECTED: return IC_PENDING;
        default: ic_sender_disconnect(s); return IC_CLOSED;
    }
}
ic_result ic_admit_motion(ic_sender *s, ic_emit_fn emit, void *ctx) {
    if (!s || !emit) return IC_INVALID;
    if (!s->active) return IC_CLOSED;
    ic_sender candidate = *s; ic_packet packet;
    if (!ic_sender_pop_motion(&candidate, &packet)) return IC_PENDING;
    return emit_candidate(s, &candidate, &packet, emit, ctx);
}
ic_result ic_admit_critical(ic_sender *s, ic_kind kind, uint16_t button,
                            ic_emit_fn emit, void *ctx) {
    if (!s || !emit) return IC_INVALID;
    ic_sender candidate = *s; ic_packet packet;
    ic_result result = ic_sender_critical(&candidate, kind, button, &packet);
    if (result != IC_OK) return result;
    return emit_candidate(s, &candidate, &packet, emit, ctx);
}
static bool same_binding(ic_binding a, ic_binding b) {
    return a.session.high == b.session.high && a.session.low == b.session.low &&
        a.epoch == b.epoch && a.geometry == b.geometry && a.mode == b.mode;
}
static uint64_t add_saturated(uint64_t a, uint64_t b) {
    return b > UINT64_MAX - a ? UINT64_MAX : a + b;
}
static void renew(ic_guard *g, uint64_t now) {
    g->armed = g->receiver.active && !g->receiver.resync &&
        (g->receiver.held != 0 || g->receiver.scrolling);
    g->deadline_ms = g->armed ? add_saturated(now, g->lease_ms) : 0;
}
ic_result ic_guard_init(ic_guard *g, uint64_t owner, ic_binding binding,
                         ic_config config, uint64_t lease_ms, uint64_t now) {
    if (!g || !owner || !lease_ms) return IC_INVALID;
    ic_receiver receiver;
    ic_result result = ic_receiver_init(&receiver, binding, config);
    if (result != IC_OK) return result;
    memset(g, 0, sizeof(*g)); g->receiver = receiver; g->owner = owner;
    g->lease_ms = lease_ms; g->last_now_ms = now;
    return IC_OK;
}
ic_result ic_guard_close(ic_guard *g, uint64_t owner, ic_effects *out) {
    if (!g || !out || !owner) return IC_INVALID;
    out->count = 0;
    if (owner != g->owner) return IC_STALE;
    ic_receiver_disconnect(&g->receiver, out); g->armed = false; g->deadline_ms = 0;
    return IC_OK;
}
ic_result ic_guard_poll(ic_guard *g, uint64_t owner, uint64_t now, ic_effects *out) {
    if (!g || !out || !owner) return IC_INVALID;
    out->count = 0;
    if (owner != g->owner) return IC_STALE;
    if (!g->receiver.active) return IC_CLOSED;
    if (now < g->last_now_ms || (g->armed && now >= g->deadline_ms)) {
        (void)ic_guard_close(g, owner, out); return IC_CLOSED;
    }
    g->last_now_ms = now;
    return g->receiver.resync ? IC_RESYNC : IC_OK;
}
ic_result ic_guard_accept(ic_guard *g, uint64_t owner, const ic_packet *packet,
                           uint64_t now, ic_effects *out) {
    if (!g || !out || !owner || !packet) return IC_INVALID;
    out->count = 0;
    if (owner != g->owner || !same_binding(packet->binding, g->receiver.binding)) return IC_STALE;
    ic_result result = ic_guard_poll(g, owner, now, out);
    if (result != IC_OK) return result;
    result = ic_receiver_accept(&g->receiver, packet, out);
    if (result == IC_OK) renew(g, now);
    else if (result == IC_RESYNC) { g->armed = false; g->deadline_ms = 0; }
    return result;
}
ic_result ic_guard_heartbeat(ic_guard *g, uint64_t owner, ic_binding binding,
                              uint64_t serial, uint64_t now, ic_effects *out) {
    if (!g || !out || !owner) return IC_INVALID;
    out->count = 0;
    if (owner != g->owner || !same_binding(binding, g->receiver.binding)) return IC_STALE;
    ic_result result = ic_guard_poll(g, owner, now, out);
    if (result != IC_OK) return result;
    if (serial == 0 || serial <= g->heartbeat_serial) return IC_DUPLICATE;
    g->heartbeat_serial = serial;
    renew(g, now); return IC_OK;
}
ic_result ic_guard_rebind(ic_guard *g, uint64_t owner, ic_binding binding,
                           uint64_t now, ic_effects *out) {
    if (!g || !out || !owner) return IC_INVALID;
    out->count = 0;
    if (owner != g->owner) return IC_STALE;
    if (now < g->last_now_ms) {
        (void)ic_guard_close(g, owner, out); return IC_CLOSED;
    }
    if (g->armed && now >= g->deadline_ms) {
        (void)ic_guard_close(g, owner, out); return IC_CLOSED;
    }
    ic_result result = ic_receiver_rebind(&g->receiver, binding, out);
    if (result == IC_OK) {
        g->last_now_ms = now; g->heartbeat_serial = 0;
        g->armed = false; g->deadline_ms = 0;
    }
    return result;
}
