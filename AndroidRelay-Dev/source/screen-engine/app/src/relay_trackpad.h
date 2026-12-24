#ifndef SC_RELAY_TRACKPAD_H
#define SC_RELAY_TRACKPAD_H
#include <SDL3/SDL.h>
#ifdef __OBJC__
@protocol RelayScrollOverlay
@end
#endif
void sc_relay_trackpad_install(SDL_Window *window, const SDL_FRect *video_rect);
void sc_relay_trackpad_remove(SDL_Window *window);
void sc_relay_trackpad_set_blocked(SDL_Window *window, bool blocked);
void sc_relay_trackpad_set_sensitivity(SDL_Window *window, double scale);
#endif
