#ifndef SC_RELAY_UNLOCK_H
#define SC_RELAY_UNLOCK_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>

#define SC_UNLOCK_PACKET_SIZE 36
#define SC_UNLOCK_LINE_SIZE (7 + 2 * SC_UNLOCK_PACKET_SIZE)
enum sc_unlock_op {
    SC_UNLOCK_PROBE = 1, SC_UNLOCK_RECORD, SC_UNLOCK_STOP_RECORD,
    SC_UNLOCK_REPLAY, SC_UNLOCK_STEP, SC_UNLOCK_END, SC_UNLOCK_STATUS,
    SC_UNLOCK_READY = 101, SC_UNLOCK_RECORDING, SC_UNLOCK_EVENT,
    SC_UNLOCK_RECORDED, SC_UNLOCK_REPLAYING, SC_UNLOCK_SENT, SC_UNLOCK_ENDED, SC_UNLOCK_RECORD_REQUESTED,
};
enum sc_unlock_reason {
    SC_UNLOCK_OK, SC_UNLOCK_TIMEOUT, SC_UNLOCK_UNSUPPORTED,
    SC_UNLOCK_GEOMETRY, SC_UNLOCK_CANCELLED, SC_UNLOCK_LIMIT,
    SC_UNLOCK_USER, SC_UNLOCK_IO, SC_UNLOCK_INVALID,
};
struct sc_unlock_packet {
    uint8_t op, reason, action;
    uint64_t token;
    uint32_t sequence, x, y, elapsed_us;
    uint16_t width, height;
};
static inline void sc_unlock_wipe(void *p, size_t n) {
    volatile unsigned char *b = p;
    while (n--) *b++ = 0;
}
static inline uint64_t sc_unlock_read(const uint8_t *p, size_t n) {
    uint64_t v = 0; while (n--) v = (v << 8) | *p++; return v;
}
static inline void sc_unlock_write(uint8_t *p, uint64_t v, size_t n) {
    while (n) { p[--n] = v & 255; v >>= 8; }
}
static inline void sc_unlock_encode(const struct sc_unlock_packet *p, uint8_t *b) {
    memset(b, 0, SC_UNLOCK_PACKET_SIZE); memcpy(b, "RU01", 4);
    b[4] = p->op; b[5] = p->reason; b[6] = p->action;
    sc_unlock_write(b + 8, p->token, 8); sc_unlock_write(b + 16, p->sequence, 4);
    sc_unlock_write(b + 20, p->width, 2); sc_unlock_write(b + 22, p->height, 2);
    sc_unlock_write(b + 24, p->x, 4); sc_unlock_write(b + 28, p->y, 4);
    sc_unlock_write(b + 32, p->elapsed_us, 4);
}
static inline bool sc_unlock_decode(const uint8_t *b, struct sc_unlock_packet *p) {
    if (memcmp(b, "RU01", 4) || b[7] || !sc_unlock_read(b + 8, 8)
            || b[5] > SC_UNLOCK_INVALID || b[6] > 3
            || !((b[4] >= SC_UNLOCK_PROBE && b[4] <= SC_UNLOCK_STATUS)
                || (b[4] >= SC_UNLOCK_READY && b[4] <= SC_UNLOCK_RECORD_REQUESTED))) return false;
    *p = (struct sc_unlock_packet) {
        .op = b[4], .reason = b[5], .action = b[6],
        .token = sc_unlock_read(b + 8, 8), .sequence = sc_unlock_read(b + 16, 4),
        .width = sc_unlock_read(b + 20, 2), .height = sc_unlock_read(b + 22, 2),
        .x = sc_unlock_read(b + 24, 4), .y = sc_unlock_read(b + 28, 4),
        .elapsed_us = sc_unlock_read(b + 32, 4),
    };
    return true;
}
static inline int sc_unlock_hex(char c) {
    return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}
static inline bool sc_unlock_command(const char *line, size_t n, struct sc_unlock_packet *p) {
    if (n != SC_UNLOCK_LINE_SIZE || memcmp(line, "UNLOCK ", 7)) return false;
    uint8_t bytes[SC_UNLOCK_PACKET_SIZE]; bool ok = true;
    for (size_t i = 0; i < sizeof(bytes); ++i) {
        int a = sc_unlock_hex(line[7 + 2*i]), b = sc_unlock_hex(line[8 + 2*i]);
        if (a < 0 || b < 0) { ok = false; break; }
        bytes[i] = (a << 4) | b;
    }
    ok = ok && sc_unlock_decode(bytes, p) && p->op >= SC_UNLOCK_PROBE && p->op <= SC_UNLOCK_STATUS;
    sc_unlock_wipe(bytes, sizeof(bytes)); return ok;
}

struct sc_unlock_presentation { uint8_t activity; bool can_record; uint32_t step_count; };
struct sc_unlock_state {
    uint64_t token, started, first_input;
    uint32_t sequence, sent, x, y;
    uint16_t width, height;
    uint8_t mode;
    bool down;
};
static inline bool sc_unlock_same_size(const struct sc_unlock_state *s, uint16_t w, uint16_t h) {
    return w > 1 && h > 1 && s->width == w && s->height == h;
}
static inline bool sc_unlock_expired(const struct sc_unlock_state *s, uint64_t now) {
    return s->mode && (now < s->started || now - s->started >= UINT64_C(60000000));
}
static inline bool sc_unlock_step(struct sc_unlock_state *s, const struct sc_unlock_packet *p) {
    if (!s->mode || p->token != s->token || p->sequence != s->sequence + 1
            || !sc_unlock_same_size(s, p->width, p->height)
            || p->x >= s->width || p->y >= s->height || p->action > 3
            || (p->action == 0 ? s->down : !s->down) || s->sequence >= 4096) return false;
    s->sequence = p->sequence; s->x = p->x; s->y = p->y;
    s->down = p->action == 0 || p->action == 2;
    return true;
}
#endif
