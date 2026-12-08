#ifndef SC_RELAY_PRESENT_TRACE_H
#define SC_RELAY_PRESENT_TRACE_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <SDL3/SDL.h>


bool sc_relay_present_trace_install(SDL_Renderer *renderer);
void sc_relay_present_trace_arm(void);
void sc_relay_present_trace_disarm(void);
void sc_relay_present_trace_submitted(FILE *output);

#endif
