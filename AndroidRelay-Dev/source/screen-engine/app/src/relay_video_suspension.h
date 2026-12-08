#ifndef SC_RELAY_VIDEO_SUSPENSION_H
#define SC_RELAY_VIDEO_SUSPENSION_H

#include <stdbool.h>
#include <SDL3/SDL_events.h>

struct sc_controller;

struct sc_relay_video_suspension {
    struct sc_controller *controller;
    bool (*notify_owner)(bool paused);
    SDL_WindowID window_id;
    bool enabled;
    bool shown;
    bool hidden;
    bool minimized;
    bool app_hidden;
    bool paused;
};

void sc_relay_video_suspension_handle_event(struct sc_relay_video_suspension *state,
                                           const SDL_Event *event);
bool sc_relay_video_suspension_notify_owner(bool paused);

#ifdef __APPLE__
void *sc_relay_video_visibility_watch(SDL_WindowID window_id);
void sc_relay_video_visibility_unwatch(void *observer);
#endif

#endif
