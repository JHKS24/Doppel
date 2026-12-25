#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <errno.h>
#include <math.h>
#include "relay_trackpad.h"
#include "relay_scroll.h"
#include "relay_input_rect.h"

static const void *relayTrackpadKey = &relayTrackpadKey;
static const SDL_FingerID relayFingerID = 0x41524c595450;

static double relayTrackpadScale(void) {
    const char *raw = getenv("ANDROID_RELAY_TRACKPAD_SCALE");
    if (!raw || !*raw) return .65;
    errno = 0;
    char *end;
    double scale = strtod(raw, &end);
    return errno || end == raw || *end || !isfinite(scale) || scale < .1 || scale > 1.5 ? .65 : scale;
}

@interface RelayTrackpadController : NSObject
@property(nonatomic) SDL_Window *relayWindow;
@property(nonatomic) const SDL_FRect *videoRect;
@property(nonatomic, weak) NSWindow *nativeWindow;
@property(nonatomic, strong) id monitor;
@property(nonatomic, strong) id focusObserver;
@property(nonatomic) double scale;
@property(nonatomic) BOOL consumeScrollMomentum;
@property(nonatomic) BOOL zooming;
@property(nonatomic) BOOL blocked;
@property(nonatomic) BOOL zoomRejected;
@property(nonatomic) BOOL consumeZoomMomentum;
@property(nonatomic) BOOL commandScrollGesture;
@property(nonatomic) NSPoint zoomCenter;
@property(nonatomic) double zoomRadius;
@property(nonatomic) NSRect zoomBounds;
@property(nonatomic) NSUInteger zoomGeneration;
- (void)finishZoomCancelled:(BOOL)cancelled;
- (void)cancelInput;
- (void)stop;
- (NSEvent *)handleEvent:(NSEvent *)event;
@end

@implementation RelayTrackpadController
- (BOOL)sendTouch:(SDL_EventType)type finger:(SDL_FingerID)finger at:(NSPoint)point {
    if (!self.relayWindow) return NO;
    int width, height;
    SDL_GetWindowSize(self.relayWindow, &width, &height);
    if (width < 1 || height < 1) return NO;
    SDL_Event event = {0};
    event.tfinger.type = type;
    event.tfinger.timestamp = SDL_GetTicksNS();
    event.tfinger.windowID = SDL_GetWindowID(self.relayWindow);
    event.tfinger.touchID = relayFingerID;
    event.tfinger.fingerID = finger;
    event.tfinger.x = point.x / width;
    event.tfinger.y = point.y / height;
    event.tfinger.pressure = (type == SDL_EVENT_FINGER_UP || type == SDL_EVENT_FINGER_CANCELED) ? 0.f : 1.f;
    return SDL_PushEvent(&event);
}
- (NSPoint)zoomPoint:(int)side {
    return NSMakePoint(self.zoomCenter.x + side * self.zoomRadius, self.zoomCenter.y);
}
- (void)finishZoomCancelled:(BOOL)cancelled {
    self.zoomGeneration++;
    if (self.zooming) {
        if (cancelled) {
            [self sendTouch:SDL_EVENT_FINGER_CANCELED finger:relayFingerID + 1 at:[self zoomPoint:-1]];
        } else {
            [self sendTouch:SDL_EVENT_FINGER_UP finger:relayFingerID + 2 at:[self zoomPoint:1]];
            [self sendTouch:SDL_EVENT_FINGER_UP finger:relayFingerID + 1 at:[self zoomPoint:-1]];
        }
    }
    self.zooming = NO;
}
- (void)cancelInput {
    [self finishZoomCancelled:YES];
    self.zoomRejected = NO;
    self.consumeZoomMomentum |= self.commandScrollGesture;
    self.commandScrollGesture = NO;
    self.consumeScrollMomentum = YES;
}
- (void)stop {
    [self cancelInput];
    if (self.monitor) [NSEvent removeMonitor:self.monitor];
    if (self.focusObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.focusObserver];
    self.monitor = nil; self.focusObserver = nil; self.relayWindow = NULL;
}
- (void)armZoomRelease {
    NSUInteger generation = ++self.zoomGeneration;
    __weak RelayTrackpadController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
        RelayTrackpadController *owner = weakSelf;
        if (owner && owner.zoomGeneration == generation) {
            [owner finishZoomCancelled:NO]; owner.zoomRejected = NO;
        }
    });
}
- (void)zoomBy:(double)factor at:(NSPoint)point bounds:(NSRect)bounds {
    if (!isfinite(factor) || factor <= 0 || bounds.size.width < 16 || bounds.size.height < 16) return;
    if (self.zooming && !NSEqualRects(bounds, self.zoomBounds)) {
        [self finishZoomCancelled:YES]; self.zoomRejected = YES; return;
    }
    self.consumeScrollMomentum = YES;
    if (!self.zooming) {
        double radius = fmin(bounds.size.width, bounds.size.height) * .12;
        self.zoomCenter = NSMakePoint(fmin(fmax(point.x, NSMinX(bounds) + 2 * radius + 2), NSMaxX(bounds) - 2 * radius - 2),
                                     fmin(fmax(point.y, NSMinY(bounds) + 2), NSMaxY(bounds) - 2));
        self.zoomRadius = radius;
        self.zoomBounds = bounds;
        self.zooming = [self sendTouch:SDL_EVENT_FINGER_DOWN finger:relayFingerID + 1 at:[self zoomPoint:-1]];
        if (!self.zooming) return;
        if (![self sendTouch:SDL_EVENT_FINGER_DOWN finger:relayFingerID + 2 at:[self zoomPoint:1]]) {
            [self finishZoomCancelled:YES]; return;
        }
    }
    double maximum = fmin(self.zoomCenter.x - NSMinX(bounds) - 2, NSMaxX(bounds) - self.zoomCenter.x - 2);
    self.zoomRadius = fmin(fmax(self.zoomRadius * factor, 2), maximum);
    [self sendTouch:SDL_EVENT_FINGER_MOTION finger:relayFingerID + 1 at:[self zoomPoint:-1]];
    [self sendTouch:SDL_EVENT_FINGER_MOTION finger:relayFingerID + 2 at:[self zoomPoint:1]];
}
- (NSEvent *)handleEvent:(NSEvent *)event {
    if (!self.relayWindow || self.blocked) return event;
    if (event.window != self.nativeWindow || (event.type != NSEventTypeScrollWheel && event.type != NSEventTypeMagnify)) {
        [self cancelInput]; return event;
    }
    NSView *content = self.nativeWindow.contentView;
    NSPoint hit = [content.superview convertPoint:event.locationInWindow fromView:nil];
    for (NSView *view = [content hitTest:hit]; view && view != content; view = view.superview) {
        if ([view conformsToProtocol:@protocol(RelayScrollOverlay)]) {
            [self cancelInput]; return event;
        }
    }
    NSPoint point = [content convertPoint:event.locationInWindow fromView:nil];
    NSRect bounds = content.bounds;
    point.y = bounds.size.height - point.y;
    BOOL inside = sc_relay_input_in_video(self.videoRect, point.x, point.y);
    if (bounds.size.width <= 4 || bounds.size.height <= 4) { [self cancelInput]; return event; }
    BOOL magnify = event.type == NSEventTypeMagnify;
    BOOL command = !magnify && event.momentumPhase == NSEventPhaseNone && (event.modifierFlags & NSEventModifierFlagCommand) != 0;
    if (!magnify && (event.phase & NSEventPhaseBegan)) {
        self.commandScrollGesture = command;
        self.consumeZoomMomentum = NO;
    }
    if (!magnify && self.consumeZoomMomentum && (event.momentumPhase != NSEventPhaseNone
            || (event.phase & (NSEventPhaseChanged | NSEventPhaseEnded | NSEventPhaseCancelled)))) {
        if (event.momentumPhase & (NSEventPhaseEnded | NSEventPhaseCancelled)) self.consumeZoomMomentum = NO;
        return nil;
    }
    if (magnify || command || self.commandScrollGesture) {
        if (!magnify && event.phase != NSEventPhaseNone) self.commandScrollGesture = YES;
        if (event.phase & NSEventPhaseBegan) {
            [self finishZoomCancelled:NO]; self.zoomRejected = NO;
        }
        if (event.phase & (NSEventPhaseCancelled | NSEventPhaseEnded)) {
            [self finishZoomCancelled:(event.phase & NSEventPhaseCancelled) != 0];
            self.zoomRejected = NO; self.consumeZoomMomentum = !magnify;
            self.commandScrollGesture = NO;
            return nil;
        }
        if (self.zoomRejected || (!inside && !self.zooming)) {
            self.zoomRejected = YES;
            if (!magnify && event.phase == NSEventPhaseNone) [self armZoomRelease];
            return nil;
        }
        const SDL_FRect *rect = self.videoRect;
        if (!rect) { [self cancelInput]; return nil; }
        NSRect video = NSMakeRect(rect->x, rect->y, rect->w, rect->h);
        double wheelDelta = magnify ? 0 : (event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 10);
        double factor = magnify ? 1.0 + event.magnification : exp(wheelDelta * .012);
        if (factor != 1.0) [self zoomBy:factor at:point bounds:video];
        if (!magnify && event.phase == NSEventPhaseNone) [self armZoomRelease];
        return nil;
    }
    [self finishZoomCancelled:NO]; self.zoomRejected = NO; self.consumeZoomMomentum = NO;
    if ((event.phase | event.momentumPhase) & NSEventPhaseCancelled) {
        self.consumeScrollMomentum = YES; return nil;
    }
    if (self.consumeScrollMomentum && (event.momentumPhase != NSEventPhaseNone || (event.phase & NSEventPhaseEnded))) return nil;
    if (event.momentumPhase == NSEventPhaseNone) self.consumeScrollMomentum = NO;
    if (!inside) return event;
    BOOL precise = event.hasPreciseScrollingDeltas;
    double x = precise ? -event.scrollingDeltaX / 48.0 * self.scale : -event.deltaX;
    double y = precise ? event.scrollingDeltaY / 48.0 * self.scale : event.deltaY;
    if (!isfinite(x) || !isfinite(y) || (x == 0 && y == 0)) return nil;
    SDL_Event wheel = {0};
    wheel.wheel.type = SDL_EVENT_MOUSE_WHEEL;
    wheel.wheel.timestamp = SDL_GetTicksNS();
    wheel.wheel.windowID = SDL_GetWindowID(self.relayWindow);
    wheel.wheel.which = precise ? SC_RELAY_PRECISE_SCROLL_MOUSE_ID : 0;
    wheel.wheel.x = x; wheel.wheel.y = y;
    wheel.wheel.mouse_x = point.x; wheel.wheel.mouse_y = point.y;
    wheel.wheel.direction = SDL_MOUSEWHEEL_NORMAL;
    SDL_PushEvent(&wheel);
    return nil;
}
@end

void sc_relay_trackpad_install(SDL_Window *window, const SDL_FRect *video_rect) {
    NSWindow *native = (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    if (!native || objc_getAssociatedObject(native, relayTrackpadKey)) return;
    RelayTrackpadController *owner = [RelayTrackpadController new];
    owner.relayWindow = window; owner.nativeWindow = native; owner.scale = relayTrackpadScale();
    owner.videoRect = video_rect;
    __weak RelayTrackpadController *weakOwner = owner;
    owner.monitor = [NSEvent addLocalMonitorForEventsMatchingMask:(NSEventMaskScrollWheel | NSEventMaskMagnify | NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown) handler:^NSEvent *(NSEvent *event) {
        RelayTrackpadController *strongOwner = weakOwner;
        return strongOwner ? [strongOwner handleEvent:event] : event;
    }];
    owner.focusObserver = [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidResignKeyNotification object:native queue:nil usingBlock:^(NSNotification *note) {
        (void)note; [weakOwner cancelInput];
    }];
    objc_setAssociatedObject(native, relayTrackpadKey, owner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
void sc_relay_trackpad_remove(SDL_Window *window) {
    NSWindow *native = (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    RelayTrackpadController *owner = objc_getAssociatedObject(native, relayTrackpadKey);
    [owner stop]; objc_setAssociatedObject(native, relayTrackpadKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
void sc_relay_trackpad_set_blocked(SDL_Window *window, bool blocked) {
    NSWindow *native = (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    RelayTrackpadController *owner = objc_getAssociatedObject(native, relayTrackpadKey);
    if (blocked && !owner.blocked) [owner cancelInput];
    owner.blocked = blocked;
}
void sc_relay_trackpad_set_sensitivity(SDL_Window *window, double scale) {
    if (!window || !isfinite(scale) || scale < .1 || scale > 1.5) return;
    NSWindow *native = (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    RelayTrackpadController *owner = objc_getAssociatedObject(native, relayTrackpadKey);
    if (owner && owner.scale != scale) { [owner cancelInput]; owner.scale = scale; }
}
