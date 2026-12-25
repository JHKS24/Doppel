#import <AppKit/AppKit.h>
#include <SDL3/SDL_log.h>
#include "events.h"
#include "relay_video_suspension.h"

@interface SCRelayVideoVisibility : NSObject
@property(nonatomic) SDL_WindowID windowID;
- (void)changed:(NSNotification *)notification;
@end

@implementation SCRelayVideoVisibility
- (void)changed:(NSNotification *)notification {
    (void)notification;
    SDL_Event event = {0};
    event.type = SC_EVENT_RELAY_APP_VISIBILITY;
    event.user.windowID = self.windowID;
    event.user.code = NSApp.hidden ? 1 : 0;
    if (!SDL_PushEvent(&event)) SDL_LogError(SDL_LOG_CATEGORY_APPLICATION, "Could not post app video visibility");
}
@end

void *sc_relay_video_visibility_watch(SDL_WindowID window_id) {
    SCRelayVideoVisibility *observer = [SCRelayVideoVisibility new];
    observer.windowID = window_id;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:observer selector:@selector(changed:) name:NSApplicationDidHideNotification object:NSApp];
    [center addObserver:observer selector:@selector(changed:) name:NSApplicationDidUnhideNotification object:NSApp];
    [observer changed:nil];
    return (__bridge_retained void *)observer;
}

void sc_relay_video_visibility_unwatch(void *value) {
    if (!value) return;
    SCRelayVideoVisibility *observer = (__bridge_transfer SCRelayVideoVisibility *)value;
    [NSNotificationCenter.defaultCenter removeObserver:observer];
}
