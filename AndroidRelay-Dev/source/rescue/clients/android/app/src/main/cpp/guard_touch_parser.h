#ifndef RELAY_GUARD_TOUCH_PARSER_H
#define RELAY_GUARD_TOUCH_PARSER_H
#include <stdint.h>
#include <string.h>

#define GUARD_TOUCH_SLOTS 16
struct guard_touch_slot { int tracking, x, y; };
struct guard_touch_parser {
    struct guard_touch_slot slots[GUARD_TOUCH_SLOTS];
    int slot, previous_count, previous_slot, x, y;
};
struct guard_touch_sample { int action, x, y, count; };

static int guard_touch_coordinate(int64_t value, int64_t minimum, int64_t maximum) {
    if (value <= minimum) return 0;
    if (value >= maximum) return 1000000;
    return (int) ((value - minimum) * 1000000 / (maximum - minimum));
}

static void guard_touch_reset(struct guard_touch_parser *p, int slot) {
    memset(p, 0, sizeof(*p));
    p->slot = slot;
    for (int i = 0; i < GUARD_TOUCH_SLOTS; ++i) p->slots[i].tracking = -1;
    p->previous_slot = -1;
}

static int guard_touch_frame(struct guard_touch_parser *p, struct guard_touch_sample *out) {
    int count = 0, first = -1;
    for (int i = 0; i < GUARD_TOUCH_SLOTS; ++i) if (p->slots[i].tracking >= 0) {
        ++count; if (first < 0) first = i;
    }
    int previous = p->previous_count, old_slot = p->previous_slot;
    p->previous_count = count; p->previous_slot = first;
    if (!count && !previous) return 0;
    if (count == 1) { p->x = p->slots[first].x; p->y = p->slots[first].y; }
    out->x = p->x; out->y = p->y; out->count = count ? count : 1;
    if (count > 1 || previous > 1 || (count == 1 && previous == 1 && old_slot != first)) out->action = 3;
    else if (!previous) out->action = 0;
    else if (!count) out->action = 1;
    else out->action = 2;
    return 1;
}
#endif
