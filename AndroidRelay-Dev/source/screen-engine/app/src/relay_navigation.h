#ifndef SC_RELAY_NAVIGATION_H
#define SC_RELAY_NAVIGATION_H

#include <SDL3/SDL.h>
#include "android/input.h"
#include "android/keycodes.h"
#include "controller.h"

static inline bool
sc_relay_process_escape(struct sc_controller *controller,
                        const SDL_KeyboardEvent *event, bool available) {
    if (event->key != SDLK_ESCAPE
            || (event->mod & (SDL_KMOD_CTRL | SDL_KMOD_SHIFT
                           | SDL_KMOD_ALT | SDL_KMOD_GUI))) {
        return false;
    }
    if (available && controller && event->type == SDL_EVENT_KEY_DOWN
            && !event->repeat) {
        struct sc_control_msg msg = {0};
        msg.type = SC_CONTROL_MSG_TYPE_INJECT_KEYCODE;
        msg.inject_keycode.keycode = AKEYCODE_BACK;
        msg.inject_keycode.action = AKEY_EVENT_ACTION_DOWN;
        if (sc_controller_push_msg(controller, &msg)) {
            msg.inject_keycode.action = AKEY_EVENT_ACTION_UP;
            sc_controller_push_msg(controller, &msg);
        }
    }
    return true;
}
#endif
