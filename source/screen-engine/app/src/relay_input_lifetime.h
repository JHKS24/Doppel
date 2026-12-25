#ifndef SC_RELAY_INPUT_LIFETIME_H
#define SC_RELAY_INPUT_LIFETIME_H
#include <SDL3/SDL.h>
#include <string.h>
#include <math.h>

struct sc_relay_inputs {
    SDL_Event keys[SDL_SCANCODE_COUNT];
    SDL_Event mouse[8];
    SDL_Event fingers[16];
};
static inline bool sc_relay_terminal(const SDL_Event *event) {
    return event->type == SDL_EVENT_KEY_UP || event->type == SDL_EVENT_MOUSE_BUTTON_UP
        || event->type == SDL_EVENT_FINGER_UP || event->type == SDL_EVENT_FINGER_CANCELED;
}
static inline void sc_relay_track(struct sc_relay_inputs *state, const SDL_Event *event) {
    if ((event->type == SDL_EVENT_KEY_DOWN || event->type == SDL_EVENT_KEY_UP)
            && event->key.scancode > 0 && event->key.scancode < SDL_SCANCODE_COUNT) {
        state->keys[event->key.scancode] = *event;
    } else if ((event->type == SDL_EVENT_MOUSE_BUTTON_DOWN || event->type == SDL_EVENT_MOUSE_BUTTON_UP)
            && event->button.button < 8) state->mouse[event->button.button] = *event;
    else if (event->type == SDL_EVENT_MOUSE_MOTION && isfinite(event->motion.x) && isfinite(event->motion.y)) {
        for (unsigned i = 0; i < 8; ++i) {
            SDL_MouseButtonEvent *press = &state->mouse[i].button;
            if (press->type == SDL_EVENT_MOUSE_BUTTON_DOWN && press->which == event->motion.which) {
                press->x = event->motion.x;
                press->y = event->motion.y;
            }
        }
    } else if (event->type == SDL_EVENT_FINGER_DOWN || event->type == SDL_EVENT_FINGER_MOTION
            || event->type == SDL_EVENT_FINGER_UP || event->type == SDL_EVENT_FINGER_CANCELED) {
        if (event->type == SDL_EVENT_FINGER_CANCELED) {
            for (unsigned i = 0; i < 16; ++i)
                if (state->fingers[i].tfinger.touchID == event->tfinger.touchID) state->fingers[i].type = 0;
            return;
        }
        int vacant = -1;
        for (unsigned i = 0; i < 16; ++i) {
            SDL_Event *slot = &state->fingers[i];
            if (slot->type && slot->tfinger.fingerID == event->tfinger.fingerID
                    && slot->tfinger.touchID == event->tfinger.touchID) {
                *slot = *event;
                if (sc_relay_terminal(event)) slot->type = 0;
                return;
            }
            if (!slot->type) vacant = i;
        }
        if (vacant >= 0 && event->type == SDL_EVENT_FINGER_DOWN) state->fingers[vacant] = *event;
    }
}
typedef void (*sc_relay_release_fn)(void *, const SDL_Event *);
static inline void sc_relay_cancel_inputs(struct sc_relay_inputs *state, sc_relay_release_fn send, void *owner) {
    for (unsigned i = 0; i < SDL_SCANCODE_COUNT; ++i) if (state->keys[i].type == SDL_EVENT_KEY_DOWN) {
        SDL_Event event = state->keys[i]; event.type = SDL_EVENT_KEY_UP;
        event.key.mod &= SDL_KMOD_CAPS | SDL_KMOD_NUM | SDL_KMOD_SCROLL;
        event.key.down = false; event.key.repeat = false; send(owner, &event);
    }
    for (unsigned i = 0; i < 8; ++i) if (state->mouse[i].type == SDL_EVENT_MOUSE_BUTTON_DOWN) {
        SDL_Event event = state->mouse[i]; event.type = SDL_EVENT_MOUSE_BUTTON_UP;
        event.button.down = false; send(owner, &event);
    }
    for (unsigned i = 0; i < 16; ++i) if (state->fingers[i].type) {
        SDL_Event event = state->fingers[i]; event.type = SDL_EVENT_FINGER_CANCELED;
        event.tfinger.pressure = 0; send(owner, &event);
    }
    memset(state, 0, sizeof(*state));
}
static inline void sc_relay_set_input_paused(struct sc_relay_inputs *state, bool *paused,
        bool next, sc_relay_release_fn send, void *owner) {
    bool release = next && !*paused;
    if (release) sc_relay_cancel_inputs(state, send, owner);
    *paused = next;
}
#endif
