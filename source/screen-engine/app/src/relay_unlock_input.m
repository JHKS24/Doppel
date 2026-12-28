#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#include <assert.h>
#include "relay_unlock_input.h"
#include "controller.h"

static id input_monitor;

bool sc_relay_unlock_input_is_user(uint64_t type) {
    switch (type) {
        case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
        case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged:
        case NSEventTypeKeyDown: case NSEventTypeFlagsChanged:
        case NSEventTypeScrollWheel: case NSEventTypeMagnify: case NSEventTypeSwipe:
        case NSEventTypeRotate:
            return true;
        default: return false;
    }
}

bool sc_relay_unlock_input_is_modifier_press(uint16_t key, uint64_t flags) {
    switch (key) {
        case kVK_Control: return flags & NX_DEVICELCTLKEYMASK;
        case kVK_RightControl: return flags & NX_DEVICERCTLKEYMASK;
        case kVK_Shift: return flags & NX_DEVICELSHIFTKEYMASK;
        case kVK_RightShift: return flags & NX_DEVICERSHIFTKEYMASK;
        case kVK_Option: return flags & NX_DEVICELALTKEYMASK;
        case kVK_RightOption: return flags & NX_DEVICERALTKEYMASK;
        case kVK_Command: return flags & NX_DEVICELCMDKEYMASK;
        case kVK_RightCommand: return flags & NX_DEVICERCMDKEYMASK;
        case kVK_Function: return flags & NSEventModifierFlagFunction;
        default: return key == kVK_CapsLock;
    }
}

static bool is_press(NSEvent *event) {
    if (event.type == NSEventTypeFlagsChanged)
        return sc_relay_unlock_input_is_modifier_press(event.keyCode, event.modifierFlags);
    return event.type != NSEventTypeScrollWheel || event.scrollingDeltaX || event.scrollingDeltaY;
}

bool sc_relay_unlock_input_start(struct sc_controller *controller) {
    assert([NSThread isMainThread] && !input_monitor);
    NSEventMask mask = 0;
    for (uint64_t type = 0; type < 64; ++type) {
        if (sc_relay_unlock_input_is_user(type)) mask |= NSEventMaskFromType(type);
    }
    input_monitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask
        handler:^NSEvent *(NSEvent *event) {
            if (is_press(event)) sc_controller_unlock_user_input(controller);
            return event;
        }];
    return input_monitor != nil;
}

void sc_relay_unlock_input_stop(void) {
    assert([NSThread isMainThread]);
    if (input_monitor) [NSEvent removeMonitor:input_monitor];
    input_monitor = nil;
}
