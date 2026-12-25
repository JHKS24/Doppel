#import <Foundation/Foundation.h>
#include "relay_keyboard_sync.h"
#include <string.h>

static bool enabled;
static bool suppressed[SDL_SCANCODE_COUNT];
static struct sc_keyboard_switch_config config;

void sc_keyboard_sync_config(struct sc_keyboard_switch_config *out, bool caps, NSDictionary *hotkeys) {
    memset(out, 0, sizeof(*out)); out->caps = caps;
    for (NSString *key in @[@"60", @"61"]) {
        NSDictionary *item = hotkeys[key];
        if (![item isKindOfClass:NSDictionary.class] || ![item[@"enabled"] boolValue]) continue;
        NSDictionary *value = item[@"value"];
        NSArray *parameters = [value isKindOfClass:NSDictionary.class] ? value[@"parameters"] : nil;
        if (![parameters isKindOfClass:NSArray.class] || parameters.count != 3) continue;
        if (![parameters[1] isKindOfClass:NSNumber.class] || ![parameters[2] isKindOfClass:NSNumber.class]) continue;
        out->shortcuts[out->count++] = (struct sc_keyboard_switch_shortcut) {
            [parameters[1] unsignedIntValue], [parameters[2] unsignedIntValue] & 0x1e0000
        };
    }
}
void sc_keyboard_sync_refresh(void) {
    CFPropertyListRef caps = CFPreferencesCopyValue(CFSTR("TISRomanSwitchState"),
        kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPropertyListRef keys = CFPreferencesCopyAppValue(CFSTR("AppleSymbolicHotKeys"), CFSTR("com.apple.symbolichotkeys"));
    bool use_caps = caps && CFGetTypeID(caps) == CFNumberGetTypeID() && [(__bridge NSNumber *)caps intValue] == 1;
    NSDictionary *hotkeys = keys && CFGetTypeID(keys) == CFDictionaryGetTypeID() ? (__bridge NSDictionary *)keys : nil;
    sc_keyboard_sync_config(&config, use_caps, hotkeys);
    if (caps) CFRelease(caps);
    if (keys) CFRelease(keys);
}
bool sc_keyboard_sync_is_enabled(void) { return enabled; }
void sc_keyboard_sync_apply(bool value, struct sc_keyboard_switch_config settings) {
    enabled = value; config = settings;
}
void sc_keyboard_sync_set_enabled(bool value) {
    enabled = value;
    if (enabled) sc_keyboard_sync_refresh();
}
bool sc_keyboard_sync_matches(const struct sc_keyboard_switch_config *c,
                             unsigned key, unsigned modifiers, SDL_Scancode scancode) {
    if (scancode == SDL_SCANCODE_LANG1) return true;
    if (c->caps && scancode == SDL_SCANCODE_CAPSLOCK) return true;
    for (unsigned i = 0; i < c->count; ++i)
        if (c->shortcuts[i].key == key && c->shortcuts[i].modifiers == (modifiers & 0x1e0000)) return true;
    return false;
}
bool sc_keyboard_sync_filter(const SDL_KeyboardEvent *event) {
    unsigned code = event->scancode;
    if (code >= SDL_SCANCODE_COUNT) return false;
    if (event->type == SDL_EVENT_KEY_UP) {
        bool result = suppressed[code];
        suppressed[code] = false; return result;
    }
    if (event->repeat) return suppressed[code];
    suppressed[code] = false;
    if (!enabled) return false;
    unsigned modifiers = ((event->mod & SDL_KMOD_SHIFT) ? 0x20000 : 0)
        | ((event->mod & SDL_KMOD_CTRL) ? 0x40000 : 0)
        | ((event->mod & SDL_KMOD_ALT) ? 0x80000 : 0)
        | ((event->mod & SDL_KMOD_GUI) ? 0x100000 : 0);
    suppressed[code] = sc_keyboard_sync_matches(&config, event->raw, modifiers, event->scancode);
    return suppressed[code];
}
uint16_t sc_keyboard_sync_lock_diff(uint16_t diff) {
    return enabled && config.caps ? diff & ~SDL_KMOD_CAPS : diff;
}
