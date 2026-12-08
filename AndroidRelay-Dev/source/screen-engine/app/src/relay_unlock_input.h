#ifndef SC_RELAY_UNLOCK_INPUT_H
#define SC_RELAY_UNLOCK_INPUT_H

#include <stdbool.h>
#include <stdint.h>
struct sc_controller;

bool sc_relay_unlock_input_start(struct sc_controller *controller);
void sc_relay_unlock_input_stop(void);
bool sc_relay_unlock_input_is_user(uint64_t type);

#endif
