#ifndef INTERACTION_CORE_H
#define INTERACTION_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define IC_WIRE_SIZE 80u
#define IC_UNITS_PER_POINT 1024
#define IC_BUTTON_LEFT 1u
#define IC_BUTTON_RIGHT 2u
#define IC_BUTTON_MIDDLE 4u
#define IC_BUTTON_MASK 7u
#define IC_EFFECT_CAPACITY 4u

typedef enum { IC_ABSOLUTE = 1, IC_RELATIVE = 2, IC_SCROLL = 3 } ic_mode;
typedef enum {
    IC_MOTION = 1, IC_DOWN = 2, IC_UP = 3, IC_CANCEL = 4,
    IC_SCROLL_BEGIN = 5, IC_SCROLL_END = 6
} ic_kind;
typedef enum {
    IC_OK = 0, IC_PENDING = 1, IC_DUPLICATE = 2,
    IC_INVALID = -1, IC_STALE = -2, IC_RESYNC = -3,
    IC_CLOSED = -4, IC_OVERFLOW = -5
} ic_result;
typedef struct { uint64_t high, low; } ic_session;
typedef struct { int64_t coordinate_limit; } ic_config;
typedef struct {
    ic_session session;
    uint64_t epoch, geometry;
    ic_mode mode;
} ic_binding;
typedef struct {
    ic_binding binding;
    ic_kind kind;
    uint16_t buttons;
    uint64_t motion_seq, critical_serial, barrier;
    int64_t x, y;
} ic_packet;
typedef enum {
    IC_EFFECT_ABSOLUTE = 1, IC_EFFECT_RELATIVE = 2,
    IC_EFFECT_BUTTONS = 3, IC_EFFECT_SCROLL_BEGIN = 4,
    IC_EFFECT_SCROLL_END = 5, IC_EFFECT_RELEASE_ALL = 6
} ic_effect_kind;
typedef struct {
    ic_effect_kind kind;
    int64_t x, y;
    uint16_t buttons;
} ic_effect;
typedef struct { size_t count; ic_effect items[IC_EFFECT_CAPACITY]; } ic_effects;
typedef struct {
    uint64_t critical_applied, motion_applied, motion_settled;
    bool pending_motion, resync_required, active;
} ic_progress;
typedef struct {
    ic_binding binding;
    ic_config config;
    uint64_t critical, settled, applied, seen;
    int64_t x, y;
    uint16_t held;
    bool active, resync, scrolling, pending;
    ic_packet pending_packet;
} ic_receiver;
typedef struct {
    ic_binding binding;
    ic_config config;
    uint64_t critical, motion;
    int64_t x, y;
    uint16_t held;
    bool active, scrolling, pending;
    ic_packet pending_packet;
} ic_sender;

ic_result ic_coordinate_from_double(double points, ic_config config, int64_t *out);
ic_result ic_encode(const ic_packet *packet, ic_config config, uint8_t *out, size_t length);
ic_result ic_decode(const uint8_t *bytes, size_t length, ic_config config, ic_packet *out);

ic_result ic_receiver_init(ic_receiver *receiver, ic_binding binding, ic_config config);
ic_result ic_receiver_rebind(ic_receiver *receiver, ic_binding binding, ic_effects *effects);
ic_result ic_receiver_accept(ic_receiver *receiver, const ic_packet *packet, ic_effects *effects);
void ic_receiver_disconnect(ic_receiver *receiver, ic_effects *effects);
ic_progress ic_receiver_progress(const ic_receiver *receiver);

ic_result ic_sender_init(ic_sender *sender, ic_binding binding, ic_config config);
ic_result ic_sender_absolute(ic_sender *sender, int64_t x, int64_t y);
ic_result ic_sender_relative(ic_sender *sender, int64_t dx, int64_t dy);
bool ic_sender_pop_motion(ic_sender *sender, ic_packet *out);
ic_result ic_sender_critical(ic_sender *sender, ic_kind kind, uint16_t button, ic_packet *out);
void ic_sender_disconnect(ic_sender *sender);

#endif
