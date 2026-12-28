#ifndef SC_RELAY_UNLOCK_H
#define SC_RELAY_UNLOCK_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>

#include "android/input.h"
#include "android/keycodes.h"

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
enum sc_unlock_action {
    SC_UNLOCK_TOUCH_DOWN, SC_UNLOCK_TOUCH_UP, SC_UNLOCK_TOUCH_MOVE, SC_UNLOCK_TOUCH_CANCEL,
    SC_UNLOCK_KEY_DOWN, SC_UNLOCK_KEY_UP, SC_UNLOCK_TEXT, SC_UNLOCK_KEY_TAP,
};
enum sc_unlock_code {
    SC_UNLOCK_CAPS_LOCK = 0x39, SC_UNLOCK_SCROLL_LOCK = 0x47, SC_UNLOCK_NUM_LOCK = 0x53,
    SC_UNLOCK_VOLUME_MUTE = 0x0c00e2, SC_UNLOCK_VOLUME_UP = 0x0c00e9, SC_UNLOCK_VOLUME_DOWN = 0x0c00ea,
    SC_UNLOCK_RECENTS = 0x0c01a2, SC_UNLOCK_HOME = 0x0c0223, SC_UNLOCK_BACK = 0x0c0224,
    SC_UNLOCK_LANGUAGE = 0x0c029d,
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
            || b[5] > SC_UNLOCK_INVALID || b[6] > SC_UNLOCK_KEY_TAP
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
#define SC_UNLOCK_KEY_LIMIT 256
struct sc_unlock_state {
    uint64_t token, started, first_input;
    uint32_t sequence, sent, touch_sequence, x, y;
    uint16_t width, height;
    uint8_t mode;
    bool down;
    uint8_t keys[SC_UNLOCK_KEY_LIMIT / 8], pressed[SC_UNLOCK_KEY_LIMIT / 8];
};
static inline bool sc_unlock_key_held(const uint8_t *keys, unsigned index) {
    return keys[index / 8] & (1u << (index % 8));
}
static inline void sc_unlock_key_set(uint8_t *keys, unsigned index, bool held) {
    if (held) keys[index / 8] |= 1u << (index % 8);
    else keys[index / 8] &= ~(1u << (index % 8));
}

struct sc_unlock_key { uint32_t code; uint16_t keycode; };
static inline const struct sc_unlock_key *sc_unlock_keys(size_t *count) {
    static const struct sc_unlock_key keys[] = {
        {0x27, AKEYCODE_0}, {0x28, AKEYCODE_ENTER}, {0x29, AKEYCODE_ESCAPE}, {0x2a, AKEYCODE_DEL},
        {0x2b, AKEYCODE_TAB}, {0x2c, AKEYCODE_SPACE}, {0x2d, AKEYCODE_MINUS}, {0x2e, AKEYCODE_EQUALS},
        {0x2f, AKEYCODE_LEFT_BRACKET}, {0x30, AKEYCODE_RIGHT_BRACKET}, {0x31, AKEYCODE_BACKSLASH},
        {0x32, AKEYCODE_BACKSLASH}, {0x33, AKEYCODE_SEMICOLON}, {0x34, AKEYCODE_APOSTROPHE},
        {0x35, AKEYCODE_GRAVE}, {0x36, AKEYCODE_COMMA}, {0x37, AKEYCODE_PERIOD}, {0x38, AKEYCODE_SLASH},
        {SC_UNLOCK_CAPS_LOCK, AKEYCODE_CAPS_LOCK}, {0x46, AKEYCODE_SYSRQ},
        {SC_UNLOCK_SCROLL_LOCK, AKEYCODE_SCROLL_LOCK}, {0x48, AKEYCODE_BREAK}, {0x49, AKEYCODE_INSERT},
        {0x4a, AKEYCODE_MOVE_HOME}, {0x4b, AKEYCODE_PAGE_UP}, {0x4c, AKEYCODE_FORWARD_DEL},
        {0x4d, AKEYCODE_MOVE_END}, {0x4e, AKEYCODE_PAGE_DOWN}, {0x4f, AKEYCODE_DPAD_RIGHT},
        {0x50, AKEYCODE_DPAD_LEFT}, {0x51, AKEYCODE_DPAD_DOWN}, {0x52, AKEYCODE_DPAD_UP},
        {SC_UNLOCK_NUM_LOCK, AKEYCODE_NUM_LOCK}, {0x54, AKEYCODE_NUMPAD_DIVIDE},
        {0x55, AKEYCODE_NUMPAD_MULTIPLY}, {0x56, AKEYCODE_NUMPAD_SUBTRACT}, {0x57, AKEYCODE_NUMPAD_ADD},
        {0x58, AKEYCODE_NUMPAD_ENTER}, {0x62, AKEYCODE_NUMPAD_0}, {0x63, AKEYCODE_NUMPAD_DOT},
        {0x64, AKEYCODE_BACKSLASH}, {0x65, AKEYCODE_MENU}, {0x66, AKEYCODE_POWER}, {0x67, AKEYCODE_NUMPAD_EQUALS},
        {0xe0, AKEYCODE_CTRL_LEFT}, {0xe1, AKEYCODE_SHIFT_LEFT}, {0xe2, AKEYCODE_ALT_LEFT}, {0xe3, AKEYCODE_META_LEFT},
        {0xe4, AKEYCODE_CTRL_RIGHT}, {0xe5, AKEYCODE_SHIFT_RIGHT}, {0xe6, AKEYCODE_ALT_RIGHT}, {0xe7, AKEYCODE_META_RIGHT},
        {SC_UNLOCK_VOLUME_MUTE, AKEYCODE_VOLUME_MUTE}, {SC_UNLOCK_VOLUME_UP, AKEYCODE_VOLUME_UP},
        {SC_UNLOCK_VOLUME_DOWN, AKEYCODE_VOLUME_DOWN}, {SC_UNLOCK_RECENTS, AKEYCODE_APP_SWITCH},
        {SC_UNLOCK_HOME, AKEYCODE_HOME}, {SC_UNLOCK_BACK, AKEYCODE_BACK}, {SC_UNLOCK_LANGUAGE, AKEYCODE_LANGUAGE_SWITCH},
    };
    *count = sizeof(keys) / sizeof(*keys); return keys;
}
static inline uint32_t sc_unlock_keycode(uint32_t code) {
    if (code >= 0x04 && code <= 0x1d) return AKEYCODE_A + code - 0x04;
    if (code >= 0x1e && code <= 0x26) return AKEYCODE_1 + code - 0x1e;
    if (code >= 0x3a && code <= 0x45) return AKEYCODE_F1 + code - 0x3a;
    if (code >= 0x59 && code <= 0x61) return AKEYCODE_NUMPAD_1 + code - 0x59;
    size_t count; const struct sc_unlock_key *keys = sc_unlock_keys(&count);
    for (size_t i = 0; i < count; ++i) if (keys[i].code == code) return keys[i].keycode;
    return AKEYCODE_UNKNOWN;
}
static inline uint32_t sc_unlock_code(uint32_t keycode) {
    if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z) return 0x04 + keycode - AKEYCODE_A;
    if (keycode >= AKEYCODE_1 && keycode <= AKEYCODE_9) return 0x1e + keycode - AKEYCODE_1;
    if (keycode >= AKEYCODE_F1 && keycode <= AKEYCODE_F12) return 0x3a + keycode - AKEYCODE_F1;
    if (keycode >= AKEYCODE_NUMPAD_1 && keycode <= AKEYCODE_NUMPAD_9) return 0x59 + keycode - AKEYCODE_NUMPAD_1;
    size_t count; const struct sc_unlock_key *keys = sc_unlock_keys(&count);
    for (size_t i = 0; i < count; ++i) if (keys[i].keycode == keycode) return keys[i].code;
    return 0;
}
static inline int sc_unlock_key_index(uint32_t code) {
    if (code == SC_UNLOCK_LANGUAGE) return SC_UNLOCK_KEY_LIMIT - 1;
    return code <= 0xe7 && sc_unlock_keycode(code) ? (int) code : -1;
}
static inline uint32_t sc_unlock_key_code(unsigned index) {
    return index == SC_UNLOCK_KEY_LIMIT - 1 ? SC_UNLOCK_LANGUAGE : index;
}
static inline bool sc_unlock_is_tap(uint32_t code) {
    return code > 0xffff && code != SC_UNLOCK_LANGUAGE && sc_unlock_keycode(code);
}
static inline bool sc_unlock_is_scalar(uint32_t value) {
    return value && value <= 0x10ffff && (value < 0xd800 || value > 0xdfff);
}
static inline uint32_t sc_unlock_metastate(uint32_t code, uint8_t modifiers) {
    static const uint32_t bits[] = {
        AMETA_CTRL_ON | AMETA_CTRL_LEFT_ON, AMETA_SHIFT_ON | AMETA_SHIFT_LEFT_ON,
        AMETA_ALT_ON | AMETA_ALT_LEFT_ON, AMETA_META_ON | AMETA_META_LEFT_ON,
        AMETA_CTRL_ON | AMETA_CTRL_RIGHT_ON, AMETA_SHIFT_ON | AMETA_SHIFT_RIGHT_ON,
        AMETA_ALT_ON | AMETA_ALT_RIGHT_ON, AMETA_META_ON | AMETA_META_RIGHT_ON,
    };
    uint32_t result = (code >= 0x54 && code <= 0x63) || code == 0x67 ? AMETA_NUM_LOCK_ON : 0;
    for (unsigned i = 0; i < 8; ++i) if (modifiers & (1u << i)) result |= bits[i];
    return result;
}
static inline uint8_t sc_unlock_modifiers(uint32_t metastate) {
    static const uint32_t bits[] = {AMETA_CTRL_LEFT_ON, AMETA_SHIFT_LEFT_ON, AMETA_ALT_LEFT_ON, AMETA_META_LEFT_ON,
        AMETA_CTRL_RIGHT_ON, AMETA_SHIFT_RIGHT_ON, AMETA_ALT_RIGHT_ON, AMETA_META_RIGHT_ON};
    uint8_t result = 0;
    for (unsigned i = 0; i < 8; ++i) if (metastate & bits[i]) result |= 1u << i;
    return result;
}
static inline uint8_t sc_unlock_caps(uint32_t code, uint8_t modifiers, bool caps) {
    if (!caps || code < 0x04 || code > 0x1d) return modifiers;
    return modifiers & 0x22 ? modifiers & ~0x22 : modifiers | 0x02;
}
static inline bool sc_unlock_ascii(uint32_t value, uint32_t *code, uint8_t *modifiers) {
    static const char plain[] = "1234567890-=[]\\;'`,./ ";
    static const char shifted[] = "!@#$%^&*()_+{}|:\"~<>?";
    static const uint8_t codes[] = {0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27,
        0x2d, 0x2e, 0x2f, 0x30, 0x31, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x2c};
    if (!value || value > 0x7e) return false;
    *modifiers = 0;
    if (value >= 'a' && value <= 'z') { *code = 0x04 + value - 'a'; return true; }
    if (value >= 'A' && value <= 'Z') { *code = 0x04 + value - 'A'; *modifiers = 0x02; return true; }
    const char *at = strchr(plain, (int) value);
    if (at) { *code = codes[at - plain]; return true; }
    at = strchr(shifted, (int) value);
    if (at) { *code = codes[at - shifted]; *modifiers = 0x02; return true; }
    return false;
}
static inline uint32_t sc_unlock_next_scalar(const char **text) {
    const uint8_t *p = (const uint8_t *) *text;
    unsigned more = *p < 0x80 ? 0 : (*p & 0xe0) == 0xc0 ? 1 : (*p & 0xf0) == 0xe0 ? 2 : (*p & 0xf8) == 0xf0 ? 3 : 4;
    if (more == 4) return 0;
    uint32_t value = more ? *p & (0x3f >> more) : *p;
    for (unsigned i = 1; i <= more; ++i) {
        if ((p[i] & 0xc0) != 0x80) return 0;
        value = (value << 6) | (p[i] & 0x3f);
    }
    *text += more + 1;
    return sc_unlock_is_scalar(value) ? value : 0;
}
static inline void sc_unlock_utf8(uint32_t value, char *out) {
    if (value < 0x80) { *out++ = (char) value; }
    else {
        unsigned more = value < 0x800 ? 1 : value < 0x10000 ? 2 : 3;
        *out++ = (char) ((0xff00 >> (more + 1)) | (value >> (6 * more)));
        while (more--) *out++ = (char) (0x80 | ((value >> (6 * more)) & 0x3f));
    }
    *out = '\0';
}
static inline bool sc_unlock_same_size(const struct sc_unlock_state *s, uint16_t w, uint16_t h) {
    return w > 1 && h > 1 && s->width == w && s->height == h;
}
static inline bool sc_unlock_expired(const struct sc_unlock_state *s, uint64_t now) {
    return s->mode && (now < s->started || now - s->started >= UINT64_C(60000000));
}
static inline bool sc_unlock_step(struct sc_unlock_state *s, const struct sc_unlock_packet *p) {
    if (!s->mode || p->token != s->token || p->sequence != s->sequence + 1 || s->sequence >= 4096) return false;
    if (p->action <= SC_UNLOCK_TOUCH_CANCEL) {
        if (!sc_unlock_same_size(s, p->width, p->height) || p->x >= s->width || p->y >= s->height
                || (p->action == SC_UNLOCK_TOUCH_DOWN ? s->down : !s->down)) return false;
        s->x = p->x; s->y = p->y; s->touch_sequence = p->sequence;
        s->down = p->action == SC_UNLOCK_TOUCH_DOWN || p->action == SC_UNLOCK_TOUCH_MOVE;
    } else if (p->action <= SC_UNLOCK_KEY_UP) {
        int index = sc_unlock_key_index(p->x);
        uint32_t repeat = p->y >> 8;
        if (index < 0) return false;
        bool held = sc_unlock_key_held(s->keys, index), down = p->action == SC_UNLOCK_KEY_DOWN;
        if (down ? held && !repeat : !held || repeat) return false;
        sc_unlock_key_set(s->keys, index, down);
        if (down) sc_unlock_key_set(s->pressed, index, true);
    } else if (p->action == SC_UNLOCK_TEXT ? !sc_unlock_is_scalar(p->x)
            : p->action != SC_UNLOCK_KEY_TAP || !sc_unlock_is_tap(p->x)) return false;
    s->sequence = p->sequence;
    return true;
}
#endif
