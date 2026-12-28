#ifndef SC_RELAY_UNLOCK_INPUT_H
#define SC_RELAY_UNLOCK_INPUT_H

#include <stdbool.h>
#include <stdint.h>
#include <SDL3/SDL_events.h>
struct sc_controller;

bool sc_relay_unlock_input_start(struct sc_controller *controller);
void sc_relay_unlock_input_stop(void);
bool sc_relay_unlock_input_is_user(uint64_t type);
bool sc_relay_unlock_input_is_modifier_press(uint16_t key, uint64_t flags);

static inline bool sc_relay_unlock_event_is_user(const SDL_Event *event) {
    switch (event->type) {
        case SDL_EVENT_KEY_DOWN: case SDL_EVENT_TEXT_INPUT: case SDL_EVENT_MOUSE_BUTTON_DOWN:
        case SDL_EVENT_FINGER_DOWN: case SDL_EVENT_FINGER_MOTION:
            return true;
        case SDL_EVENT_TEXT_EDITING: return event->edit.text && *event->edit.text;
        case SDL_EVENT_MOUSE_MOTION: return event->motion.state;
        case SDL_EVENT_MOUSE_WHEEL: return event->wheel.x || event->wheel.y;
        default: return false;
    }
}

#endif
