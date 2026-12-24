#ifndef SC_RELAY_COMMAND_H
#define SC_RELAY_COMMAND_H

#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include "relay_unlock.h"

struct sc_relay_command_parser {
    char line[32769];
    size_t size;
    bool overflow;
    char guard_token[17];
    struct sc_unlock_packet unlock;
};

enum sc_relay_command {
    SC_RELAY_COMMAND_NONE,
    SC_RELAY_COMMAND_RESET_VIDEO,
    SC_RELAY_COMMAND_ROTATE_DEVICE,
    SC_RELAY_COMMAND_SHOW_WINDOW,
    SC_RELAY_COMMAND_UI_STATE,
    SC_RELAY_COMMAND_SECURE_BUTTONS,
    SC_RELAY_COMMAND_AWAIT_FRAME,
    SC_RELAY_COMMAND_UNLOCK,
    SC_RELAY_COMMAND_KEYBOARD_ON,
    SC_RELAY_COMMAND_KEYBOARD_OFF,
    SC_RELAY_COMMAND_KEYBOARD_SWITCH,
    SC_RELAY_COMMAND_GUARD_HOLD,
    SC_RELAY_COMMAND_GUARD_CONTENT,
    SC_RELAY_COMMAND_GUARD_END,
};

struct sc_relay_guard_request {
    enum sc_relay_command command;
    char token[17];
};

static inline bool sc_relay_guard_token(const char *value) {
    for (unsigned i = 0; i < 16; ++i) {
        if (!((value[i] >= '0' && value[i] <= '9')
                || (value[i] >= 'a' && value[i] <= 'f'))) return false;
    }
    return true;
}

static inline bool sc_relay_base64(const char *value, size_t size) {
    for (size_t i = 0; i < size; ++i) {
        char c = value[i];
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
                || (c >= '0' && c <= '9') || c == '+' || c == '/' || c == '=')) return false;
    }
    return size > 0;
}

static inline enum sc_relay_command
sc_relay_command_feed(struct sc_relay_command_parser *parser, char byte) {
    if (byte == '\n') {
        enum sc_relay_command command = SC_RELAY_COMMAND_NONE;
        if (!parser->overflow) {
            if (parser->size == 11 && !memcmp(parser->line, "RESET_VIDEO", 11)) {
                command = SC_RELAY_COMMAND_RESET_VIDEO;
            } else if (parser->size == 13 && !memcmp(parser->line, "ROTATE_DEVICE", 13)) {
                command = SC_RELAY_COMMAND_ROTATE_DEVICE;
            } else if (parser->size == 11 && !memcmp(parser->line, "SHOW_WINDOW", 11)) {
                command = SC_RELAY_COMMAND_SHOW_WINDOW;
            } else if (parser->size > 9 && parser->size <= 32768 && !memcmp(parser->line, "UI_STATE ", 9)) {
                if (sc_relay_base64(parser->line + 9, parser->size - 9)) { parser->line[parser->size] = '\0'; command = SC_RELAY_COMMAND_UI_STATE; }
            } else if (parser->size > 15 && !memcmp(parser->line, "SECURE_BUTTONS ", 15)) {
                if (sc_relay_base64(parser->line + 15, parser->size - 15)) {
                    parser->line[parser->size] = '\0'; command = SC_RELAY_COMMAND_SECURE_BUTTONS;
                }
            } else if (parser->size == 15 && !memcmp(parser->line, "KEYBOARD_SYNC 1", 15)) {
                command = SC_RELAY_COMMAND_KEYBOARD_ON;
            } else if (parser->size == 15 && !memcmp(parser->line, "KEYBOARD_SYNC 0", 15)) {
                command = SC_RELAY_COMMAND_KEYBOARD_OFF;
            } else if (parser->size == 15 && !memcmp(parser->line, "KEYBOARD_SWITCH", 15)) {
                command = SC_RELAY_COMMAND_KEYBOARD_SWITCH;
            } else if (sc_unlock_command(parser->line, parser->size, &parser->unlock)) {
                command = SC_RELAY_COMMAND_UNLOCK;
            } else {
                size_t prefix = 0;
                if (parser->size == 28 && !memcmp(parser->line, "AWAIT_FRAME ", 12)) {
                    command = SC_RELAY_COMMAND_AWAIT_FRAME; prefix = 12;
                } else if (parser->size == 27 && !memcmp(parser->line, "GUARD_HOLD ", 11)) {
                    command = SC_RELAY_COMMAND_GUARD_HOLD; prefix = 11;
                } else if (parser->size == 30 && !memcmp(parser->line, "GUARD_CONTENT ", 14)) {
                    command = SC_RELAY_COMMAND_GUARD_CONTENT; prefix = 14;
                } else if (parser->size == 26 && !memcmp(parser->line, "GUARD_END ", 10)) {
                    command = SC_RELAY_COMMAND_GUARD_END; prefix = 10;
                }
                if (prefix && sc_relay_guard_token(parser->line + prefix)) {
                    memcpy(parser->guard_token, parser->line + prefix, 16);
                    parser->guard_token[16] = '\0';
                } else { command = SC_RELAY_COMMAND_NONE; }
            }
        }
        if (command != SC_RELAY_COMMAND_UI_STATE && command != SC_RELAY_COMMAND_SECURE_BUTTONS)
            sc_unlock_wipe(parser->line, parser->size);
        parser->size = 0;
        parser->overflow = false;
        return command;
    }
    if (!parser->overflow) {
        if (parser->size < sizeof(parser->line) - 1) {
            parser->line[parser->size++] = byte;
        } else {
            parser->overflow = true;
        }
    }
    return SC_RELAY_COMMAND_NONE;
}

#endif
