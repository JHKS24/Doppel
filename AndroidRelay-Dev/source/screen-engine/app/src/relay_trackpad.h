#ifndef SC_RELAY_TRACKPAD_H
#define SC_RELAY_TRACKPAD_H
#include <SDL3/SDL.h>
void sc_relay_trackpad_install(SDL_Window *window, const SDL_FRect *video_rect);
void sc_relay_trackpad_remove(SDL_Window *window);
void sc_relay_trackpad_set_sensitivity(SDL_Window *window, double scale);
#endif
