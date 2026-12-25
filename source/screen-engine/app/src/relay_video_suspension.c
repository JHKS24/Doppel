#include "relay_video_suspension.h"
#include <stdio.h>

#include "controller.h"
#include "events.h"
#include "util/log.h"

bool
sc_relay_video_suspension_notify_owner(bool paused) {
    return fprintf(stderr, "ANDROID_RELAY_VIDEO_VISIBILITY_V1 %d\n", paused) > 0
        && fflush(stderr) == 0;
}

void
sc_relay_video_suspension_handle_event(struct sc_relay_video_suspension *state,
                                      const SDL_Event *event) {
    if (!state->enabled || (!state->controller && !state->notify_owner)) return;
    switch (event->type) {
        case SC_EVENT_RELAY_APP_VISIBILITY:
            if (event->user.windowID != state->window_id) return;
            state->app_hidden = event->user.code != 0;
            break;
        case SDL_EVENT_WINDOW_HIDDEN:
        case SDL_EVENT_WINDOW_SHOWN:
        case SDL_EVENT_WINDOW_MINIMIZED:
        case SDL_EVENT_WINDOW_RESTORED:
            if (event->window.windowID != state->window_id) return;
            switch (event->type) {
                case SDL_EVENT_WINDOW_HIDDEN: state->hidden = true; break;
                case SDL_EVENT_WINDOW_SHOWN:
                    state->hidden = false;
                    state->shown = true;
                    break;
                case SDL_EVENT_WINDOW_MINIMIZED: state->minimized = true; break;
                case SDL_EVENT_WINDOW_RESTORED: state->minimized = false; break;
            }
            break;
        default:
            return;
    }
    if (!state->shown) return;
    bool paused = state->hidden || state->minimized || state->app_hidden;
    if (paused == state->paused) return;
    if (state->notify_owner) {
        if (state->notify_owner(paused)) state->paused = paused;
        else LOGE("Could not forward video visibility");
        return;
    }
    struct sc_control_msg msg = {
        .type = SC_CONTROL_MSG_TYPE_SET_VIDEO_PAUSED,
        .set_video_paused.paused = paused,
    };
    if (sc_controller_push_msg(state->controller, &msg)) {
        state->paused = paused;
        if (!sc_relay_video_suspension_notify_owner(paused)) {
            LOGW("Could not report video visibility");
        }
    } else {
        LOGE("Could not queue video visibility control");
    }
}
