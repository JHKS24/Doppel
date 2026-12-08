#ifndef SC_RELAY_TITLEBAR_H
#define SC_RELAY_TITLEBAR_H
#include <SDL3/SDL.h>
#include "relay_chrome_layout.h"
struct sc_controller;
struct sc_screen;
void sc_relay_titlebar_install(SDL_Window *window, struct sc_controller *controller, struct sc_screen *screen);
void sc_relay_titlebar_remove(SDL_Window *window);
void sc_relay_window_restore_geometry(SDL_Window *window);
void sc_relay_window_present(SDL_Window *window);
bool sc_relay_window_fit_content(SDL_Window *window, unsigned width, unsigned height);
void sc_relay_titlebar_update(SDL_Window *window, const char *base64);
bool sc_relay_titlebar_disconnected(SDL_Window *window);
struct sc_relay_insets sc_relay_titlebar_insets(SDL_Window *window);

bool sc_relay_titlebar_blocks_input(SDL_Window *window);
void sc_relay_titlebar_frame_presented(SDL_Window *window);
#endif
