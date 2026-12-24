#ifndef SC_RELAY_KEYBOARD_SYNC_H
#define SC_RELAY_KEYBOARD_SYNC_H
#include <stdbool.h>
#include <stdint.h>
#include <SDL3/SDL_events.h>

struct sc_keyboard_switch_shortcut { unsigned key, modifiers; };
struct sc_keyboard_switch_config {
    bool caps;
    struct sc_keyboard_switch_shortcut shortcuts[2];
    unsigned count;
};
bool sc_keyboard_sync_matches(const struct sc_keyboard_switch_config *config,
                             unsigned native_key, unsigned modifiers, SDL_Scancode scancode);
bool sc_keyboard_sync_is_enabled(void);
void sc_keyboard_sync_apply(bool enabled, struct sc_keyboard_switch_config config);
void sc_keyboard_sync_set_enabled(bool enabled);
void sc_keyboard_sync_refresh(void);
bool sc_keyboard_sync_filter(const SDL_KeyboardEvent *event);
uint16_t sc_keyboard_sync_lock_diff(uint16_t diff);
#ifdef __OBJC__
@class NSDictionary;
void sc_keyboard_sync_config(struct sc_keyboard_switch_config *out, bool caps, NSDictionary *hotkeys);
#endif
#endif
