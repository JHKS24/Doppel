#include "interaction_core.h"

#include <limits.h>
#include <math.h>
#include <string.h>

static bool session_equal(ic_session a, ic_session b) {
    return a.high == b.high && a.low == b.low;
}
static bool binding_valid(ic_binding b) {
    return (b.session.high || b.session.low) && b.epoch && b.geometry &&
        b.mode >= IC_ABSOLUTE && b.mode <= IC_SCROLL;
}
static bool config_valid(ic_config c) {
    return c.coordinate_limit > 0 && c.coordinate_limit <= INT64_MAX / 2;
}
static bool coordinate_valid(int64_t value, ic_config c, ic_mode mode) {
    return value <= c.coordinate_limit &&
        value >= (mode == IC_ABSOLUTE ? 0 : -c.coordinate_limit);
}
static bool one_button(uint16_t b) {
    return b == IC_BUTTON_LEFT || b == IC_BUTTON_RIGHT || b == IC_BUTTON_MIDDLE;
}
static bool packet_valid(const ic_packet *p, ic_config c) {
    if (!p || !config_valid(c) || !binding_valid(p->binding) ||
        !coordinate_valid(p->x, c, p->binding.mode) ||
        !coordinate_valid(p->y, c, p->binding.mode)) return false;
    if (p->kind < IC_MOTION || p->kind > IC_SCROLL_END) return false;
    if (p->kind == IC_MOTION) return !p->buttons && p->motion_seq && !p->critical_serial;
    if (!p->critical_serial || p->barrier != p->critical_serial - 1) return false;
    if (p->kind == IC_DOWN || p->kind == IC_UP)
        return p->binding.mode != IC_SCROLL && one_button(p->buttons);
    if (p->kind == IC_SCROLL_BEGIN || p->kind == IC_SCROLL_END)
        return p->binding.mode == IC_SCROLL && !p->buttons;
    return !p->buttons;
}
ic_result ic_coordinate_from_double(double points, ic_config c, int64_t *out) {
    if (!out || !config_valid(c) || !isfinite(points)) return IC_INVALID;
    long double scaled = (long double) points * IC_UNITS_PER_POINT;
    if (scaled > c.coordinate_limit || scaled < -c.coordinate_limit) return IC_OVERFLOW;
    *out = (int64_t) scaled;
    return IC_OK;
}
static void put64(uint8_t *p, uint64_t value) {
    for (unsigned i = 0; i < 8; ++i) p[i] = (uint8_t)(value >> (56 - 8 * i));
}
static uint64_t get64(const uint8_t *p) {
    uint64_t value = 0;
    for (unsigned i = 0; i < 8; ++i) value = (value << 8) | p[i];
    return value;
}
static int64_t signed64(uint64_t value) {
    return value <= INT64_MAX ? (int64_t)value : -1 - (int64_t)(UINT64_MAX - value);
}
ic_result ic_encode(const ic_packet *p, ic_config c, uint8_t *out, size_t length) {
    if (!out || length != IC_WIRE_SIZE || !packet_valid(p, c)) return IC_INVALID;
    ic_packet copy = *p;
    p = &copy;
    memset(out, 0, length);
    out[0] = 'I'; out[1] = 'R'; out[2] = 1;
    out[3] = (uint8_t)p->kind; out[4] = (uint8_t)p->binding.mode;
    out[6] = (uint8_t)(p->buttons >> 8); out[7] = (uint8_t)p->buttons;
    put64(out + 8, p->binding.session.high); put64(out + 16, p->binding.session.low);
    put64(out + 24, p->binding.epoch); put64(out + 32, p->binding.geometry);
    put64(out + 40, p->motion_seq); put64(out + 48, p->critical_serial);
    put64(out + 56, p->barrier); put64(out + 64, (uint64_t)p->x); put64(out + 72, (uint64_t)p->y);
    return IC_OK;
}
ic_result ic_decode(const uint8_t *bytes, size_t length, ic_config c, ic_packet *out) {
    if (!bytes || !out || length != IC_WIRE_SIZE || bytes[0] != 'I' || bytes[1] != 'R' ||
        bytes[2] != 1 || bytes[5]) return IC_INVALID;
    ic_packet p = {0};
    p.kind = (ic_kind)bytes[3]; p.binding.mode = (ic_mode)bytes[4];
    p.buttons = (uint16_t)((uint16_t)bytes[6] << 8 | bytes[7]);
    p.binding.session.high = get64(bytes + 8); p.binding.session.low = get64(bytes + 16);
    p.binding.epoch = get64(bytes + 24); p.binding.geometry = get64(bytes + 32);
    p.motion_seq = get64(bytes + 40); p.critical_serial = get64(bytes + 48);
    p.barrier = get64(bytes + 56); p.x = signed64(get64(bytes + 64)); p.y = signed64(get64(bytes + 72));
    if (!packet_valid(&p, c)) return IC_INVALID;
    *out = p; return IC_OK;
}
static void effect(ic_effects *out, ic_effect_kind kind, int64_t x, int64_t y, uint16_t held) {
    out->items[out->count++] = (ic_effect){kind, x, y, held};
}
static void release(ic_receiver *r, ic_effects *out) {
    if (r->held || r->scrolling) effect(out, IC_EFFECT_RELEASE_ALL, 0, 0, r->held);
    r->held = 0; r->scrolling = false; r->pending = false;
}
ic_result ic_receiver_init(ic_receiver *r, ic_binding b, ic_config c) {
    if (!r || !binding_valid(b) || !config_valid(c)) return IC_INVALID;
    memset(r, 0, sizeof(*r)); r->binding = b; r->config = c; r->active = true; return IC_OK;
}
ic_result ic_receiver_rebind(ic_receiver *r, ic_binding b, ic_effects *out) {
    if (!r || !out) return IC_INVALID;
    out->count = 0;
    if (!binding_valid(b) || !session_equal(b.session, r->binding.session)) return IC_INVALID;
    bool next_epoch = b.epoch > r->binding.epoch;
    bool next_geometry = r->active && !r->resync && b.epoch == r->binding.epoch &&
        b.geometry > r->binding.geometry && b.mode == r->binding.mode;
    if (!next_epoch && !next_geometry) return IC_STALE;
    release(r, out);
    ic_config config = r->config;
    return ic_receiver_init(r, b, config);
}
static bool position_consistent(const ic_receiver *r, const ic_packet *p) {
    return p->motion_seq > r->settled ||
        (p->motion_seq == r->settled && p->x == r->x && p->y == r->y);
}
static void position(ic_receiver *r, const ic_packet *p, ic_effects *out) {
    if (p->motion_seq <= r->settled) return;
    if (r->binding.mode == IC_ABSOLUTE)
        effect(out, IC_EFFECT_ABSOLUTE, p->x, p->y, r->held);
    else if (p->x != r->x || p->y != r->y)
        effect(out, IC_EFFECT_RELATIVE, p->x - r->x, p->y - r->y, r->held);
    r->x = p->x; r->y = p->y; r->settled = p->motion_seq; r->applied = p->motion_seq;
    if (r->seen < p->motion_seq) r->seen = p->motion_seq;
}
static ic_result resync(ic_receiver *r, ic_effects *out) {
    release(r, out); r->resync = true; return IC_RESYNC;
}
ic_result ic_receiver_accept(ic_receiver *r, const ic_packet *p, ic_effects *out) {
    if (!r || !out) return IC_INVALID;
    out->count = 0;
    if (!packet_valid(p, r->config)) return IC_INVALID;
    if (!r->active) return IC_CLOSED;
    if (!session_equal(p->binding.session, r->binding.session) ||
        p->binding.epoch != r->binding.epoch || p->binding.geometry != r->binding.geometry ||
        p->binding.mode != r->binding.mode) return IC_STALE;
    if (r->resync) return IC_RESYNC;
    if (p->kind == IC_MOTION) {
        if (p->barrier < r->critical || p->motion_seq <= r->seen) return IC_STALE;
        if (p->barrier > r->critical) {
            if (r->pending && p->motion_seq <= r->pending_packet.motion_seq) return IC_STALE;
            r->pending_packet = *p; r->pending = true; return IC_PENDING;
        }
        if (r->binding.mode == IC_SCROLL && !r->scrolling) return resync(r, out);
        position(r, p, out); return IC_OK;
    }
    if (p->critical_serial <= r->critical) return IC_DUPLICATE;
    if (r->critical == UINT64_MAX || p->critical_serial != r->critical + 1)
        return resync(r, out);
    if (p->kind != IC_CANCEL && !position_consistent(r, p)) return resync(r, out);
    if (p->kind == IC_DOWN && (r->held & p->buttons)) return resync(r, out);
    if (p->kind == IC_UP && !(r->held & p->buttons)) return resync(r, out);
    if (p->kind == IC_SCROLL_BEGIN && r->scrolling) return resync(r, out);
    if (p->kind == IC_SCROLL_END && !r->scrolling) return resync(r, out);
    if (p->kind == IC_CANCEL) {
        if (p->motion_seq < r->settled) return resync(r, out);
        ic_packet future = r->pending_packet;
        bool retain = r->pending && future.barrier >= p->critical_serial &&
            future.motion_seq > p->motion_seq;
        release(r, out); r->x = p->x; r->y = p->y; r->settled = p->motion_seq;
        if (r->seen < p->motion_seq) r->seen = p->motion_seq;
        if (retain) { r->pending = true; r->pending_packet = future; }
    } else {
        if (p->kind == IC_SCROLL_BEGIN) {
            r->scrolling = true; effect(out, IC_EFFECT_SCROLL_BEGIN, 0, 0, 0);
        }
        position(r, p, out);
        if (p->kind == IC_DOWN || p->kind == IC_UP) {
            if (p->kind == IC_DOWN) r->held |= p->buttons;
            else r->held &= (uint16_t)~p->buttons;
            effect(out, IC_EFFECT_BUTTONS, 0, 0, r->held);
        } else if (p->kind == IC_SCROLL_END) {
            r->scrolling = false; effect(out, IC_EFFECT_SCROLL_END, 0, 0, 0);
        }
    }
    r->critical = p->critical_serial;
    if (r->pending && r->pending_packet.barrier <= r->critical) {
        ic_packet pending = r->pending_packet; r->pending = false;
        if (pending.barrier == r->critical && pending.motion_seq > r->settled) {
            if (r->binding.mode == IC_SCROLL && !r->scrolling) return resync(r, out);
            position(r, &pending, out);
        }
    }
    return IC_OK;
}
void ic_receiver_disconnect(ic_receiver *r, ic_effects *out) {
    if (!r || !out) return;
    out->count = 0; release(r, out); r->active = false;
}
ic_progress ic_receiver_progress(const ic_receiver *r) {
    if (!r) return (ic_progress){0};
    return (ic_progress){r->critical, r->applied, r->settled, r->pending, r->resync, r->active};
}
ic_result ic_sender_init(ic_sender *s, ic_binding b, ic_config c) {
    if (!s || !binding_valid(b) || !config_valid(c)) return IC_INVALID;
    memset(s, 0, sizeof(*s)); s->binding = b; s->config = c; s->active = true; return IC_OK;
}
static ic_packet sender_packet(const ic_sender *s, ic_kind kind, uint16_t button) {
    return (ic_packet){s->binding, kind, button, s->motion,
        kind == IC_MOTION ? 0 : s->critical, kind == IC_MOTION ? s->critical : s->critical - 1, s->x, s->y};
}
static ic_result stage(ic_sender *s, int64_t x, int64_t y) {
    if (!s->active) return IC_CLOSED;
    if (s->motion == UINT64_MAX) return IC_OVERFLOW;
    if (!coordinate_valid(x, s->config, s->binding.mode) ||
        !coordinate_valid(y, s->config, s->binding.mode)) return IC_OVERFLOW;
    if (s->binding.mode == IC_SCROLL && !s->scrolling) return IC_INVALID;
    s->x = x; s->y = y; ++s->motion;
    s->pending_packet = sender_packet(s, IC_MOTION, 0); s->pending = true; return IC_OK;
}
ic_result ic_sender_absolute(ic_sender *s, int64_t x, int64_t y) {
    if (!s || s->binding.mode != IC_ABSOLUTE) return IC_INVALID;
    return stage(s, x, y);
}
static bool add(int64_t a, int64_t b, int64_t *out) {
    if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) return false;
    *out = a + b; return true;
}
ic_result ic_sender_relative(ic_sender *s, int64_t dx, int64_t dy) {
    if (!s || (s->binding.mode != IC_RELATIVE && s->binding.mode != IC_SCROLL)) return IC_INVALID;
    int64_t x, y;
    if (!add(s->x, dx, &x) || !add(s->y, dy, &y)) return IC_OVERFLOW;
    return stage(s, x, y);
}
bool ic_sender_pop_motion(ic_sender *s, ic_packet *out) {
    if (!s || !out || !s->active || !s->pending) return false;
    *out = s->pending_packet; s->pending = false; return true;
}
ic_result ic_sender_critical(ic_sender *s, ic_kind kind, uint16_t button, ic_packet *out) {
    if (!s || !out) return IC_INVALID;
    if (!s->active) return IC_CLOSED;
    if (s->critical == UINT64_MAX) return IC_OVERFLOW;
    bool pointer = s->binding.mode != IC_SCROLL;
    if (kind == IC_DOWN || kind == IC_UP) {
        if (!pointer || !one_button(button) || ((s->held & button) != 0) != (kind == IC_UP)) return IC_INVALID;
    } else if (kind == IC_SCROLL_BEGIN || kind == IC_SCROLL_END) {
        if (pointer || button || s->scrolling != (kind == IC_SCROLL_END)) return IC_INVALID;
    } else if (kind != IC_CANCEL || button) return IC_INVALID;
    ++s->critical;
    if (kind == IC_DOWN) s->held |= button;
    else if (kind == IC_UP) s->held &= (uint16_t)~button;
    else if (kind == IC_SCROLL_BEGIN) s->scrolling = true;
    else if (kind == IC_SCROLL_END) s->scrolling = false;
    else { s->held = 0; s->scrolling = false; }
    s->pending = false; *out = sender_packet(s, kind, button); return IC_OK;
}
void ic_sender_disconnect(ic_sender *s) {
    if (!s) return;
    s->active = false; s->pending = false; s->held = 0; s->scrolling = false;
}
