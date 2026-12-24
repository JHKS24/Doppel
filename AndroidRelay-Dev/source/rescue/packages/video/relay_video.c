#include "relay_video.h"
#include <stdlib.h>
#include <string.h>

static uint16_t get16(const uint8_t *p) { return (uint16_t)((uint16_t)p[0] << 8 | p[1]); }
static uint32_t get32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static uint64_t get64(const uint8_t *p) { return (uint64_t)get32(p) << 32 | get32(p + 4); }
static void put16(uint8_t *p, uint16_t n) { p[0] = (uint8_t)(n >> 8); p[1] = (uint8_t)n; }
static void put32(uint8_t *p, uint32_t n) { p[0] = (uint8_t)(n >> 24); p[1] = (uint8_t)(n >> 16); p[2] = (uint8_t)(n >> 8); p[3] = (uint8_t)n; }
static void put64(uint8_t *p, uint64_t n) { put32(p, (uint32_t)(n >> 32)); put32(p + 4, (uint32_t)n); }
static bool nonzero(const uint8_t *p, size_t n) { for (size_t i = 0; i < n; i++) if (p[i]) return true; return false; }
static bool config_valid(const rv_config *c) {
    return c && nonzero(c->session, 16) && c->stream && c->generation && c->config_id &&
        c->codec >= RV_H264 && c->codec <= RV_AV1 && c->quarter_turns <= 3 &&
        c->width && c->width <= 16384 && c->height && c->height <= 16384 &&
        c->ticks_per_second && c->ticks_per_second <= 1000000000u &&
        c->max_frame_bytes && c->max_frame_bytes <= RV_MAX_FRAME;
}
static bool frame_valid(const rv_frame *f) {
    return f && f->id && (f->keyframe ? f->reference == 0 : f->id > 1 && f->reference == f->id - 1);
}
static void binding_put(uint8_t *p, const rv_config *c) {
    memcpy(p + 8, c->session, 16); put32(p + 24, c->stream); put32(p + 28, c->generation); put32(p + 32, c->config_id);
}
static bool binding_matches(const uint8_t *p, const rv_config *c) {
    return !memcmp(p + 8, c->session, 16) && get32(p + 24) == c->stream &&
        get32(p + 28) == c->generation && get32(p + 32) == c->config_id;
}
rv_result rv_config_encode(const rv_config *c, const uint8_t *private_data, size_t private_size,
                           uint8_t *out, size_t capacity, size_t *written) {
    if (!config_valid(c) || !out || !written || private_size > RV_MAX_CODEC_CONFIG ||
        (private_size && !private_data) || capacity < RV_CONFIG_HEADER + private_size) return RV_INVALID;
    memset(out, 0, RV_CONFIG_HEADER); memcpy(out, "RVCF", 4); out[4] = RV_VERSION; binding_put(out, c);
    out[36] = (uint8_t)c->codec; out[37] = c->quarter_turns;
    put32(out + 40, c->width); put32(out + 44, c->height); put32(out + 48, c->ticks_per_second);
    put32(out + 52, c->max_frame_bytes); put32(out + 56, (uint32_t)private_size);
    if (private_size) memcpy(out + RV_CONFIG_HEADER, private_data, private_size);
    *written = RV_CONFIG_HEADER + private_size; return RV_OK;
}
rv_result rv_config_decode(const uint8_t *p, size_t n, rv_config *c, const uint8_t **private_out, size_t *private_size) {
    if (!p || !c || !private_out || !private_size || n < RV_CONFIG_HEADER || memcmp(p, "RVCF", 4) ||
        p[4] != RV_VERSION || nonzero(p + 5, 3) || nonzero(p + 38, 2) || nonzero(p + 60, 4)) return RV_INVALID;
    size_t extra = get32(p + 56);
    if (extra > RV_MAX_CODEC_CONFIG || n != RV_CONFIG_HEADER + extra) return RV_INVALID;
    rv_config value = {0}; memcpy(value.session, p + 8, 16);
    value.stream = get32(p + 24); value.generation = get32(p + 28); value.config_id = get32(p + 32);
    value.codec = (rv_codec)p[36]; value.quarter_turns = p[37]; value.width = get32(p + 40);
    value.height = get32(p + 44); value.ticks_per_second = get32(p + 48); value.max_frame_bytes = get32(p + 52);
    if (!config_valid(&value)) return RV_INVALID;
    *c = value; *private_out = p + RV_CONFIG_HEADER; *private_size = extra; return RV_OK;
}
rv_result rv_recovery_encode(const rv_recovery *r, uint8_t out[RV_RECOVERY_BYTES]) {
    if (!r || !out || !config_valid(&r->config) || r->reason < RV_START || r->reason > RV_DECODER) return RV_INVALID;
    memset(out, 0, RV_RECOVERY_BYTES); memcpy(out, "RVKR", 4); out[4] = RV_VERSION; out[5] = (uint8_t)r->reason;
    binding_put(out, &r->config); put64(out + 36, r->after_frame); return RV_OK;
}
rv_result rv_recovery_decode(const uint8_t *p, size_t n, const rv_config *expected, rv_recovery *r) {
    if (!p || !r || !config_valid(expected) || n != RV_RECOVERY_BYTES || memcmp(p, "RVKR", 4) ||
        p[4] != RV_VERSION || nonzero(p + 6, 2) || nonzero(p + 44, 4) || p[5] < RV_START || p[5] > RV_DECODER) return RV_INVALID;
    if (!binding_matches(p, expected)) return RV_STALE;
    r->config = *expected; r->reason = (rv_recovery_reason)p[5]; r->after_frame = get64(p + 36); return RV_OK;
}
rv_result rv_packet_validate_v1(const uint8_t *p, size_t n, const uint8_t session[16],
                              uint32_t stream, uint32_t maximum_frame) {
    if (!p || !session || !stream || !maximum_frame || n <= RV_PACKET_HEADER ||
        memcmp(p, "RVFP", 4) || p[4] != RV_VERSION || p[5] != 1 || get16(p + 6) > 1 ||
        nonzero(p + 76, 4) || memcmp(p + 8, session, 16) || get32(p + 24) != stream ||
        !get32(p + 28) || get32(p + 32) != get32(p + 28)) return RV_INVALID;
    rv_frame frame = {get64(p + 36), get64(p + 44), get64(p + 52), get16(p + 6) == 1};
    uint32_t total = get32(p + 60), offset = get32(p + 64);
    uint16_t index = get16(p + 68), count = get16(p + 70), length = get16(p + 72), unit = get16(p + 74);
    if (!frame_valid(&frame) || !total || total > maximum_frame || !unit || !length ||
        count > RV_MAX_FRAGMENTS || count != ((uint64_t)total + unit - 1) / unit || index >= count ||
        offset != (uint32_t)index * unit || offset >= total ||
        length != (total - offset < unit ? total - offset : unit) || n != RV_PACKET_HEADER + (size_t)length) return RV_INVALID;
    return RV_OK;
}
rv_result rv_packetize(const rv_config *c, const rv_frame *f, const uint8_t *bytes, size_t n,
                       uint8_t *scratch, size_t mtu, rv_packet_sink send, void *context) {
    if (!config_valid(c) || !frame_valid(f) || !bytes || !n || n > c->max_frame_bytes || !scratch || !send ||
        mtu <= RV_PACKET_HEADER || mtu > RV_PACKET_HEADER + UINT16_MAX) return RV_INVALID;
    size_t unit = mtu - RV_PACKET_HEADER, count = (n + unit - 1) / unit;
    if (count > RV_MAX_FRAGMENTS) return RV_LIMIT;
    memset(scratch, 0, RV_PACKET_HEADER); memcpy(scratch, "RVFP", 4); scratch[4] = RV_VERSION; scratch[5] = 1;
    put16(scratch + 6, f->keyframe ? 1 : 0); binding_put(scratch, c);
    put64(scratch + 36, f->id); put64(scratch + 44, f->reference); put64(scratch + 52, f->pts);
    put32(scratch + 60, (uint32_t)n); put16(scratch + 70, (uint16_t)count); put16(scratch + 74, (uint16_t)unit);
    for (size_t i = 0, offset = 0; i < count; i++, offset += unit) {
        size_t length = n - offset < unit ? n - offset : unit;
        put32(scratch + 64, (uint32_t)offset); put16(scratch + 68, (uint16_t)i); put16(scratch + 72, (uint16_t)length);
        memcpy(scratch + RV_PACKET_HEADER, bytes + offset, length);
        if (!send(context, scratch, RV_PACKET_HEADER + length)) return RV_REJECTED;
    }
    return RV_OK;
}

typedef struct {
    rv_frame frame;
    uint64_t first_ms;
    uint32_t total;
    uint16_t count, unit, received;
    uint8_t *bytes, *seen;
} assembly;
struct rv_receiver {
    rv_config config;
    rv_limits limits;
    rv_frame_sink frame_sink;
    rv_recovery_sink recovery_sink;
    void *context;
    assembly slots[RV_MAX_INFLIGHT];
    size_t memory;
    uint64_t last_frame, last_pts, discard_through, now, last_request, keyframe_ttl_ms;
    bool clock_set, awaiting_key, recovery_pending, request_sent, size_completion_budget;
    rv_recovery_reason reason;
};
static uint64_t assembly_ttl(const rv_receiver *r, const assembly *s) {
    if (!s->frame.keyframe) return r->limits.frame_ttl_ms;
    uint64_t ttl = r->keyframe_ttl_ms ? r->keyframe_ttl_ms : r->limits.frame_ttl_ms;
    if (r->size_completion_budget) {
        uint64_t bytes = (uint64_t)s->total + (uint64_t)s->count * RV_PACKET_HEADER + RV_CONFIG_HEADER + RV_MAX_CODEC_CONFIG;
        uint64_t completion = bytes * 1000 / (128 * 1024);
        if (completion < 1000) completion = 1000;
        if (completion > 8000) completion = 8000;
        if (completion + 250 > ttl) ttl = completion + 250;
    }
    return ttl;
}
static void release_slot(rv_receiver *r, assembly *s) {
    if (s->bytes) { r->memory -= (size_t)s->total + s->count; free(s->bytes); free(s->seen); }
    memset(s, 0, sizeof(*s));
}
static void clear(rv_receiver *r) { for (uint32_t i = 0; i < r->limits.max_inflight; i++) release_slot(r, &r->slots[i]); }
static void ask(rv_receiver *r, rv_recovery_reason reason) {
    for (uint32_t i = 0; i < r->limits.max_inflight; i++)
        if (r->slots[i].bytes && r->slots[i].frame.id > r->discard_through) r->discard_through = r->slots[i].frame.id;
    clear(r); r->awaiting_key = true; r->recovery_pending = true; r->reason = reason;
}
static void ask_capacity(rv_receiver *r) {
    assembly *key = NULL;
    if (r->keyframe_ttl_ms) {
        for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
            assembly *s = &r->slots[i];
            if (s->bytes && s->frame.keyframe &&
                r->now - s->first_ms < assembly_ttl(r, s) &&
                (!key || s->frame.id > key->frame.id)) key = s;
        }
    }
    if (!key) { ask(r, RV_CAPACITY); return; }
    for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
        assembly *s = &r->slots[i];
        if (s->bytes && s->frame.id > r->discard_through) r->discard_through = s->frame.id;
        if (s != key) release_slot(r, s);
    }
    r->awaiting_key = true; r->recovery_pending = true; r->reason = RV_CAPACITY;
}
static void notify_recovery(rv_receiver *r) {
    if (r->recovery_pending && (!r->request_sent || r->now - r->last_request >= r->limits.recovery_interval_ms)) {
        rv_recovery request = { r->config, r->last_frame, r->reason };
        r->request_sent = true; r->last_request = r->now;
        r->recovery_sink(r->context, &request);
    }
}
rv_receiver *rv_receiver_create(const rv_config *c, const rv_limits *limits, rv_frame_sink sink, rv_recovery_sink recovery, void *context) {
    if (!config_valid(c) || !limits || !sink || !recovery || !limits->memory_budget ||
        !limits->max_inflight || limits->max_inflight > RV_MAX_INFLIGHT || !limits->frame_ttl_ms || !limits->recovery_interval_ms) return NULL;
    rv_receiver *r = calloc(1, sizeof(*r)); if (!r) return NULL;
    r->config = *c; r->limits = *limits; r->frame_sink = sink; r->recovery_sink = recovery; r->context = context;
    r->awaiting_key = true; r->recovery_pending = true; r->reason = RV_START; return r;
}
rv_result rv_receiver_set_keyframe_ttl(rv_receiver *r, uint64_t ttl_ms) {
    if (!r || r->clock_set || !ttl_ms) return RV_INVALID;
    r->keyframe_ttl_ms = ttl_ms; return RV_OK;
}
rv_result rv_receiver_set_frame_ttl(rv_receiver *r, uint64_t ttl_ms) {
    if (!r || !ttl_ms) return RV_INVALID;
    r->limits.frame_ttl_ms = ttl_ms; return RV_OK;
}
rv_result rv_receiver_set_keyframe_completion_budget(rv_receiver *r) {
    rv_result result = rv_receiver_set_keyframe_ttl(r, r && r->limits.frame_ttl_ms > 1250 ? r->limits.frame_ttl_ms : 1250);
    if (result == RV_OK) r->size_completion_budget = true;
    return result;
}
void rv_receiver_destroy(rv_receiver *r) { if (r) { clear(r); free(r); } }
static rv_result time_update(rv_receiver *r, uint64_t now) {
    if (!r || (r->clock_set && now < r->now)) return RV_INVALID;
    r->clock_set = true; r->now = now; return RV_OK;
}
rv_result rv_receiver_reset(rv_receiver *r, const rv_config *c, uint64_t now) {
    if (!r || !config_valid(c) || time_update(r, now) != RV_OK) return RV_INVALID;
    if (!memcmp(r->config.session, c->session, 16) && r->config.stream == c->stream &&
        c->generation <= r->config.generation) return RV_STALE;
    clear(r); r->config = *c; r->last_frame = 0; r->last_pts = 0; r->discard_through = 0; r->awaiting_key = true;
    r->recovery_pending = true; r->request_sent = false; r->reason = RV_START; return RV_OK;
}
static bool newer_keyframe_in_flight(const rv_receiver *r, const assembly *expired) {
    if (!r->keyframe_ttl_ms || expired->frame.keyframe) return false;
    for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
        const assembly *key = &r->slots[i];
        if (key->bytes && key->frame.keyframe && key->frame.id > expired->frame.id &&
            r->now - key->first_ms < assembly_ttl(r, key)) return true;
    }
    return false;
}
uint64_t rv_receiver_next_tick(const rv_receiver *r) {
    if (!r) return UINT64_MAX;
    uint64_t next = UINT64_MAX;
    if (r->recovery_pending) {
        next = !r->request_sent ? r->now : r->last_request > UINT64_MAX - r->limits.recovery_interval_ms
            ? UINT64_MAX : r->last_request + r->limits.recovery_interval_ms;
    }
    for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
        const assembly *s = &r->slots[i];
        if (!s->bytes) continue;
        uint64_t ttl = assembly_ttl(r, s);
        uint64_t due = s->first_ms > UINT64_MAX - ttl ? UINT64_MAX : s->first_ms + ttl;
        if (due < next) next = due;
    }
    return next;
}
rv_result rv_receiver_tick(rv_receiver *r, uint64_t now) {
    if (time_update(r, now) != RV_OK) return RV_INVALID;
    for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
        assembly *s = &r->slots[i];
        uint64_t ttl = assembly_ttl(r, s);
        if (s->bytes && now - s->first_ms >= ttl) {
            if (newer_keyframe_in_flight(r, s)) {
                if (s->frame.id > r->discard_through) r->discard_through = s->frame.id;
                release_slot(r, s); r->awaiting_key = true;
                continue;
            }
            ask(r, RV_LOSS); break;
        }
    }
    notify_recovery(r); return RV_OK;
}
rv_result rv_receiver_require_keyframe(rv_receiver *r, rv_recovery_reason reason, uint64_t now) {
    if (reason < RV_START || reason > RV_DECODER || time_update(r, now) != RV_OK) return RV_INVALID;
    ask(r, reason); notify_recovery(r); return RV_OK;
}
static assembly *find(rv_receiver *r, uint64_t id) {
    for (uint32_t i = 0; i < r->limits.max_inflight; i++) if (r->slots[i].bytes && r->slots[i].frame.id == id) return &r->slots[i];
    return NULL;
}
static rv_result drain(rv_receiver *r) {
    for (;;) {
        assembly *candidate = NULL;
        for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
            assembly *s = &r->slots[i];
            if (s->bytes && s->received == s->count && s->frame.keyframe &&
                (!candidate || s->frame.id > candidate->frame.id)) candidate = s;
        }
        if (!candidate && !r->awaiting_key && r->last_frame != UINT64_MAX) {
            assembly *s = find(r, r->last_frame + 1);
            if (s && s->received == s->count && s->frame.reference == r->last_frame) candidate = s;
        }
        if (!candidate) return RV_OK;
        if ((r->last_frame && candidate->frame.pts < r->last_pts) ||
            !r->frame_sink(r->context, &r->config, &candidate->frame, candidate->bytes, candidate->total)) {
            ask(r, RV_DECODER); notify_recovery(r); return RV_REJECTED;
        }
        r->last_frame = candidate->frame.id; r->last_pts = candidate->frame.pts;
        if (candidate->frame.keyframe) {
            r->awaiting_key = r->keyframe_ttl_ms && r->discard_through > r->last_frame;
            r->recovery_pending = r->awaiting_key;
        }
        for (uint32_t i = 0; i < r->limits.max_inflight; i++)
            if (r->slots[i].bytes && r->slots[i].frame.id <= r->last_frame) release_slot(r, &r->slots[i]);
    }
}
rv_result rv_receiver_feed(rv_receiver *r, const uint8_t *p, size_t n, uint64_t now) {
    if (!r || !p || n < RV_PACKET_HEADER || memcmp(p, "RVFP", 4) || p[4] != RV_VERSION || p[5] != 1 ||
        get16(p + 6) > 1 || nonzero(p + 76, 4)) return RV_INVALID;
    if (!binding_matches(p, &r->config)) return RV_STALE;
    rv_frame frame = {get64(p + 36), get64(p + 44), get64(p + 52), get16(p + 6) == 1};
    uint32_t total = get32(p + 60), offset = get32(p + 64);
    uint16_t index = get16(p + 68), count = get16(p + 70), length = get16(p + 72), unit = get16(p + 74);
    if (!frame_valid(&frame) || !total || total > r->config.max_frame_bytes || !unit || !length ||
        count > RV_MAX_FRAGMENTS || count != ((uint64_t)total + unit - 1) / unit || index >= count ||
        offset != (uint32_t)index * unit || offset >= total ||
        length != (total - offset < unit ? total - offset : unit) || n != RV_PACKET_HEADER + (size_t)length) return RV_INVALID;
    if (rv_receiver_tick(r, now) != RV_OK) return RV_INVALID;
    assembly *s = find(r, frame.id);
    if (frame.id <= r->last_frame || (frame.id <= r->discard_through &&
        !(r->keyframe_ttl_ms && s && s->frame.keyframe && frame.keyframe))) return RV_STALE;
    if (r->awaiting_key && !frame.keyframe) {
        bool pending_key = false, retained_key = false;
        for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
            assembly *pending = &r->slots[i];
            if (!pending->bytes || !pending->frame.keyframe) continue;
            retained_key = true;
            if (pending->frame.id < frame.id &&
                (!r->keyframe_ttl_ms || pending->frame.id > r->discard_through)) pending_key = true;
        }
        if (!pending_key && (retained_key || frame.reference <= r->discard_through ||
                             frame.reference <= r->last_frame)) {
            if (frame.reference <= r->discard_through) r->discard_through = frame.id;
            notify_recovery(r); return RV_STALE;
        }
    }
    if (!s && r->keyframe_ttl_ms && frame.keyframe) {
        for (uint32_t i = 0; i < r->limits.max_inflight; i++) {
            assembly *old = &r->slots[i];
            if (old->bytes && old->frame.id < frame.id) {
                if (old->frame.id > r->discard_through) r->discard_through = old->frame.id;
                release_slot(r, old); r->awaiting_key = true;
            }
        }
    }
    if (!s) {
        size_t charge = (size_t)total + count;
        if (charge > r->limits.memory_budget || r->memory > r->limits.memory_budget - charge) {
            if (frame.id > r->discard_through) r->discard_through = frame.id;
            ask_capacity(r); notify_recovery(r); return RV_LIMIT;
        }
        for (uint32_t i = 0; i < r->limits.max_inflight; i++) if (!r->slots[i].bytes) { s = &r->slots[i]; break; }
        if (!s) {
            if (frame.id > r->discard_through) r->discard_through = frame.id;
            ask_capacity(r); notify_recovery(r); return RV_LIMIT;
        }
        uint8_t *bytes = malloc(total), *seen = calloc(count, 1);
        if (!bytes || !seen) {
            free(bytes); free(seen); if (frame.id > r->discard_through) r->discard_through = frame.id;
            ask_capacity(r); notify_recovery(r); return RV_NOMEM;
        }
        s->frame = frame; s->first_ms = now; s->total = total; s->count = count; s->unit = unit;
        s->bytes = bytes; s->seen = seen; r->memory += charge;
    } else if (s->frame.reference != frame.reference || s->frame.pts != frame.pts || s->frame.keyframe != frame.keyframe ||
               s->total != total || s->count != count || s->unit != unit) {
        ask(r, RV_CONFLICT); notify_recovery(r); return RV_INVALID;
    }
    if (s->seen[index]) {
        if (memcmp(s->bytes + offset, p + RV_PACKET_HEADER, length)) { ask(r, RV_CONFLICT); notify_recovery(r); return RV_INVALID; }
        return RV_DUPLICATE;
    }
    memcpy(s->bytes + offset, p + RV_PACKET_HEADER, length); s->seen[index] = 1; s->received++;
    return drain(r);
}
size_t rv_receiver_memory(const rv_receiver *r) { return r ? r->memory : 0; }
uint32_t rv_receiver_inflight(const rv_receiver *r) {
    uint32_t count = 0; if (r) for (uint32_t i = 0; i < r->limits.max_inflight; i++) if (r->slots[i].bytes) count++; return count;
}
bool rv_receiver_needs_keyframe(const rv_receiver *r) { return !r || r->awaiting_key; }
uint64_t rv_receiver_last_frame(const rv_receiver *r) { return r ? r->last_frame : 0; }
