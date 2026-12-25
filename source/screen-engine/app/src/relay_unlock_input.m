#import <AppKit/AppKit.h>
#include <assert.h>
#include "relay_unlock_input.h"
#include "controller.h"

static id input_monitor;

bool sc_relay_unlock_input_is_user(uint64_t type) {
    switch (type) {
        case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp:
        case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp:
        case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp:
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged:
        case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged:
        case NSEventTypeKeyDown: case NSEventTypeKeyUp: case NSEventTypeFlagsChanged:
        case NSEventTypeScrollWheel: case NSEventTypeMagnify: case NSEventTypeSwipe:
        case NSEventTypeRotate: case NSEventTypePressure:
            return true;
        default: return false;
    }
}

bool sc_relay_unlock_input_start(struct sc_controller *controller) {
    assert([NSThread isMainThread] && !input_monitor);
    NSEventMask mask = 0;
    for (uint64_t type = 0; type < 64; ++type) {
        if (sc_relay_unlock_input_is_user(type)) mask |= NSEventMaskFromType(type);
    }
    input_monitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask
        handler:^NSEvent *(NSEvent *event) {
            sc_controller_unlock_user_input(controller);
            return event;
        }];
    return input_monitor != nil;
}

void sc_relay_unlock_input_stop(void) {
    assert([NSThread isMainThread]);
    if (input_monitor) [NSEvent removeMonitor:input_monitor];
    input_monitor = nil;
}
