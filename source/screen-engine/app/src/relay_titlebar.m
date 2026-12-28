#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <math.h>
#undef MIN
#undef MAX
#include "relay_titlebar.h"
#include "relay_trackpad.h"
#include "controller.h"
#include "control_msg.h"
#include "screen.h"
#include "relay_input_rect.h"
#include "events.h"
#include "relay_mirror_policy.h"
#include "relay_toolbar_layout.h"
#include "relay_chrome_layout.h"
#include "relay_mouse_press.h"
#include "relay_secure_buttons.h"
#include "android/input.h"
#include "android/keycodes.h"
#include <stdio.h>

static NSWindow *relay_window(SDL_Window *window) {
    return (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
}
static void relay_receipt(NSString *action) {
    fprintf(stderr, "ANDROID_RELAY_UI_V1 %s\n", action.UTF8String);
    fflush(stderr);
}

static BOOL relay_ui_changed(NSDictionary *before, NSDictionary *after, NSArray<NSString *> *keys) {
    if (!before) return YES;
    for (NSString *key in keys) {
        id old = before[key], next = after[key];
        if (old != next && ![old isEqual:next]) return YES;
    }
    return NO;
}

static CGFloat relay_titlebar_minimum_width(CGFloat controls, CGFloat leading) {
    return MAX(SC_RELAY_MIRROR_MIN_WIDTH, controls + leading + 2 * SC_RELAY_MIRROR_SPACING_CONTENT);
}
static CGFloat relay_titlebar_label_width(CGFloat windowWidth, CGFloat controls, CGFloat leading) {
    return MAX(0, windowWidth - leading - controls - 2 * SC_RELAY_MIRROR_SPACING_CONTENT);
}
static NSRect relay_cocoa_frame(CGRect quartz, CGFloat primaryTop) {
    return NSMakeRect(quartz.origin.x, primaryTop - CGRectGetMaxY(quartz), quartz.size.width, quartz.size.height);
}

enum { RelayBack = 1, RelayHome, RelayRecents, RelayRotate, RelayCover,
       RelayMore, RelayDrawer, RelayVolumeUp, RelayVolumeDown, RelayNotifications,
       RelayScreenshot, RelayScreenOff, RelayActualSize, RelayOnTop,
       RelayWake, RelayRetry, RelayUndo, RelayFrameRate, RelayToolbarSettings,
       RelayWakeSleep, RelayVolumeMute, RelayAudio,
       RelayRotationGuard, RelayV4Customize, RelayPanelOff, RelayCopyImage,
       RelayUnlockNormal, RelayUnlockPocket, RelayUnlockStop, RelayUnlockDiscard, RelayPanelOn };

static NSImage *relay_more_image(NSString *label) {
    NSImage *vertical = [NSImage imageWithSystemSymbolName:@"ellipsis.vertical" accessibilityDescription:label];
    if (vertical) return vertical;
    NSImage *ellipsis = [NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:label];
    if (!ellipsis) return nil;
    NSSize size = ellipsis.size;
    NSImage *turned = [NSImage imageWithSize:NSMakeSize(size.height, size.width) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t translateXBy:NSMidX(rect) yBy:NSMidY(rect)]; [t rotateByDegrees:90]; [t translateXBy:-size.width / 2 yBy:-size.height / 2];
        [t concat];
        [ellipsis drawInRect:NSMakeRect(0, 0, size.width, size.height)];
        return YES;
    }];
    turned.template = YES; turned.accessibilityDescription = label;
    return turned;
}

@interface RelayFrameRateLabel : NSTextField
@end
@implementation RelayFrameRateLabel
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (NSSize)intrinsicContentSize {
    NSSize size = [super intrinsicContentSize];
    return NSMakeSize(size.width + 12, size.height + 4);
}
@end
static NSString *const RelayShowFrameRateKey = @"AndroidRelayMirrorShowFrameRate";


#include "relay_installation_identity.h"
static NSString *relay_chrome_name(const char *variable, const char *fallback) {
    char name[160]; sc_relay_chrome_store_name(getenv(variable), fallback, name, sizeof name);
    return @(name);
}
static NSString *RelayChromeSuiteName(void) {
    static NSString *name; static dispatch_once_t once;
    dispatch_once(&once, ^{ name = relay_chrome_name("ANDROID_RELAY_CHROME_SUITE", RELAY_CHROME_SUITE); });
    return name;
}
static NSString *RelayChromeChangedName(void) {
    static NSString *name; static dispatch_once_t once;
    dispatch_once(&once, ^{ name = relay_chrome_name("ANDROID_RELAY_CHROME_CHANGED", RELAY_CHROME_CHANGED); });
    return name;
}
#define RelayChromeSuite RelayChromeSuiteName()
#define RelayChromeChanged RelayChromeChangedName()
static NSString *const RelayV4LookKey = @"RelayV4Look";
static NSString *const RelayV4LabelsKey = @"RelayV4Labels";
static const char *const relay_style_names[] = {"toolbar", "edge", "deviceFrame", "v4"};

@interface RelayOverlayView : NSVisualEffectView <RelayScrollOverlay>
@property(nonatomic) BOOL passesClicks;
@end

@interface RelayHoverView : RelayOverlayView
@property(nonatomic, copy) void (^onEnter)(void);
@property(nonatomic, copy) void (^onExit)(void);
@property(nonatomic) BOOL draggable;
@property(nonatomic, copy) void (^onDragStart)(void);
@property(nonatomic, copy) void (^onDragEnd)(void);
@property(nonatomic) BOOL dragging;
@end
@implementation RelayHoverView
- (void)updateTrackingAreas {
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; if (self.onEnter) self.onEnter(); }
- (void)mouseExited:(NSEvent *)event { (void)event; if (self.onExit) self.onExit(); }
- (void)mouseDragged:(NSEvent *)event {
    if (!self.draggable || !self.superview) return;
    if (!self.dragging) { self.dragging = YES; if (self.onDragStart) self.onDragStart(); }
    NSRect frame = self.frame, bounds = self.superview.bounds;
    frame.origin.x = MIN(MAX(NSMinX(bounds), frame.origin.x + event.deltaX), NSMaxX(bounds) - frame.size.width);
    frame.origin.y = MIN(MAX(NSMinY(bounds), frame.origin.y - event.deltaY), NSMaxY(bounds) - frame.size.height);
    self.frame = frame;
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if (!self.draggable || !self.dragging) return;
    self.dragging = NO;
    if (self.onDragEnd) self.onDragEnd();
}
- (BOOL)mouseDownCanMoveWindow { return NO; }
@end

@interface RelayEdgeStrip : NSView
@property(nonatomic, copy) void (^onEnter)(void);
@property(nonatomic, copy) void (^onExit)(void);
@end
@implementation RelayEdgeStrip
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)updateTrackingAreas {
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; if (self.onEnter) self.onEnter(); }
- (void)mouseExited:(NSEvent *)event { (void)event; if (self.onExit) self.onExit(); }
@end

@implementation RelayOverlayView
- (NSView *)hitTest:(NSPoint)point { return self.passesClicks ? nil : [super hitTest:point]; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseDragged:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDragged:(NSEvent *)event { (void)event; }
- (void)rightMouseUp:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDragged:(NSEvent *)event { (void)event; }
- (void)otherMouseUp:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
@end

@interface RelayDeviceFrameView : NSView
@property(nonatomic) struct sc_relay_chrome chrome;
@property(nonatomic) BOOL landscape;
@property(nonatomic) NSRect picture;
@property(nonatomic, strong) NSArray<NSButton *> *keys;
@end
@implementation RelayDeviceFrameView
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit == self ? nil : hit;
}
- (NSColor *)bodyColor {
    switch (self.chrome.bezel) {
        case SC_RELAY_BEZEL_BLACK: return [NSColor colorWithWhite:0.05 alpha:1];
        case SC_RELAY_BEZEL_SILVER: return [NSColor colorWithWhite:0.78 alpha:1];
        default: return [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua, NSAppearanceNameAqua]]
                 == NSAppearanceNameDarkAqua ? [NSColor colorWithWhite:0.12 alpha:1] : [NSColor colorWithWhite:0.08 alpha:1];
    }
}
- (NSRect)body {
    NSRect b = NSInsetRect(self.picture, -SC_RELAY_BEZEL_WIDTH, -SC_RELAY_BEZEL_WIDTH);
    CGFloat chin = sc_relay_chrome_chin(&_chrome);
    if (self.landscape) b.size.width += chin; else { b.origin.y -= chin; b.size.height += chin; }
    return b;
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (NSIsEmptyRect(self.picture)) return;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:[self body] xRadius:26 yRadius:26];
    [path appendBezierPath:[NSBezierPath bezierPathWithRect:self.picture]];
    path.windingRule = NSWindingRuleEvenOdd;
    [[self bodyColor] setFill]; [path fill];
    if (self.chrome.camera != SC_RELAY_CAMERA_NONE) {
        NSRect b = [self body], p = self.picture; CGFloat d = 8; NSPoint c;
        const CGFloat top = NSMaxY(b) - SC_RELAY_BEZEL_WIDTH / 2;
        switch (self.chrome.camera) {
            case SC_RELAY_CAMERA_TOP: c = NSMakePoint(NSMidX(p), top); break;
            case SC_RELAY_CAMERA_LEFT: c = NSMakePoint(NSMinX(b) + 36, top); break;
            default: c = self.landscape ? NSMakePoint(NSMinX(b) + SC_RELAY_BEZEL_WIDTH / 2, NSMidY(p)) : NSMakePoint(NSMidX(p), top); break;
        }
        [[NSColor blackColor] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - d / 2, c.y - d / 2, d, d)] fill];
    }
}
- (void)layoutKeys {
    NSRect b = [self body], p = self.picture;
    CGFloat chin = sc_relay_chrome_chin(&_chrome), size = 24;
    NSUInteger side = 0;
    for (NSButton *key in self.keys) {
        NSInteger kind = key.tag;
        if (kind == RelayVolumeUp || kind == RelayVolumeDown || kind == RelayWakeSleep) {
            CGFloat thick = 4, length = 34, step = length + 10, n = (CGFloat)side++;
            if (self.landscape) key.frame = NSMakeRect(NSMaxX(b) - SC_RELAY_BEZEL_WIDTH - chin - 56 - n * step - length, NSMaxY(b) - SC_RELAY_BEZEL_WIDTH / 2 - thick / 2, length, thick);
            else key.frame = NSMakeRect(NSMaxX(b) - SC_RELAY_BEZEL_WIDTH / 2 - thick / 2, NSMaxY(b) - SC_RELAY_BEZEL_WIDTH - 56 - n * step - length, thick, length);
            continue;
        }
        NSInteger index = kind == RelayBack ? 0 : kind == RelayHome ? 1 : 2;
        if (self.chrome.nav == SC_RELAY_NAV_GESTURE) {
            if (self.landscape) key.frame = NSMakeRect(NSMaxX(p) + SC_RELAY_BEZEL_WIDTH + (chin - 4) / 2, NSMidY(p) - 50, 4, 100);
            else key.frame = NSMakeRect(NSMidX(p) - 50, NSMinY(b) + (chin + SC_RELAY_BEZEL_WIDTH - 4) / 2 - SC_RELAY_BEZEL_WIDTH / 2, 100, 4);
            continue;
        }
        if (self.landscape) {
            CGFloat slot = MIN(p.size.height / 3, 56), order = (CGFloat)(2 - index);
            key.frame = NSMakeRect(NSMaxX(p) + SC_RELAY_BEZEL_WIDTH + (chin - size) / 2,
                                   NSMidY(p) + slot * 1.5 - (order + 1) * slot + (slot - size) / 2, size, size);
        } else {
            CGFloat slot = MIN(p.size.width / 3, 72);
            key.frame = NSMakeRect(NSMidX(p) - slot * 1.5 + (CGFloat)index * slot + (slot - size) / 2,
                                   NSMinY(b) + (chin + SC_RELAY_BEZEL_WIDTH - size) / 2 - SC_RELAY_BEZEL_WIDTH / 2, size, size);
        }
    }
}
@end

@interface RelayUnlockStrip : NSVisualEffectView
@end
@implementation RelayUnlockStrip
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseDragged:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseUp:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseUp:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
@end

enum { RelaySecureButtonLimit = 8, RelaySecureNameLimit = 40, RelayDarkCheckMilliseconds = 150 };

@interface RelaySecureButtonsView : NSView
@property(nonatomic, assign) struct sc_screen *screen;
@property(nonatomic) NSSize phone;
@property(nonatomic, copy) NSArray<NSDictionary *> *buttons;
@end
@implementation RelaySecureButtonsView
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
+ (NSArray<NSDictionary *> *)buttonsFrom:(id)value {
    if (![value isKindOfClass:NSArray.class] || [value count] > RelaySecureButtonLimit) return @[];
    NSMutableArray *valid = [NSMutableArray array];
    for (id item in value) {
        if (![item isKindOfClass:NSDictionary.class]) return @[];
        NSString *name = item[@"name"];
        if (![name isKindOfClass:NSString.class] || !name.length || name.length > RelaySecureNameLimit) return @[];
        for (NSString *key in @[@"x", @"y", @"width", @"height"]) {
            NSNumber *number = item[key];
            if (![number isKindOfClass:NSNumber.class] || !isfinite(number.doubleValue) || number.doubleValue < 0) return @[];
        }
        [valid addObject:item];
    }
    return valid;
}
- (NSRect)placeOf:(NSDictionary *)button {
    struct sc_screen *screen = self.screen;
    const AVFrame *frame = screen ? screen->frame : NULL;
    if (!frame || !sc_relay_share_fits(self.phone.width, self.phone.height, frame->width, frame->height)) return NSZeroRect;
    struct sc_relay_share share = {[button[@"x"] doubleValue] / self.phone.width, [button[@"y"] doubleValue] / self.phone.height,
                                   [button[@"width"] doubleValue] / self.phone.width, [button[@"height"] doubleValue] / self.phone.height};
    if (share.w <= 0 || share.h <= 0 || share.x + share.w > 1.001 || share.y + share.h > 1.001
            || sc_relay_black_share(frame, share) < 100) return NSZeroRect;
    struct sc_relay_rect picture = {screen->rect.x, screen->rect.y, screen->rect.w, screen->rect.h};
    struct sc_relay_rect r = sc_relay_share_rect(share, screen->orientation, picture);
    return NSMakeRect(r.x, r.y, r.w, r.h);
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (!self.screen) return;
    NSRect picture = NSMakeRect(self.screen->rect.x, self.screen->rect.y, self.screen->rect.w, self.screen->rect.h);
    NSMutableParagraphStyle *line = [[NSMutableParagraphStyle alloc] init];
    line.alignment = NSTextAlignmentCenter; line.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *style = @{NSFontAttributeName: [NSFont preferredFontForTextStyle:NSFontTextStyleCallout options:@{}],
        NSForegroundColorAttributeName: NSColor.whiteColor, NSParagraphStyleAttributeName: line};
    for (NSDictionary *button in self.buttons) {
        NSRect place = [self placeOf:button];
        if (NSIsEmptyRect(place)) continue;
        NSRect edge = NSInsetRect(place, .5, .5);
        CGFloat radius = MIN(SC_RELAY_MIRROR_OVERLAY_RADIUS, MIN(NSWidth(edge), NSHeight(edge)) / 2);
        [[NSColor.whiteColor colorWithAlphaComponent:.6] setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:edge xRadius:radius yRadius:radius] stroke];
        NSString *name = button[@"name"];
        NSSize size = [name sizeWithAttributes:style];
        size = NSMakeSize(MIN(ceil(size.width) + 1, NSWidth(picture)), ceil(size.height));
        NSRect text = NSMakeRect(NSMidX(place) - size.width / 2, NSMidY(place) - size.height / 2, size.width, size.height);
        if (size.width + 8 > NSWidth(place) || size.height > NSHeight(place)) {
            text.origin.x = MIN(MAX(text.origin.x, NSMinX(picture)), NSMaxX(picture) - size.width);
            text.origin.y = NSMaxY(place) + 4 + size.height <= NSMaxY(picture) ? NSMaxY(place) + 4 : NSMinY(place) - 4 - size.height;
        }
        [name drawInRect:text withAttributes:style];
    }
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (id)accessibilityValue { return [[self.buttons valueForKey:@"name"] componentsJoinedByString:@", "]; }
@end

@interface RelayTitlebarController : NSTitlebarAccessoryViewController <NSMenuDelegate>
@property(nonatomic, assign) struct sc_controller *relayController;
@property(nonatomic, assign) struct sc_screen *relayScreen;
@property(nonatomic, weak) NSWindow *native;
@property(nonatomic, strong) NSDictionary *payload;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSButton *> *buttons;
@property(nonatomic, strong) NSMenu *deviceMenu;
@property(nonatomic, strong) NSMenu *overflowMenu;
@property(nonatomic, strong) NSMenuItem *deviceMenuItem;
@property(nonatomic, strong) NSMenuItem *deviceCopyImageItem;
@property(nonatomic, strong) NSMenuItem *overflowCopyImageItem;
@property(nonatomic, strong) NSMenuItem *deviceScreenshotItem;
@property(nonatomic, strong) NSMenuItem *overflowScreenshotItem;
@property(nonatomic, strong) dispatch_queue_t screenshotWrites;
@property(nonatomic, strong) NSView *overlay;
@property(nonatomic, strong) id keyMonitor;
@property(nonatomic, strong) id mouseMonitor;
@property(nonatomic) struct sc_relay_mouse_press mousePress;
@property(nonatomic) BOOL disconnected;
@property(nonatomic) BOOL panelOffRequested;
@property(nonatomic) BOOL awaitingNewFrame;
@property(nonatomic) BOOL fittingWindow;
@property(nonatomic) BOOL menuTracking;
@property(nonatomic) BOOL chromeRebuildPending;
@property(nonatomic, strong) NSMenu *trackedMenu;
@property(nonatomic) int64_t previousFramePTS;
@property(nonatomic, strong) NSDictionary *publishedGeometry;
@property(nonatomic, strong) NSTextField *deviceLabel;
@property(nonatomic) CGFloat controlsWidth;
@property(nonatomic) BOOL closing;
@property(nonatomic) BOOL fullScreenTransition;
@property(nonatomic) BOOL applicationHidden;
@property(nonatomic, strong) NSTimer *moveTimer;
@property(nonatomic, strong) NSTimer *unlockTimer;
@property(nonatomic) struct sc_unlock_presentation unlockShown;
@property(nonatomic, strong) NSView *unlockOverlay;
@property(nonatomic, weak) NSTextField *unlockCountLabel;
@property(nonatomic, strong) NSTimer *menuFrameTimer;
@property(nonatomic) BOOL showsFrameRate;
@property(nonatomic) uint64_t presentedFrames;
@property(nonatomic) uint64_t lastCountedSerial;
@property(nonatomic) CFTimeInterval frameSampleStart;
@property(nonatomic, strong) NSTimer *frameRateTimer;
@property(nonatomic, strong) RelayFrameRateLabel *frameRateLabel;
@property(nonatomic) BOOL hasLiveFrame;
@property(nonatomic) NSRect liveFrame;
@property(nonatomic) NSRect drawerOriginal;
@property(nonatomic) NSRect drawerFitted;
@property(nonatomic, copy) NSString *drawerAutosave;
@property(nonatomic) BOOL drawerFitPending;
@property(nonatomic, copy) NSString *scheduledNotice;
@property(nonatomic, copy) NSString *dismissedNotice;
@property(nonatomic, copy) NSString *localNotice;
@property(nonatomic) NSUInteger localNoticeSerial;
@property(nonatomic, strong) RelayHoverView *chromeBar;
@property(nonatomic) BOOL floatDragging;
@property(nonatomic) struct sc_relay_chrome chrome;
@property(nonatomic) BOOL chromeLandscape;
@property(nonatomic, strong) RelayEdgeStrip *edgeStrip;
@property(nonatomic, strong) RelayDeviceFrameView *deviceFrame;
@property(nonatomic) struct sc_relay_edge_state edgeState;
@property(nonatomic) NSUInteger edgeToken;
@property(nonatomic) NSRect pictureOnScreen;
@property(nonatomic, strong) NSPanel *toolbarSettings;
@property(nonatomic, strong) NSSlider *trackpadSlider;
@property(nonatomic, strong) NSSlider *wheelSlider;
@property(nonatomic, strong) NSTextField *trackpadSensitivityLabel;
@property(nonatomic, strong) NSTextField *wheelSensitivityLabel;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSButton *> *toolbarItemButtons;
@property(nonatomic, strong) NSArray<NSStackView *> *toolbarGroups;
@property(nonatomic, weak) NSStackView *toolbarRow;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *toolbarGroupLengths;
@property(nonatomic, strong) NSLayoutConstraint *edgeBarLength;
@property(nonatomic) BOOL toolbarVertical;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *collapsedTags;
@property(nonatomic) enum sc_relay_style launchStyle;
@property(nonatomic, copy) NSDictionary *v4Labels;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSButton *> *v4Title;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSButton *> *v4Tools;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSButton *> *v4Nav;
@property(nonatomic, strong) NSVisualEffectView *v4Strip;
@property(nonatomic, strong) NSTextField *v4Hint;
@property(nonatomic, strong) NSPanel *v4Settings;
@property(nonatomic, copy) NSString *v4FrameRateText;
@property(nonatomic, strong) RelaySecureButtonsView *secureButtons;
@property(nonatomic) struct sc_relay_dark dark;
@property(nonatomic) BOOL darkCheckPending;
@property(nonatomic) uint64_t darkSerial;
- (void)performAction:(id)sender;
- (void)sensitivityChanged:(id)sender;
- (void)updateSensitivityLabels;
- (void)addSensitivityControls;
- (void)addQualityMenu;
- (void)chooseQuality:(NSMenuItem *)sender;
- (BOOL)canControl;
- (void)applyPayload:(NSDictionary *)payload;
- (void)publishFrame;
- (void)applyDrawerFit:(NSDictionary *)fit;
- (void)layoutTitle;
- (BOOL)attachmentVisible;
- (void)sampleLiveMove;
- (void)stopMenuFrameTimer;
- (void)stopFrameRate;
- (void)applyFrameRateVisibility;
- (void)countPresentedFrame;
- (BOOL)hasShownFrame;
- (BOOL)canRecordUnlock;
- (void)startUnlockWatch;
- (void)stopUnlockWatch;
- (void)tickUnlock;
- (void)rebuildUnlockOverlay;
- (void)buildUnlockStrip;
- (void)insertOverlay:(NSView *)overlay into:(NSView *)content covering:(BOOL)covering;
- (void)buildLinkOverlay:(BOOL)banner;
- (BOOL)admitsMappedButton:(NSInteger)tag;
- (NSBitmapImageRep *)shownFrameBitmap;
- (NSData *)screenshotPNG;
- (void)syncShownFrameItems;
- (void)disconnect;
- (void)showSecureButtons:(NSDictionary *)reading;
- (void)checkDarkSoon;
- (void)checkDark;
@end

@implementation RelayTitlebarController
- (NSString *)label:(NSString *)key {
    id value = self.payload[@"labels"][key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}
- (void)windowClosing:(NSNotification *)notification {
    (void)notification;
    self.closing = YES;
    [self.moveTimer invalidate]; self.moveTimer = nil; [self stopMenuFrameTimer]; [self stopFrameRate]; [self stopUnlockWatch];
    [self publishFrame];
    fputs("ANDROID_RELAY_WINDOW_CLOSED_V1\n", stderr); fflush(stderr);
}
- (void)windowChanged:(NSNotification *)notification {
    NSString *name = notification.name;
    BOOL wasTransitioning = self.fullScreenTransition;
    if ([name isEqual:NSWindowWillEnterFullScreenNotification] || [name isEqual:NSWindowWillExitFullScreenNotification]) self.fullScreenTransition = YES;
    if ([name isEqual:NSWindowDidEnterFullScreenNotification] || [name isEqual:NSWindowDidExitFullScreenNotification]) self.fullScreenTransition = NO;
    if ([name isEqual:NSApplicationWillHideNotification] || [name isEqual:NSApplicationDidHideNotification]) self.applicationHidden = YES;
    if ([name isEqual:NSApplicationDidUnhideNotification]) self.applicationHidden = NO;
    [self layoutTitle];
    if (wasTransitioning != self.fullScreenTransition) {
        [self menuNeedsUpdate:self.deviceMenu];
        [self menuNeedsUpdate:self.overflowMenu];
    }
    [self publishFrame];
    if ([name isEqual:NSWindowDidBecomeKeyNotification] || [name isEqual:NSWindowDidBecomeMainNotification]
            || [name isEqual:NSApplicationDidBecomeActiveNotification]) relay_receipt(@"raised");
}
- (BOOL)attachmentVisible {
    return self.native.isVisible && !self.native.isMiniaturized && !self.closing
        && !self.applicationHidden && !NSApp.isHidden && !self.fullScreenTransition
        && !(self.native.styleMask & NSWindowStyleMaskFullScreen);
}
- (void)windowWillMove:(NSNotification *)notification {
    (void)notification;
    if (self.moveTimer || !(NSEvent.pressedMouseButtons & 1)) return;
    __weak RelayTitlebarController *weakSelf = self;
    self.moveTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer; [weakSelf sampleLiveMove];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.moveTimer forMode:NSRunLoopCommonModes];
    [NSRunLoop.mainRunLoop addTimer:self.moveTimer forMode:NSEventTrackingRunLoopMode];
}
- (void)sampleLiveMove {
    if (!(NSEvent.pressedMouseButtons & 1) || ![self attachmentVisible]) {
        [self.moveTimer invalidate]; self.moveTimer = nil; self.hasLiveFrame = NO;
        [self publishFrame];
        return;
    }
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,
        (CGWindowID)self.native.windowNumber));
    NSDictionary *info = windows.firstObject;
    CGRect bounds;
    if ([info[(id)kCGWindowNumber] integerValue] == self.native.windowNumber
            && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(id)kCGWindowBounds], &bounds)) {
        self.liveFrame = relay_cocoa_frame(bounds, NSMaxY(NSScreen.screens.firstObject.frame));
        self.hasLiveFrame = YES;
        [self publishFrame];
    }
}
- (void)finishDrawerFit {
    self.drawerFitted = NSZeroRect;
    if (self.drawerAutosave.length) {
        [self.native saveFrameUsingName:self.drawerAutosave];
        [self.native setFrameAutosaveName:self.drawerAutosave];
        self.drawerAutosave = nil;
    }
}
- (void)publishFrame {
    if (!self.native) return;
    if (self.drawerFitPending) [self applyDrawerFit:self.payload[@"drawerFit"]];
    NSRect frame = self.hasLiveFrame ? self.liveFrame : self.native.frame;
    if (!NSIsEmptyRect(self.drawerFitted) && [self attachmentVisible] && !NSEqualRects(frame, self.drawerFitted))
        [self finishDrawerFit];
    NSDictionary *value = @{@"x": @(frame.origin.x), @"y": @(frame.origin.y),
                            @"width": @(frame.size.width), @"height": @(frame.size.height),
                            @"windowNumber": @(self.native.windowNumber), @"visible": @([self attachmentVisible]),
                            @"level": @(self.native.level == NSFloatingWindowLevel ? NSFloatingWindowLevel : NSNormalWindowLevel)};
    if ([value isEqual:self.publishedGeometry]) return;
    self.publishedGeometry = value;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    relay_receipt([@"frame " stringByAppendingString:[data base64EncodedStringWithOptions:0]]);
}
- (BOOL)key:(enum android_keycode)keycode {
    if (![self canControl] || !self.relayController || self.disconnected || (self.payload && ![self.payload[@"state"] isEqualToString:@"live"])) return NO;
    struct sc_control_msg msg = {0};
    msg.type = SC_CONTROL_MSG_TYPE_INJECT_KEYCODE;
    msg.inject_keycode.keycode = keycode;
    msg.inject_keycode.action = AKEY_EVENT_ACTION_DOWN;
    BOOL queued = sc_controller_push_msg(self.relayController, &msg);
    if (queued) {
        msg.inject_keycode.action = AKEY_EVENT_ACTION_UP;
        queued = sc_controller_push_msg(self.relayController, &msg);
    }
    if (!queued) [self showLocalNotice:[self label:@"commandFailed"]];
    return queued;
}
- (void)switchPanel:(BOOL)on {
    if (![self canControl] || !self.relayController || self.disconnected || ![self.payload[@"state"] isEqualToString:@"live"]) return;
    [self sendPanel:on];
}
- (void)sendPanel:(BOOL)on {
    struct sc_control_msg msg = {0}; msg.type = SC_CONTROL_MSG_TYPE_SET_DISPLAY_POWER; msg.set_display_power.on = on;
    if (!sc_controller_push_msg(self.relayController, &msg)) { [self showLocalNotice:[self label:@"commandFailed"]]; return; }
    self.panelOffRequested = !on;
}
- (void)control:(enum sc_control_msg_type)type {
    if (![self canControl] || !self.relayController || self.disconnected || (self.payload && ![self.payload[@"state"] isEqualToString:@"live"])) return;
    struct sc_control_msg msg = {0}; msg.type = type;
    if (!sc_controller_push_msg(self.relayController, &msg)) [self showLocalNotice:[self label:@"commandFailed"]];
}
- (BOOL)hasShownFrame {
    return self.relayScreen && !self.relayScreen->relay_guard_phase
        && self.relayScreen->relay_first_frame_presented;
}
- (NSBitmapImageRep *)shownFrameBitmap {
    if (![self hasShownFrame]) return nil;
    SDL_Surface *surface = sc_screen_read_frame(self.relayScreen);
    if (!surface) return nil;
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:surface->w pixelsHigh:surface->h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
        isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:surface->w * 4 bitsPerPixel:32];
    for (int y = 0; bitmap && y < surface->h; ++y) {
        memcpy(bitmap.bitmapData + y * bitmap.bytesPerRow, (char *)surface->pixels + y * surface->pitch, (size_t)surface->w * 4);
    }
    SDL_DestroySurface(surface);
    return [bitmap bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
}
- (NSData *)screenshotPNG {
    return [[self shownFrameBitmap] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}
- (void)saveScreenshot {
    if (![self hasShownFrame]) return;
    NSData *png = [self screenshotPNG];
    if (!png) { [self showLocalNotice:[self label:@"screenshotFailed"]]; return; }
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.allowedContentTypes = @[UTTypePNG];
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.dateFormat = @"yyyyMMdd HHmmss SSS";
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%@ %@.png", [self label:@"screenshotName" fallback:@"Screenshot"],
                                  [stamp stringFromDate:NSDate.date]];
    panel.title = [self label:@"screenshot"];
    [panel beginSheetModalForWindow:self.native completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URL) return;
        NSURL *destination = panel.URL;
        if (!self.screenshotWrites) self.screenshotWrites = dispatch_queue_create("Doppel.screenshots", DISPATCH_QUEUE_SERIAL);
        relay_receipt(@"screenshotSaving");
        __weak __typeof(self) weakSelf = self;
        dispatch_async(self.screenshotWrites, ^{
            BOOL saved = [png writeToURL:destination options:NSDataWritingAtomic error:nil];
            NSString *key = saved ? @"screenshotSaved" : @"screenshotFailed";
            relay_receipt(key);
            dispatch_async(dispatch_get_main_queue(), ^{
                RelayTitlebarController *owner = weakSelf;
                if (owner.relayScreen) [owner showLocalNotice:[owner label:key]];
            });
        });
    }];
}
- (void)copyScreenImage {
    if (![self hasShownFrame]) return;
    NSBitmapImageRep *bitmap = [self shownFrameBitmap];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSData *tiff = bitmap.TIFFRepresentation;
    BOOL copied = NO;
    if (png && tiff) {
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        [board clearContents];
        copied = [board setData:png forType:NSPasteboardTypePNG] && [board setData:tiff forType:NSPasteboardTypeTIFF];
    }
    [self showLocalNotice:[self label:copied ? @"copyImageDone" : @"copyImageFailed"]];
}
- (BOOL)offersUnlock { return self.relayController && [self label:@"unlockRecord"].length; }
- (BOOL)canRecordUnlock {
    if (!self.relayController || self.disconnected || ![self canControl] || ![self.payload[@"state"] isEqualToString:@"live"]) return NO;
    struct sc_unlock_presentation p = sc_controller_unlock_presentation(self.relayController);
    return p.can_record && p.activity != 1 && p.activity != 5;
}
- (NSMenuItem *)unlockMenuItem {
    NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:[self label:@"unlockRecord"] action:nil keyEquivalent:@""];
    parent.identifier = @"relayUnlockRecord";
    NSMenu *menu = [[NSMenu alloc] initWithTitle:parent.title]; menu.autoenablesItems = NO;
    for (NSArray *choice in @[@[@(RelayUnlockNormal), @"unlockNormal"], @[@(RelayUnlockPocket), @"unlockPocket"]]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[self label:choice[1]] action:@selector(performAction:) keyEquivalent:@""];
        item.target = self; item.tag = [choice[0] integerValue];
        [menu addItem:item];
    }
    parent.submenu = menu;
    BOOL can = [self canRecordUnlock];
    parent.enabled = can; for (NSMenuItem *item in menu.itemArray) item.enabled = can;
    return parent;
}
- (void)syncUnlockItems {
    BOOL can = [self canRecordUnlock];
    for (NSMenu *menu in @[self.deviceMenu ?: [[NSMenu alloc] init], self.overflowMenu ?: [[NSMenu alloc] init]]) {
        for (NSMenuItem *item in menu.itemArray) {
            if (![item.identifier isEqualToString:@"relayUnlockRecord"]) continue;
            if (item.enabled != can) item.enabled = can;
            for (NSMenuItem *choice in item.submenu.itemArray) if (choice.enabled != can) choice.enabled = can;
        }
    }
}
- (void)confirmUnlockRecord:(BOOL)pocket {
    if (![self canRecordUnlock] || !self.native) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [self label:@"unlockConfirmTitle"];
    alert.informativeText = [self label:@"unlockConfirmDetail"];
    [alert addButtonWithTitle:[self label:@"unlockConfirmStart"]];
    [alert addButtonWithTitle:[self label:@"unlockCancel"]];
    __weak __typeof(self) weakSelf = self;
    [alert beginSheetModalForWindow:self.native completionHandler:^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn) [weakSelf startUnlockRecord:pocket];
    }];
}
- (void)startUnlockRecord:(BOOL)pocket {
    if (![self canRecordUnlock]) return;
    sc_controller_unlock_request_record(self.relayController, pocket);
    [self tickUnlock];
}
- (void)startUnlockWatch {
    if (self.unlockTimer || !self.relayController) return;
    __weak __typeof(self) weakSelf = self;
    self.unlockTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        RelayTitlebarController *owner = weakSelf;
        if (!owner || owner.closing || !owner.relayController) { [timer invalidate]; return; }
        [owner tickUnlock];
    }];
}
- (void)stopUnlockWatch {
    [self.unlockTimer invalidate]; self.unlockTimer = nil;
}
- (void)tickUnlock {
    if (!self.relayController) return;
    sc_mutex_lock(&self.relayController->mutex);
    BOOL active = self.relayController->unlock.mode != 0;
    struct sc_unlock_presentation p = self.relayController->unlock_presentation, shown = self.unlockShown;
    sc_mutex_unlock(&self.relayController->mutex);
    if (active && !self.closing && !self.disconnected) [self startUnlockWatch];
    else [self stopUnlockWatch];
    [self syncUnlockItems];
    if (p.activity == shown.activity && p.step_count == shown.step_count && p.can_record == shown.can_record) return;
    uint8_t previous = shown.activity;
    self.unlockShown = p;
    if (p.activity != previous || (p.activity == 3 && p.step_count != shown.step_count)) {
        switch (p.activity) {
            case 2: [self showLocalNotice:[self label:@"unlockSaved"]]; break;
            case 3: {
                NSString *detail = [self label:[NSString stringWithFormat:@"unlockReason%u", p.step_count]];
                [self showLocalNotice:detail.length ? detail : [self label:previous == 1 ? @"unlockRecordFailed" : @"unlockFailed"]];
                break;
            }
            case 4: [self showLocalNotice:[self label:@"unlockNeedsRerecord"]]; break;
            case 6: [self showLocalNotice:[self label:@"unlockReplayed"]]; break;
            default: break;
        }
    }
    if (p.activity == previous && p.activity == 1 && self.unlockCountLabel) {
        self.unlockCountLabel.stringValue = [self unlockCountText];
        self.unlockOverlay.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", [self label:@"unlockRecording"], [self unlockCountText]];
        return;
    }
    [self rebuildUnlockOverlay];
}
- (NSString *)unlockCountText {
    return [NSString stringWithFormat:@"%@ %u", [self label:@"unlockSteps"], self.unlockShown.step_count];
}
- (void)rebuildUnlockOverlay {
    BOOL had = self.unlockOverlay != nil;
    [self buildUnlockStrip];
    if (self.overlay && (had || self.unlockOverlay)) [self rebuildOverlay];
}
- (void)buildUnlockStrip {
    [self.unlockOverlay removeFromSuperview]; self.unlockOverlay = nil; self.unlockCountLabel = nil;
    uint8_t activity = self.unlockShown.activity;
    if (self.disconnected || !self.relayController || (activity != 1 && activity != 5)) return;
    NSView *content = self.native.contentView;
    if (!content) return;
    RelayUnlockStrip *strip = [[RelayUnlockStrip alloc] init];
    strip.material = NSVisualEffectMaterialHUDWindow; strip.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    strip.state = NSVisualEffectStateActive; strip.translatesAutoresizingMaskIntoConstraints = NO;
    strip.wantsLayer = YES; strip.layer.cornerRadius = SC_RELAY_MIRROR_OVERLAY_RADIUS;
    strip.identifier = @"relayUnlockStrip";
    [content addSubview:strip positioned:NSWindowAbove relativeTo:nil]; self.unlockOverlay = strip;
    [NSLayoutConstraint activateConstraints:@[[strip.topAnchor constraintEqualToAnchor:content.topAnchor constant:SC_RELAY_MIRROR_OVERLAY_MARGIN],
        [strip.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [strip.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-2 * SC_RELAY_MIRROR_OVERLAY_MARGIN]]];
    NSStackView *stack = [[NSStackView alloc] init]; stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeCenterX; stack.spacing = SC_RELAY_MIRROR_SPACING_CONTENT; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [strip addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.centerXAnchor constraintEqualToAnchor:strip.centerXAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:strip.leadingAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:strip.trailingAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.topAnchor constraintEqualToAnchor:strip.topAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.bottomAnchor constraintEqualToAnchor:strip.bottomAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT]]];
    if (activity == 5) {
        [self addText:[self label:@"unlockReplaying"] style:NSFontTextStyleCaption1 to:stack];
        strip.accessibilityLabel = [self label:@"unlockReplaying"];
        return;
    }
    NSString *title = [self label:@"unlockRecording"];
    NSImageView *dot = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"record.circle.fill" accessibilityDescription:nil] ?: [[NSImage alloc] init]];
    dot.contentTintColor = NSColor.systemRedColor;
    NSTextField *heading = [NSTextField labelWithString:title];
    heading.font = [NSFont preferredFontForTextStyle:NSFontTextStyleHeadline options:@{}];
    NSStackView *row = [NSStackView stackViewWithViews:@[dot, heading]]; row.spacing = SC_RELAY_MIRROR_SPACING_TIGHT;
    [stack addArrangedSubview:row];
    NSString *count = [self unlockCountText];
    [self addText:count style:NSFontTextStyleBody to:stack];
    self.unlockCountLabel = (NSTextField *)stack.arrangedSubviews.lastObject;
    [self addText:[self label:@"unlockTimeLimit"] style:NSFontTextStyleCaption1 to:stack];
    NSButton *save = [self actionButton:RelayUnlockStop key:@"unlockStop"];
    NSButton *discard = [self actionButton:RelayUnlockDiscard key:@"unlockDiscard"];
    save.refusesFirstResponder = discard.refusesFirstResponder = YES;
    [stack addArrangedSubview:[NSStackView stackViewWithViews:@[discard, save]]];
    strip.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", title, count];
}
- (void)syncShownFrameItems {
    BOOL shown = [self hasShownFrame];
    NSMenuItem *items[] = {self.deviceCopyImageItem, self.overflowCopyImageItem, self.deviceScreenshotItem, self.overflowScreenshotItem};
    for (size_t i = 0; i < sizeof items / sizeof *items; ++i) if (items[i] && items[i].enabled != shown) items[i].enabled = shown;
    NSButton *shot = self.v4Tools[@(SC_RELAY_V4_SHOT)];
    if (shot && shot.enabled != shown) shot.enabled = shown;
}
- (void)countPresentedFrame {
    struct sc_screen *screen = self.relayScreen;
    if (!screen || self.disconnected || screen->paused || screen->relay_guard_phase || !screen->frame) return;
    uint64_t serial = screen->relay_frame_serial;
    if (serial == self.lastCountedSerial) return;
    self.lastCountedSerial = serial; self.presentedFrames++;
}
- (NSString *)label:(NSString *)key fallback:(NSString *)fallback {
    NSString *value = [self label:key];
    return value.length ? value : fallback;
}
- (NSString *)receivedRateText {
    if (self.closing || self.disconnected) return @"--";
    NSDictionary *p = self.payload;
    id fromHost = p[@"receivedFPSFromHost"], rate = p[@"receivedFPS"], seen = p[@"receivedFPSObservedAt"];
    if (![fromHost isKindOfClass:NSNumber.class] || ![fromHost boolValue]) return @"--";
    if (![rate isKindOfClass:NSNumber.class] || ![seen isKindOfClass:NSNumber.class]) return @"--";
    double value = [rate doubleValue], age = NSProcessInfo.processInfo.systemUptime - [seen doubleValue];
    if (!isfinite(value) || !isfinite(age) || value < 0 || age < 0 || age > 5) return @"--";
    return [NSString stringWithFormat:@"%.0f", value];
}
- (void)tickFrameRate {
    const BOOL v4 = [self v4ShowsFrameRate];
    if (self.closing || !(self.showsFrameRate || v4)) { [self stopFrameRate]; return; }
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime, elapsed = now - self.frameSampleStart;
    if (elapsed < 0.25) return;
    if (v4) {
        NSString *suffix = [self v4CustomLabel:SC_RELAY_V4_TITLE item:SC_RELAY_V4_FPS];
        NSString *text = [NSString stringWithFormat:@"%.0f%@", self.presentedFrames / elapsed, suffix.length ? suffix : @"fps"];
        self.v4FrameRateText = text;
        NSButton *fps = self.v4Title[@(SC_RELAY_V4_FPS)];
        if (fps.imagePosition != NSImageOnly && ![fps.title isEqualToString:text]) fps.title = text;
        fps.toolTip = [NSString stringWithFormat:@"%@: %@", [self v4Label:SC_RELAY_V4_TITLE item:SC_RELAY_V4_FPS], text];
        fps.accessibilityValue = text;
        self.presentedFrames = 0; self.frameSampleStart = now;
        return;
    }
    NSString *text = [NSString stringWithFormat:@"%@ %@, %@ %.0f fps", [self label:@"frameRateReceived" fallback:@"수신"], [self receivedRateText], [self label:@"frameRatePresented" fallback:@"표시"], self.presentedFrames / elapsed];
    if (![self.frameRateLabel.stringValue isEqualToString:text]) self.frameRateLabel.stringValue = text;
    self.presentedFrames = 0; self.frameSampleStart = now;
}
- (void)stopFrameRate {
    [self.frameRateTimer invalidate]; self.frameRateTimer = nil;
    [self.frameRateLabel removeFromSuperview]; self.frameRateLabel = nil;
}
- (void)applyFrameRateVisibility {
    NSView *content = self.native.contentView;
    const BOOL v4 = [self v4ShowsFrameRate], overlay = self.showsFrameRate && self.chrome.style != SC_RELAY_STYLE_V4;
    if (!(overlay || v4) || self.closing || !content) { [self stopFrameRate]; return; }
    if (v4) {
        [self.frameRateLabel removeFromSuperview]; self.frameRateLabel = nil;
        if (!self.frameRateTimer) {
            self.presentedFrames = 0; self.frameSampleStart = NSProcessInfo.processInfo.systemUptime;
            self.lastCountedSerial = self.relayScreen ? self.relayScreen->relay_frame_serial : 0;
            __weak RelayTitlebarController *weakSelf = self;
            self.frameRateTimer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) { (void)timer; [weakSelf tickFrameRate]; }];
            [NSRunLoop.mainRunLoop addTimer:self.frameRateTimer forMode:NSRunLoopCommonModes];
        }
        return;
    }
    self.presentedFrames = 0; self.frameSampleStart = NSProcessInfo.processInfo.systemUptime;
    self.lastCountedSerial = self.relayScreen ? self.relayScreen->relay_frame_serial : 0;
    if (!self.frameRateLabel) {
        RelayFrameRateLabel *label = [RelayFrameRateLabel labelWithString:@""];
        label.font = [NSFont monospacedDigitSystemFontOfSize:[NSFont preferredFontForTextStyle:NSFontTextStyleCaption1 options:@{}].pointSize weight:NSFontWeightMedium];
        label.textColor = NSColor.whiteColor; label.alignment = NSTextAlignmentCenter;
        label.wantsLayer = YES; label.layer.cornerRadius = SC_RELAY_MIRROR_OVERLAY_RADIUS;
        label.layer.backgroundColor = [NSColor.blackColor colorWithAlphaComponent:0.5].CGColor;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.accessibilityLabel = [self label:@"frameRate"];
        [content addSubview:label positioned:NSWindowAbove relativeTo:nil];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:content.topAnchor constant:SC_RELAY_MIRROR_OVERLAY_MARGIN],
            [label.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-SC_RELAY_MIRROR_OVERLAY_MARGIN]]];
        self.frameRateLabel = label;
    }
    if (!self.frameRateTimer) {
        __weak RelayTitlebarController *weakSelf = self;
        self.frameRateTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            (void)timer; [weakSelf tickFrameRate];
        }];
        [NSRunLoop.mainRunLoop addTimer:self.frameRateTimer forMode:NSRunLoopCommonModes];
        [NSRunLoop.mainRunLoop addTimer:self.frameRateTimer forMode:NSEventTrackingRunLoopMode];
    }
}
- (void)setFrameRateVisible:(BOOL)visible {
    self.showsFrameRate = visible;
    [[self chromeDefaults] setBool:visible forKey:RelayShowFrameRateKey];
    [self applyFrameRateVisibility];
}
- (void)stopMenuFrameTimer {
    [self.menuFrameTimer invalidate]; self.menuFrameTimer = nil;
}
- (void)pumpMenuFrame {
    struct sc_screen *screen = self.relayScreen;
    if (self.closing || !screen || !self.native) { [self stopMenuFrameTimer]; return; }
    static const uint32_t ending[] = {SC_EVENT_DEVICE_DISCONNECTED, SC_EVENT_DEMUXER_ERROR, SC_EVENT_CONTROLLER_ERROR,
        SC_EVENT_RECORDER_ERROR, SC_EVENT_AOA_OPEN_ERROR, SC_EVENT_TIME_LIMIT_REACHED, SC_EVENT_RELAY_PARENT_CLOSED,
        SDL_EVENT_QUIT};
    for (size_t i = 0; i < sizeof ending / sizeof ending[0]; ++i) {
        if (!SDL_HasEvent(ending[i])) continue;
        [self stopMenuFrameTimer];
        [self.trackedMenu cancelTrackingWithoutAnimation];
        return;
    }
    SDL_Event event;
    static const uint32_t state[] = {SC_EVENT_RELAY_UI, SC_EVENT_RELAY_GUARD, SC_EVENT_RELAY_GUARD_TICK,
        SC_EVENT_RELAY_AWAIT_FRAME, SC_EVENT_RELAY_SECURE_BUTTONS};
    for (size_t i = 0; i < sizeof state / sizeof state[0]; ++i) {
        while (sc_dequeue_event(state[i], &event)) sc_screen_handle_event(screen, &event);
    }
    if (self.disconnected) return;
    if (sc_dequeue_event(SC_EVENT_NEW_FRAME, &event)) sc_screen_handle_event(screen, &event);
}
- (void)menuTrackingEnded {
    self.menuTracking = NO; self.trackedMenu = nil;
    if (!self.chromeRebuildPending) return;
    self.chromeRebuildPending = NO;
    if (!self.closing) [self refreshToolbarPlacement];
}
- (void)beginMenuTracking:(NSMenu *)menu {
    [self stopMenuFrameTimer];
    if (self.relayScreen && !self.closing) {
        __weak RelayTitlebarController *weakSelf = self;
        self.menuFrameTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *timer) {
            (void)timer; [weakSelf pumpMenuFrame];
        }];
        [NSRunLoop.mainRunLoop addTimer:self.menuFrameTimer forMode:NSEventTrackingRunLoopMode];
    }
    self.menuTracking = YES; self.trackedMenu = menu;
}
- (BOOL)menuBarShowsPhoneMenu {
    if (self.trackedMenu != NSApp.mainMenu) return NO;
    NSMenuItem *open = NSApp.mainMenu.highlightedItem;
    return !open || open == self.deviceMenuItem;
}
- (void)mainMenuTrackingChanged:(NSNotification *)notification {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(menuTrackingEnded) object:nil];
    if ([notification.name isEqual:NSMenuDidBeginTrackingNotification]) { [self beginMenuTracking:notification.object]; return; }
    [self stopMenuFrameTimer];
    [self performSelector:@selector(menuTrackingEnded) withObject:nil afterDelay:0];
}
- (void)popUpOverflowMenu {
    NSButton *button = self.buttons[@(RelayMore)];
    NSView *content = self.native.contentView;
    const BOOL attached = button && !button.hidden && button.window == self.native && !NSIsEmptyRect(button.visibleRect);
    NSView *anchor = attached ? button : content;
    if (!anchor || !self.overflowMenu || self.menuFrameTimer || self.menuTracking) return;
    NSMutableArray<NSMenuItem *> *added = [NSMutableArray array];
    for (NSNumber *tag in self.collapsedTags) {
        if ([self.overflowMenu itemWithTag:tag.integerValue]) continue;
        NSButton *source = self.buttons[tag];
        NSString *title = source.accessibilityLabel ?: @"";
        if (source.toolTip.length && ![source.toolTip hasPrefix:[title stringByAppendingString:@" ("]]) title = source.toolTip;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(performAction:) keyEquivalent:@""];
        item.target = self; item.tag = tag.integerValue; item.enabled = source.enabled; item.image = source.image;
        [added addObject:item];
    }
    if (added.count) [added addObject:NSMenuItem.separatorItem];
    for (NSUInteger i = 0; i < added.count; ++i) [self.overflowMenu insertItem:added[i] atIndex:(NSInteger)i];
    NSPoint location = NSMakePoint(0, 0);
    if (!attached) {
        const NSRect bounds = content.bounds;
        const CGFloat margin = SC_RELAY_MIRROR_OVERLAY_MARGIN;
        location = NSMakePoint(MAX(0, NSMaxX(bounds) - self.overflowMenu.size.width - margin),
                               content.isFlipped ? margin : NSMaxY(bounds) - margin);
    }
    [self beginMenuTracking:self.overflowMenu];
    @try {
        [self.overflowMenu popUpMenuPositioningItem:nil atLocation:location inView:anchor];
    } @finally {
        [self stopMenuFrameTimer];
        for (NSMenuItem *item in added) if (item.menu == self.overflowMenu) [self.overflowMenu removeItem:item];
        [self menuTrackingEnded];
    }
}
- (BOOL)canControl { return ![self.payload[@"canControl"] isKindOfClass:NSNumber.class] || [self.payload[@"canControl"] boolValue]; }
- (NSString *)coverProblem {
    id value = self.payload[@"coverProblem"];
    return [value isKindOfClass:NSString.class] ? value : @"";
}
- (BOOL)canRotate:(BOOL)live { return live && [self canControl] && self.relayController != NULL; }
- (void)updateSensitivityLabels {
    NSString *trackpad = [NSString stringWithFormat:@"%@  %.2f×", [self label:@"trackpadSensitivity"], self.trackpadSlider.doubleValue];
    NSString *wheel = [NSString stringWithFormat:@"%@  %.2f×", [self label:@"wheelSensitivity"], self.wheelSlider.doubleValue];
    if (![self.trackpadSensitivityLabel.stringValue isEqualToString:trackpad]) self.trackpadSensitivityLabel.stringValue = trackpad;
    if (![self.wheelSensitivityLabel.stringValue isEqualToString:wheel]) self.wheelSensitivityLabel.stringValue = wheel;
}
- (void)sensitivityChanged:(id)sender {
    if (![self canControl] || ![sender isKindOfClass:NSControl.class]) return;
    NSControl *control = sender;
    const BOOL reset = [control isKindOfClass:NSButton.class];
    double trackpad = self.trackpadSlider.doubleValue, wheel = self.wheelSlider.doubleValue;
    if (control.tag == 1) trackpad = reset ? .65 : control.doubleValue;
    else if (control.tag == 2) wheel = reset ? .35 : control.doubleValue;
    else return;
    self.trackpadSlider.doubleValue = trackpad;
    self.wheelSlider.doubleValue = wheel;
    if (!isfinite(trackpad) || !isfinite(wheel) || trackpad < .1 || trackpad > 1.5 || wheel < .1 || wheel > 2.) return;
    [self updateSensitivityLabels];
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"trackpad":@(trackpad), @"wheel":@(wheel)} options:0 error:nil];
    if (data) relay_receipt([@"sensitivity " stringByAppendingString:[data base64EncodedStringWithOptions:0]]);
}
- (void)addSensitivityControls {
    [self.overflowMenu addItem:NSMenuItem.separatorItem];
    for (NSInteger i=0; i<2; i++) {
        NSString *key = i == 0 ? @"trackpadSensitivity" : @"wheelSensitivity";
        NSString *label = [self label:key];
        if (!label.length) continue;
        NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0,0,260,58)];
        NSTextField *title = [NSTextField labelWithString:label]; title.frame=NSMakeRect(16,32,230,20);
        [row addSubview:title];
        double value = [self.payload[i == 0 ? @"trackpadSensitivity" : @"wheelSensitivity"] doubleValue];
        if (!isfinite(value) || value < .1) value = i == 0 ? .65 : .35;
        NSSlider *slider = [NSSlider sliderWithValue:value minValue:.1 maxValue:i == 0 ? 1.5 : 2. target:self action:@selector(sensitivityChanged:)];
        slider.frame=NSMakeRect(16,7,144,22); slider.continuous=NO; slider.accessibilityLabel=label; slider.tag=i+1;
        slider.enabled=[self canControl]; [row addSubview:slider];
        if (i == 0) { self.trackpadSlider=slider; self.trackpadSensitivityLabel=title; }
        else { self.wheelSlider=slider; self.wheelSensitivityLabel=title; }
        NSButton *reset=[NSButton buttonWithTitle:[self label:@"sensitivityReset"] target:self action:@selector(sensitivityChanged:)];
        reset.frame=NSMakeRect(166,4,82,28); reset.tag=i+1; reset.enabled=[self canControl];
        reset.accessibilityLabel=[NSString stringWithFormat:@"%@ %@", label, [self label:@"sensitivityReset"]];
        [row addSubview:reset];
        NSMenuItem *item=[NSMenuItem new]; item.view=row; [self.overflowMenu addItem:item];
    }
    [self updateSensitivityLabels];
}
- (void)addQualityMenu {
    NSDictionary *quality = [self.payload[@"quality"] isKindOfClass:NSDictionary.class] ? self.payload[@"quality"] : nil;
    NSArray *choices = [quality[@"choices"] isKindOfClass:NSArray.class] ? quality[@"choices"] : nil;
    NSString *title = [self label:@"quality"];
    if (!title.length || !choices.count) return;
    NSInteger current = [quality[@"current"] isKindOfClass:NSNumber.class] ? [quality[@"current"] integerValue] : 0;
    BOOL enabled = [quality[@"enabled"] boolValue] && !self.disconnected;
    BOOL lower = NO, higher = NO;
    for (id value in choices) {
        if (![value isKindOfClass:NSNumber.class]) continue;
        lower |= [value integerValue] < current;
        higher |= [value integerValue] > current;
    }
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title]; menu.autoenablesItems = NO;
    for (NSArray *step in @[@[@"qualityLower", @(lower), @"quality lower"], @[@"qualityRaise", @(higher), @"quality raise"]]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[self label:step[0]] action:@selector(chooseQuality:) keyEquivalent:@""];
        item.target = self; item.representedObject = step[2]; item.enabled = enabled && [step[1] boolValue];
        [menu addItem:item];
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSString *group = [self label:@"qualityCap"];
    NSString *status = quality[@"status"];
    if (status.length) {
        group = [NSString stringWithFormat:@"%@ %ld Mbps, %@", group, (long) current, status];
        current = 0;
    } else if (current > 0 && ![choices containsObject:@(current)]) {
        group = [NSString stringWithFormat:@"%@ %ld Mbps", group, (long) current];
    }
    if (group.length) {
        NSMenuItem *header;
        if (@available(macOS 14.0, *)) header = [NSMenuItem sectionHeaderWithTitle:group];
        else { header = [[NSMenuItem alloc] initWithTitle:group action:nil keyEquivalent:@""]; header.enabled = NO; }
        [menu addItem:header];
    }
    for (id value in choices) {
        if (![value isKindOfClass:NSNumber.class]) continue;
        NSInteger megabits = [value integerValue];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%ld Mbps", (long) megabits]
            action:@selector(chooseQuality:) keyEquivalent:@""];
        item.target = self; item.tag = megabits; item.enabled = enabled;
        item.state = megabits == current ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:item];
    }
    NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    parent.submenu = menu; parent.enabled = enabled;
    [self.overflowMenu addItem:NSMenuItem.separatorItem];
    [self.overflowMenu addItem:parent];
    [self.deviceMenu addItem:NSMenuItem.separatorItem];
    [self.deviceMenu addItem:[parent copy]];
}
- (void)chooseQuality:(NSMenuItem *)sender {
    if (self.disconnected) return;
    if (sender.representedObject) relay_receipt(sender.representedObject);
    else if (sender.tag > 0) relay_receipt([NSString stringWithFormat:@"quality %ld", (long) sender.tag]);
}
- (void)performAction:(id)sender {
    NSInteger tag = [sender tag];
    switch (tag) {
        case RelayBack: [self key:AKEYCODE_BACK]; break;
        case RelayHome: [self key:AKEYCODE_HOME]; break;
        case RelayRecents: [self key:AKEYCODE_APP_SWITCH]; break;
        case RelayRotate: [self control:SC_CONTROL_MSG_TYPE_ROTATE_DEVICE]; break;
        case RelayCover:
            self.buttons[@(RelayCover)].state = [self.payload[@"covering"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
            if ([self.payload[@"canCover"] boolValue]) relay_receipt(@"cover");
            break;
        case RelayMore: [self popUpOverflowMenu]; break;
        case RelayDrawer: relay_receipt(@"drawer"); break;
        case RelayVolumeUp: [self key:AKEYCODE_VOLUME_UP]; break;
        case RelayVolumeDown: [self key:AKEYCODE_VOLUME_DOWN]; break;
        case RelayNotifications: [self control:SC_CONTROL_MSG_TYPE_EXPAND_NOTIFICATION_PANEL]; break;
        case RelayScreenshot: [self saveScreenshot]; break;
        case RelayPanelOff: [self switchPanel:NO]; break;
        case RelayPanelOn: [self switchPanel:YES]; break;
        case RelayCopyImage: [self copyScreenImage]; break;
        case RelayUnlockNormal: [self confirmUnlockRecord:NO]; break;
        case RelayUnlockPocket: [self confirmUnlockRecord:YES]; break;
        case RelayUnlockStop: if (self.relayController) sc_controller_unlock_request_stop(self.relayController, false); break;
        case RelayUnlockDiscard: if (self.relayController) sc_controller_unlock_request_stop(self.relayController, true); break;
        case RelayScreenOff:
            if ([self canControl] && !self.disconnected && [self.payload[@"state"] isEqualToString:@"live"]
                    && [self key:AKEYCODE_SLEEP]) relay_receipt(@"screenOff");
            break;
        case RelayActualSize: if ([self canUseActualSize]) sc_screen_resize_to_pixel_perfect(self.relayScreen); break;
        case RelayOnTop:
            self.native.level = self.native.level == NSFloatingWindowLevel ? NSNormalWindowLevel : NSFloatingWindowLevel;
            [self.deviceMenu itemWithTag:RelayOnTop].state = self.native.level == NSFloatingWindowLevel ? NSControlStateValueOn : NSControlStateValueOff;
            [self.overflowMenu itemWithTag:RelayOnTop].state = [self.deviceMenu itemWithTag:RelayOnTop].state;
            [self publishFrame];
            break;
        case RelayWake: if ([self canControl]) relay_receipt(@"wake"); break;
        case RelayRetry: relay_receipt(@"retry"); break;
        case RelayUndo: relay_receipt(@"coverUndo"); break;
        case RelayToolbarSettings: [self showToolbarSettings]; break;
        case RelayV4Customize: [self showV4Settings]; break;
        case RelayWakeSleep:
            if ([self.payload[@"state"] isEqualToString:@"live"]) { if ([self key:AKEYCODE_SLEEP]) relay_receipt(@"screenOff"); }
            else if ([self canControl] && !self.disconnected && [self.payload[@"state"] isEqualToString:@"screenOff"]) relay_receipt(@"wake");
            break;
        case RelayVolumeMute: [self key:AKEYCODE_VOLUME_MUTE]; break;
        case RelayAudio: [self requestHostCommand:@"phoneAudioForwarding"]; break;
        case RelayRotationGuard: [self requestHostCommand:@"rotationGuard"]; break;
        case RelayFrameRate:
            [self setFrameRateVisible:!self.showsFrameRate];
            [self.overflowMenu itemWithTag:RelayFrameRate].state = self.showsFrameRate ? NSControlStateValueOn : NSControlStateValueOff;
            break;
    }
}
- (NSButton *)button:(NSInteger)tag label:(NSString *)key symbol:(NSString *)symbol shortcut:(NSString *)shortcut {
    NSButton *button = [NSButton buttonWithTitle:@"" target:self action:@selector(performAction:)];
    button.tag = tag; button.bordered = NO; button.imagePosition = NSImageOnly;
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:[self label:key]];
    button.accessibilityLabel = [self label:key];
    button.toolTip = shortcut.length ? [NSString stringWithFormat:@"%@ (%@)", [self label:key], shortcut] : [self label:key];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.widthAnchor constraintEqualToConstant:SC_RELAY_MIRROR_CONTROL_POINTS].active = YES;
    [button.heightAnchor constraintEqualToConstant:SC_RELAY_MIRROR_CONTROL_POINTS].active = YES;
    self.buttons[@(tag)] = button;
    return button;
}
- (BOOL)canUseActualSize {
    return !self.fullScreenTransition && !(self.native.styleMask & NSWindowStyleMaskFullScreen)
        && sc_screen_can_resize_to_pixel_perfect(self.relayScreen);
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu itemWithTag:RelayActualSize].enabled = [self canUseActualSize];
}
- (void)addMenu:(NSInteger)tag label:(NSString *)key shortcut:(NSString *)shortcut {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[self label:key] action:@selector(performAction:) keyEquivalent:shortcut];
    item.target = self; item.tag = tag;
    item.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    item.enabled = tag == RelayCopyImage || tag == RelayScreenshot ? [self hasShownFrame]
        : tag == RelayActualSize ? [self canUseActualSize]
        : ([self canControl] && !self.disconnected && [self.payload[@"state"] isEqualToString:@"live"]) || tag == RelayOnTop || tag == RelayDrawer;
    [self.deviceMenu addItem:item];
}
- (struct sc_relay_toolbar_layout)toolbarLayout {
    struct sc_relay_toolbar_layout layout;
    id shared = self.payload[@"controls"][@"toolbar"];
    NSUserDefaults *defaults = [self chromeDefaults];
    NSString *saved = [defaults stringForKey:@"RelayToolbarLayout"];
    if ([shared isKindOfClass:NSString.class] && sc_relay_toolbar_parse([shared UTF8String], &layout)) return layout;
    if (saved.length && sc_relay_toolbar_parse(saved.UTF8String, &layout)) return layout;
    sc_relay_toolbar_default(&layout);
    id legacy = [defaults objectForKey:@"RelayToolbarOrder"];
    if ([legacy isKindOfClass:NSArray.class]) {
        char text[256] = ""; size_t used = 0;
        for (id tag in legacy) {
            if (![tag isKindOfClass:NSNumber.class] || [tag integerValue] < 1 || [tag integerValue] > 7) continue;
            int n = snprintf(text + used, sizeof text - used, "%s%s:R:1", used ? "," : "", sc_relay_toolbar_names[[tag integerValue] - 1]);
            if (n < 0 || (size_t)n >= sizeof text - used) break;
            used += (size_t)n;
        }
        if (used) sc_relay_toolbar_parse(text, &layout);
    }
    return layout;
}
- (void)saveToolbarLayout:(const struct sc_relay_toolbar_layout *)layout {
    char text[512]; sc_relay_toolbar_format(layout, text, sizeof text);
    NSString *wire = [NSString stringWithUTF8String:text];
    [[self chromeDefaults] setObject:wire forKey:@"RelayToolbarLayout"];
    NSMutableDictionary *payload = [self.payload mutableCopy];
    NSMutableDictionary *controls = [payload[@"controls"] mutableCopy] ?: [NSMutableDictionary dictionary];
    controls[@"toolbar"] = wire; payload[@"controls"] = controls; self.payload = payload;
    relay_receipt([@"toolbar " stringByAppendingString:wire]);
}
- (int)barPlace { return sc_relay_chrome_bar(&_chrome, self.chromeLandscape); }
- (BOOL)barInTitlebar { return self.chrome.style == SC_RELAY_STYLE_TOOLBAR && [self barPlace] == SC_RELAY_PLACE_TOP; }
- (struct sc_relay_insets)chromeInsets { return sc_relay_chrome_insets(&_chrome, self.chromeLandscape); }
- (NSUserDefaults *)chromeDefaults {
    NSString *suite = RelayChromeSuite;
    if ([suite isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return NSUserDefaults.standardUserDefaults;
    return [[NSUserDefaults alloc] initWithSuiteName:suite] ?: NSUserDefaults.standardUserDefaults;
}
- (void)saveChromeKey:(NSString *)key value:(NSString *)value {
    NSUserDefaults *defaults = [self chromeDefaults];
    [defaults setObject:value forKey:key];
    [defaults removeObjectForKey:@"RelayToolbarAtBottom"];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:RelayChromeChanged object:nil userInfo:nil deliverImmediately:YES];
}
- (void)applyStoredAppearance {
    NSString *name = [[self chromeDefaults] stringForKey:@"RelayAppAppearance"];
    NSAppearance *target = [name isEqualToString:@"dark"] ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]
        : [name isEqualToString:@"light"] ? [NSAppearance appearanceNamed:NSAppearanceNameAqua] : nil;
    if (!(NSApp.appearance == target || [NSApp.appearance.name isEqualToString:target.name])) NSApp.appearance = target;
}
- (void)chromeStoreChanged:(NSNotification *)note {
    (void)note;
    [self applyStoredAppearance];
    NSUserDefaults *d = [self chromeDefaults];
    NSString *(^field)(NSString *, NSString *) = ^NSString *(NSString *key, NSString *fallback) {
        NSString *value = [d stringForKey:key]; return value.length ? value : fallback;
    };
    NSString *placement = [d stringForKey:@"RelayToolbarPlacement"] ?: ([d boolForKey:@"RelayToolbarAtBottom"] ? @"bottom" : @"top");
    NSString *style = field(@"RelayMirrorChromeStyle", @(relay_style_names[self.launchStyle]));
    NSString *wire = [NSString stringWithFormat:@"style=%@;placement=%@;landscape=%@;float=%@;edge=%@;frame=%@;drawer=%@",
        style, placement, field(@"RelayToolbarPlacementLandscape", @"-"),
        field(@"RelayToolbarFloatOrigin", @"0.5,0.92"), field(@"RelayEdgeBar", @"1,0.2,bottom"),
        field(@"RelayDeviceFrame", @"threeButton,1,auto,auto"), field(@"RelayDrawerSide", @"auto")];
    if ([style isEqualToString:@"v4"]) wire = [wire stringByAppendingFormat:@";v4=%@", field(RelayV4LookKey, @"")];
    NSDictionary *labels = [d dictionaryForKey:RelayV4LabelsKey] ?: @{};
    BOOL labelsChanged = ![labels isEqualToDictionary:self.v4Labels ?: @{}];
    self.v4Labels = labels;
    if (![self applyChromeWire:wire] && labelsChanged) [self refreshToolbarPlacement];
}
- (BOOL)applyChromeWire:(NSString *)wire {
    struct sc_relay_chrome next; sc_relay_chrome_parse(wire.UTF8String, &next);
    char before[1024], after[1024];
    sc_relay_chrome_format(&_chrome, before, sizeof before); sc_relay_chrome_format(&next, after, sizeof after);
    if (!strcmp(before, after)) return NO;
    self.chrome = next;
    [self refreshToolbarPlacement];
    if (self.v4Settings && next.style != SC_RELAY_STYLE_V4) [self closeV4Settings:nil];
    else if (self.v4Settings) [self refreshV4Settings];
    return YES;
}
- (void)setChromeOrientation:(BOOL)landscape {
    if (landscape == self.chromeLandscape) return;
    self.chromeLandscape = landscape;
    if (self.native && self.payload) {
        @autoreleasepool { [self layoutTitle]; [self refreshToolbarPlacement]; }
    }
}
- (void)syncChromeGeometry {
    NSView *content = self.native.contentView;
    if (!content || !self.relayScreen) return;
    SDL_FRect r = self.relayScreen->rect;
    NSRect picture = NSMakeRect(r.x, content.bounds.size.height - (r.y + r.h), r.w, r.h);
    if (self.deviceFrame && (!NSEqualRects(picture, self.deviceFrame.picture) || !NSEqualRects(self.deviceFrame.frame, content.bounds))) {
        self.deviceFrame.frame = content.bounds;
        self.deviceFrame.picture = picture;
        [self.deviceFrame layoutKeys];
        self.deviceFrame.needsDisplay = YES;
    }
}
- (void)placeFloatBar {
    NSView *content = self.native.contentView;
    if (!content || self.floatDragging) return;
    NSSize size = self.chromeBar.frame.size;
    struct sc_relay_rect r = sc_relay_float_frame(self.chrome.float_x, self.chrome.float_y, (float) content.bounds.size.width,
        (float) content.bounds.size.height, (float) size.width, (float) size.height);
    NSRect frame = NSMakeRect(r.x, r.y, r.w, r.h);
    if (!NSEqualRects(frame, self.chromeBar.frame)) self.chromeBar.frame = frame;
}
- (void)installEdgeBar:(RelayHoverView *)bar constraints:(NSMutableArray *)constraints content:(NSView *)content {
    const BOOL autoHide = self.chrome.edge_auto_hide;
    self.edgeState = sc_relay_edge_init(autoHide);
    __weak RelayTitlebarController *weak = self;
    bar.onEnter = ^{ [weak edgeEvent:SC_RELAY_EDGE_ENTER_BAR]; };
    bar.onExit = ^{ [weak edgeEvent:SC_RELAY_EDGE_EXIT_BAR]; };
    if (autoHide) {
        RelayEdgeStrip *strip = [[RelayEdgeStrip alloc] init]; strip.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:strip positioned:NSWindowAbove relativeTo:nil];
        const CGFloat thickness = 8;
        switch (self.chrome.edge) {
            case SC_RELAY_PLACE_TOP: [constraints addObjectsFromArray:@[[strip.topAnchor constraintEqualToAnchor:content.topAnchor], [strip.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [strip.trailingAnchor constraintEqualToAnchor:content.trailingAnchor], [strip.heightAnchor constraintEqualToConstant:thickness]]]; break;
            case SC_RELAY_PLACE_LEFT: [constraints addObjectsFromArray:@[[strip.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [strip.topAnchor constraintEqualToAnchor:content.topAnchor], [strip.bottomAnchor constraintEqualToAnchor:content.bottomAnchor], [strip.widthAnchor constraintEqualToConstant:thickness]]]; break;
            case SC_RELAY_PLACE_RIGHT: [constraints addObjectsFromArray:@[[strip.trailingAnchor constraintEqualToAnchor:content.trailingAnchor], [strip.topAnchor constraintEqualToAnchor:content.topAnchor], [strip.bottomAnchor constraintEqualToAnchor:content.bottomAnchor], [strip.widthAnchor constraintEqualToConstant:thickness]]]; break;
            default: [constraints addObjectsFromArray:@[[strip.bottomAnchor constraintEqualToAnchor:content.bottomAnchor], [strip.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [strip.trailingAnchor constraintEqualToAnchor:content.trailingAnchor], [strip.heightAnchor constraintEqualToConstant:thickness]]]; break;
        }
        strip.onEnter = ^{ [weak edgeEvent:SC_RELAY_EDGE_ENTER_STRIP]; };
        strip.onExit = ^{ [weak edgeEvent:SC_RELAY_EDGE_EXIT_STRIP]; };
        self.edgeStrip = strip;
    }
    bar.alphaValue = self.edgeState.visible ? 1 : 0; bar.hidden = !self.edgeState.visible;
}
- (void)edgeEvent:(enum sc_relay_edge_event)event {
    struct sc_relay_edge_state state = self.edgeState;
    enum sc_relay_edge_action action = sc_relay_edge_apply(&state, event, self.chrome.edge_auto_hide);
    self.edgeState = state;
    if (action != SC_RELAY_EDGE_NONE) ++self.edgeToken;
    if (action == SC_RELAY_EDGE_SCHEDULE_SHOW || action == SC_RELAY_EDGE_SCHEDULE_HIDE) {
        NSUInteger token = self.edgeToken;
        __weak RelayTitlebarController *weak = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.chrome.edge_delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            RelayTitlebarController *owner = weak;
            if (!owner || owner.edgeToken != token) return;
            struct sc_relay_edge_state later = owner.edgeState;
            sc_relay_edge_apply(&later, SC_RELAY_EDGE_DELAY_ELAPSED, owner.chrome.edge_auto_hide);
            owner.edgeState = later;
            [owner syncEdgeVisibility];
        });
    }
    [self syncEdgeVisibility];
}
- (void)syncEdgeVisibility {
    RelayHoverView *bar = self.chromeBar;
    if (!bar || self.chrome.style != SC_RELAY_STYLE_EDGE) return;
    BOOL visible = self.edgeState.visible;
    if (visible == !bar.hidden && bar.alphaValue == (visible ? 1 : 0)) return;
    if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        if (visible) bar.hidden = NO;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.12; bar.animator.alphaValue = visible ? 1 : 0;
        } completionHandler:^{ if (!self.edgeState.visible) bar.hidden = YES; }];
    } else { bar.alphaValue = visible ? 1 : 0; bar.hidden = !visible; }
}
- (void)showCommands {
    NSView *content = self.native.contentView;
    if (!content || !self.deviceMenu) return;
    [self trackMenu:self.deviceMenu from:content at:NSMakePoint(NSMidX(content.bounds) - 90, NSMaxY(content.bounds) - 24)];
}
- (NSButton *)frameKey:(NSInteger)tag label:(NSString *)key symbol:(NSString *)symbol color:(NSColor *)color enabled:(BOOL)enabled {
    NSButton *button = [NSButton buttonWithTitle:@"" target:self action:@selector(performAction:)];
    button.tag = tag; button.bordered = NO; button.enabled = enabled;
    button.toolTip = [self label:key]; button.accessibilityLabel = [self label:key];
    if (symbol) {
        button.imagePosition = NSImageOnly;
        button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:[self label:key]];
        button.contentTintColor = color;
    } else {
        button.imagePosition = NSNoImage; button.wantsLayer = YES;
        button.layer.backgroundColor = color.CGColor; button.layer.cornerRadius = 2;
    }
    return button;
}
- (void)buildDeviceFrame:(BOOL)live content:(NSView *)content {
    if (!content) return;
    RelayDeviceFrameView *frame = [[RelayDeviceFrameView alloc] initWithFrame:content.bounds];
    frame.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    frame.chrome = self.chrome; frame.landscape = self.chromeLandscape;
    NSMutableArray<NSButton *> *keys = [NSMutableArray array];
    NSColor *keyColor = [NSColor colorWithWhite:0.55 alpha:1],
        *navColor = [NSColor colorWithWhite:self.chrome.bezel == SC_RELAY_BEZEL_SILVER ? 0.25 : 0.85 alpha:1];
    if (self.chrome.side_buttons) {
        BOOL power = [self canControl] && !self.disconnected && ([self.payload[@"state"] isEqualToString:@"live"] || [self.payload[@"state"] isEqualToString:@"screenOff"]);
        [keys addObject:[self frameKey:RelayVolumeUp label:@"volumeUp" symbol:nil color:keyColor enabled:live]];
        [keys addObject:[self frameKey:RelayVolumeDown label:@"volumeDown" symbol:nil color:keyColor enabled:live]];
        [keys addObject:[self frameKey:RelayWakeSleep label:@"wakeSleep" symbol:nil color:keyColor enabled:power]];
    }
    if (self.chrome.nav == SC_RELAY_NAV_THREE) {
        [keys addObject:[self frameKey:RelayBack label:@"back" symbol:@"chevron.backward" color:navColor enabled:live]];
        [keys addObject:[self frameKey:RelayHome label:@"home" symbol:@"circle" color:navColor enabled:live]];
        [keys addObject:[self frameKey:RelayRecents label:@"recents" symbol:@"square" color:navColor enabled:live]];
    } else {
        [keys addObject:[self frameKey:RelayHome label:@"home" symbol:nil color:navColor enabled:live]];
    }
    for (NSButton *key in keys) [frame addSubview:key];
    frame.keys = keys;
    [content addSubview:frame positioned:NSWindowAbove relativeTo:nil];
    self.deviceFrame = frame;
    [self syncChromeGeometry];
}
- (NSString *)toolbarLabel:(int)item {
    NSArray *keys = @[@"back", @"home", @"recents", @"rotate", @"cover", @"more", @"drawer", @"wakeSleep",
        @"volumeDown", @"volumeUp", @"volumeMute", @"audio", @"rotationGuard"];
    return [self label:keys[item]];
}
- (BOOL)hostCommandAvailable:(NSString *)name {
    id state = self.payload[@"controls"][@"commands"][name];
    return [state isKindOfClass:NSString.class] && [state isEqualToString:@"available"];
}
- (NSString *)hostCommandNote:(NSString *)name {
    id state = self.payload[@"controls"][@"commands"][name];
    NSDictionary *keys = @{@"unsupported": @"commandUnsupported", @"offline": @"commandOffline", @"locked": @"commandLocked",
        @"pending": @"commandPending", @"permissionRequired": @"commandPermission", @"failed": @"commandFailed"};
    NSString *key = [state isKindOfClass:NSString.class] ? keys[state] : @"commandUnsupported";
    return key ? [self label:key] : @"";
}
- (void)requestHostCommand:(NSString *)name {
    if (self.disconnected || ![self hostCommandAvailable:name]) return;
    relay_receipt([@"command " stringByAppendingString:name]);
}
- (NSNumber *)tagForMouseAction:(NSString *)action {
    NSDictionary *map = @{@"back": @(RelayBack), @"home": @(RelayHome), @"recents": @(RelayRecents),
        @"volumeUp": @(RelayVolumeUp), @"volumeDown": @(RelayVolumeDown), @"volumeMute": @(RelayVolumeMute),
        @"wakePower": @(RelayWake)};
    return map[action];
}
- (NSNumber *)mappedTagForButton:(NSInteger)button {
    if (button < 3) return nil;
    NSDictionary *mouse = self.payload[@"controls"][@"mouse"];
    if (![mouse isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *role in @[@"back", @"forward"]) {
        NSDictionary *entry = mouse[role];
        if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"button"] isKindOfClass:NSNumber.class]
                || ![entry[@"action"] isKindOfClass:NSString.class] || [entry[@"button"] integerValue] != button) continue;
        NSNumber *tag = [self tagForMouseAction:entry[@"action"]];
        if (tag) return tag;
    }
    return nil;
}
- (BOOL)admitsMappedButton:(NSInteger)tag {
    if (tag == RelayWake) return [self canControl];
    if (!self.relayScreen || self.relayScreen->paused || self.disconnected) return NO;
    return [self canControl] && self.relayController && [self.payload[@"state"] isEqualToString:@"live"];
}
- (void)refreshToolbarPlacement {
    if (self.menuTracking) { self.chromeRebuildPending = YES; return; }
    [self rebuildControls]; [self rebuildOverlay]; [self applyFrameRateVisibility];
    if (self.toolbarSettings) [self refreshToolbarSettings];
    if (self.relayScreen && self.relayScreen->window) {
        SDL_Event event = {0}; event.type = SDL_EVENT_WINDOW_EXPOSED;
        event.window.windowID = SDL_GetWindowID(self.relayScreen->window);
        SDL_PushEvent(&event);
    }
}
- (void)chooseToolbarPosition:(NSSegmentedControl *)sender {
    struct sc_relay_chrome next = self.chrome;
    next.style = SC_RELAY_STYLE_TOOLBAR;
    enum sc_relay_place place = sender.selectedSegment == 1 ? SC_RELAY_PLACE_BOTTOM : SC_RELAY_PLACE_TOP;
    BOOL landscape = self.chromeLandscape && next.landscape_placement != SC_RELAY_PLACE_NONE;
    if (landscape) next.landscape_placement = place;
    else next.placement = place;
    self.chrome = next;
    [[self chromeDefaults] setObject:@(sc_relay_place_name(place))
        forKey:landscape ? @"RelayToolbarPlacementLandscape" : @"RelayToolbarPlacement"];
    [self saveChromeKey:@"RelayMirrorChromeStyle" value:@"toolbar"];
    [self refreshToolbarPlacement];
}
- (void)editToolbar:(NSControl *)sender {
    NSInteger kind = sender.tag / 100, item = sender.tag % 100;
    if (item < 0 || item >= SC_RELAY_ITEM_COUNT) return;
    struct sc_relay_toolbar_layout layout = [self toolbarLayout];
    int at = sc_relay_toolbar_index(&layout, (int)item);
    BOOL changed = NO;
    if (kind == 1) changed = sc_relay_toolbar_move(&layout, (int)item, -1);
    else if (kind == 2) changed = sc_relay_toolbar_move(&layout, (int)item, 1);
    else if (kind == 3) changed = sc_relay_toolbar_set_visible(&layout, (int)item,
        ((NSButton *)sender).state == NSControlStateValueOn, layout.entries[at].right);
    else if (kind == 4) changed = sc_relay_toolbar_place(&layout, (int)item, !layout.entries[at].right);
    if (!changed) return;
    [self saveToolbarLayout:&layout];
    [self refreshToolbarPlacement];
}
- (void)resetToolbar:(id)sender {
    (void)sender;
    [[self chromeDefaults] removeObjectForKey:@"RelayToolbarLayout"];
    [[self chromeDefaults] removeObjectForKey:@"RelayToolbarOrder"];
    struct sc_relay_chrome standard; sc_relay_chrome_default(&standard);
    self.chrome = standard;
    for (NSString *key in @[@"RelayToolbarPlacement", @"RelayToolbarPlacementLandscape", @"RelayToolbarFloatOrigin", @"RelayToolbarAtBottom"])
        [[self chromeDefaults] removeObjectForKey:key];
    [self saveChromeKey:@"RelayMirrorChromeStyle" value:@"toolbar"];
    struct sc_relay_toolbar_layout layout; sc_relay_toolbar_default(&layout);
    [self saveToolbarLayout:&layout];
    [self refreshToolbarPlacement];
}
- (void)closeToolbarSettings:(id)sender {
    (void)sender;
    [self.native endSheet:self.toolbarSettings]; [self.toolbarSettings orderOut:nil]; self.toolbarSettings = nil;
}
- (void)showToolbarSettings {
    if (self.toolbarSettings) return;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 420, 640)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    panel.title = [self label:@"toolbarCustomize"]; self.toolbarSettings = panel;
    [self rebuildToolbarSettings]; [self.native beginSheet:panel completionHandler:nil];
}
- (NSButton *)settingsButton:(NSString *)symbol kind:(NSInteger)kind item:(int)item name:(NSString *)name key:(NSString *)key {
    NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
        target:self action:@selector(editToolbar:)];
    button.tag = kind * 100 + item;
    button.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, [self label:key]];
    button.toolTip = button.accessibilityLabel; button.refusesFirstResponder = NO;
    return button;
}
- (void)rebuildToolbarSettings {
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 420, 640)];
    self.toolbarSettings.contentView = content;
    NSStackView *stack = [[NSStackView alloc] init]; stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading; stack.spacing = 6; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20], [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20]]];
    [stack addArrangedSubview:[NSTextField labelWithString:[self label:@"toolbarPosition"]]];
    NSSegmentedControl *position = [NSSegmentedControl segmentedControlWithLabels:@[[self label:@"toolbarTop"], [self label:@"toolbarBottom"]]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chooseToolbarPosition:)];
    position.accessibilityLabel = [self label:@"toolbarPosition"];
    [stack addArrangedSubview:position];
    [stack addArrangedSubview:[NSTextField labelWithString:[self label:@"toolbarOrder"]]];
    const struct sc_relay_toolbar_layout layout = [self toolbarLayout];
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        const int item = layout.entries[i].item;
        NSString *name = [self toolbarLabel:item];
        NSStackView *row = [[NSStackView alloc] init]; row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        row.spacing = 6; row.translatesAutoresizingMaskIntoConstraints = NO;
        NSButton *shown = [NSButton checkboxWithTitle:name target:self action:@selector(editToolbar:)];
        shown.tag = 300 + item; shown.enabled = !sc_relay_toolbar_required(item);
        shown.accessibilityLabel = name;
        [shown.widthAnchor constraintEqualToConstant:190].active = YES;
        [row addArrangedSubview:shown];
        [row addArrangedSubview:[self settingsButton:@"chevron.up" kind:1 item:item name:name key:@"toolbarEarlier"]];
        [row addArrangedSubview:[self settingsButton:@"chevron.down" kind:2 item:item name:name key:@"toolbarLater"]];
        [row addArrangedSubview:[self settingsButton:@"arrow.right.to.line" kind:4 item:item name:name key:@"toolbarRight"]];
        NSTextField *hint = [NSTextField labelWithString:@""]; hint.font = [NSFont preferredFontForTextStyle:NSFontTextStyleCaption1 options:@{}];
        hint.textColor = NSColor.secondaryLabelColor; hint.tag = 500 + item; [row addArrangedSubview:hint];
        [stack addArrangedSubview:row];
    }
    NSStackView *footer = [[NSStackView alloc] init]; footer.spacing = 12;
    [footer addArrangedSubview:[NSButton buttonWithTitle:[self label:@"toolbarReset"] target:self action:@selector(resetToolbar:)]];
    NSButton *done = [NSButton buttonWithTitle:[self label:@"done"] target:self action:@selector(closeToolbarSettings:)];
    done.keyEquivalent = @"\r"; [footer addArrangedSubview:done]; [stack addArrangedSubview:footer];
    [self refreshToolbarSettings];
}
- (void)refreshToolbarSettings {
    NSStackView *stack = self.toolbarSettings.contentView.subviews.firstObject;
    NSSegmentedControl *position = stack.arrangedSubviews[1];
    const int place = [self barPlace];
    position.selectedSegment = place == SC_RELAY_PLACE_BOTTOM ? 1 : place == SC_RELAY_PLACE_TOP ? 0 : -1;
    struct sc_relay_toolbar_layout layout = [self toolbarLayout];
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        const struct sc_relay_toolbar_entry entry = layout.entries[i];
        struct sc_relay_toolbar_layout earlier = layout, later = layout;
        NSButton *shown = [stack viewWithTag:300 + entry.item], *side = [stack viewWithTag:400 + entry.item];
        [stack insertArrangedSubview:shown.superview atIndex:3 + i];
        shown.state = entry.visible ? NSControlStateValueOn : NSControlStateValueOff;
        ((NSButton *)[stack viewWithTag:100 + entry.item]).enabled = sc_relay_toolbar_move(&earlier, entry.item, -1);
        ((NSButton *)[stack viewWithTag:200 + entry.item]).enabled = sc_relay_toolbar_move(&later, entry.item, 1);
        side.image = [NSImage imageWithSystemSymbolName:entry.right ? @"arrow.left.to.line" : @"arrow.right.to.line" accessibilityDescription:nil];
        side.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", [self toolbarLabel:entry.item], [self label:entry.right ? @"toolbarLeft" : @"toolbarRight"]];
        side.toolTip = side.accessibilityLabel; side.enabled = entry.visible;
        NSString *note = @"";
        for (NSString *command in [self hostCommandsForItem:entry.item]) if (![self hostCommandAvailable:command]) note = [self hostCommandNote:command];
        NSTextField *hint = [stack viewWithTag:500 + entry.item];
        hint.stringValue = note; hint.hidden = !note.length;
    }
    [self.toolbarSettings layoutIfNeeded]; [self.toolbarSettings recalculateKeyViewLoop];
}
- (NSArray<NSString *> *)hostCommandsForItem:(int)item {
    switch (item) {
        case SC_RELAY_ITEM_AUDIO: return @[@"phoneAudioForwarding"];
        case SC_RELAY_ITEM_ROTATION_GUARD: return @[@"rotationGuard"];
        default: return @[];
    }
}
- (CGFloat)titleLeading {
    CGFloat leading = 3 * SC_RELAY_MIRROR_TOOLBAR_HEIGHT;
    for (NSNumber *kind in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)]) {
        NSButton *button = [self.native standardWindowButton:kind.unsignedIntegerValue];
        if (button && !button.hidden) leading = MAX(leading,
            NSMaxX([button convertRect:button.bounds toView:nil]) + SC_RELAY_MIRROR_SPACING_CONTENT);
    }
    return leading;
}
- (void)fitToolbar:(CGFloat)leading {
    NSView *content = self.native.contentView;
    if (self.toolbarGroups.count != 2 || !content) return;
    const int place = [self barPlace];
    const BOOL overPicture = self.chrome.style == SC_RELAY_STYLE_EDGE || place == SC_RELAY_PLACE_FLOAT;
    const CGFloat pad = SC_RELAY_MIRROR_SPACING_CONTENT, inset = overPicture ? 2 * 8 + 2 * 6 : 0;
    CGFloat available;
    if ([self barInTitlebar]) {
        CGFloat name = MIN(SC_RELAY_V4_NAME_MIN, ceil(self.deviceLabel.intrinsicContentSize.width));
        available = self.native.frame.size.width - leading - 3 * pad - name;
    } else if (self.toolbarVertical) available = content.bounds.size.height - pad - inset;
    else available = content.bounds.size.width - 2 * pad - inset;
    float length[SC_RELAY_ITEM_COUNT];
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) length[i] = SC_RELAY_MIRROR_CONTROL_POINTS;
    struct sc_relay_toolbar_layout layout = [self toolbarLayout];
    bool in_bar[SC_RELAY_ITEM_COUNT];
    sc_relay_toolbar_fit(&layout, length, SC_RELAY_MIRROR_SPACING_TIGHT, (float) (available - pad), in_bar);
    [self.collapsedTags removeAllObjects];
    for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
        NSButton *button = self.toolbarItemButtons[@(layout.entries[i].item)];
        if (!button) continue;
        BOOL hide = !in_bar[layout.entries[i].item];
        if (button.hidden != hide) button.hidden = hide;
        if (hide) [self.collapsedTags addObject:@(button.tag)];
    }
    CGFloat lengths[2];
    for (int i = 0; i < 2; ++i) {
        NSUInteger n = 0;
        for (NSView *view in self.toolbarGroups[i].arrangedSubviews) if (!view.hidden) ++n;
        lengths[i] = n ? n * SC_RELAY_MIRROR_CONTROL_POINTS + (n - 1) * SC_RELAY_MIRROR_SPACING_TIGHT : 0;
        if (self.toolbarGroupLengths[i].constant != lengths[i]) self.toolbarGroupLengths[i].constant = lengths[i];
    }
    const CGFloat gap = lengths[0] > 0 && lengths[1] > 0 ? pad : 0;
    if (self.toolbarRow.spacing != gap) self.toolbarRow.spacing = gap;
    if (self.chrome.style == SC_RELAY_STYLE_TOOLBAR && (place == SC_RELAY_PLACE_TOP || place == SC_RELAY_PLACE_BOTTOM))
        self.controlsWidth = lengths[0] + lengths[1] + gap;
    const CGFloat barLength = lengths[0] + lengths[1] + gap + 2 * 8;
    if (self.edgeBarLength && self.edgeBarLength.constant != barLength) self.edgeBarLength.constant = barLength;
    if (place == SC_RELAY_PLACE_FLOAT && self.chromeBar && !self.floatDragging && self.chromeBar.frame.size.width != barLength) {
        NSRect frame = self.chromeBar.frame; frame.size.width = barLength; self.chromeBar.frame = frame;
        [self placeFloatBar];
    }
}

- (NSString *)v4Text:(NSString *)key fallback:(NSString *)fallback {
    NSString *value = [self label:key]; return value.length ? value : fallback;
}
- (NSString *)v4DefaultLabel:(int)bar item:(int)item {
    static NSString *const keys[SC_RELAY_V4_BAR_COUNT][SC_RELAY_V4_MAX_ITEMS] = {
        {@"v4.name", @"v4.link", @"v4.fps", nil, nil}, {@"v4.cover", @"v4.rotate", @"v4.shot", @"v4.drawer", @"v4.more"},
        {@"v4.back", @"v4.home", @"v4.recents", nil, nil}};
    static NSString *const fallback[SC_RELAY_V4_BAR_COUNT][SC_RELAY_V4_MAX_ITEMS] = {
        {@"이름", @"연결 표시", @"FPS", nil, nil}, {@"가리기", @"회전", @"스크린샷", @"곁 서랍", @"더 보기"},
        {@"뒤로", @"홈", @"최근 앱", nil, nil}};
    return [self v4Text:keys[bar][item] fallback:fallback[bar][item]];
}
- (NSString *)v4LabelKey:(int)bar item:(int)item {
    return [NSString stringWithFormat:@"%s.%s", sc_relay_v4_bar_names[bar], sc_relay_v4_names[bar][item]];
}
- (NSString *)v4CustomLabel:(int)bar item:(int)item {
    id custom = self.v4Labels[[self v4LabelKey:bar item:item]];
    return [custom isKindOfClass:NSString.class] ? [custom stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : @"";
}
- (NSString *)v4Label:(int)bar item:(int)item {
    NSString *custom = [self v4CustomLabel:bar item:item];
    return custom.length ? custom : [self v4DefaultLabel:bar item:item];
}
- (NSString *)v4NameText {
    NSString *custom = [self v4CustomLabel:SC_RELAY_V4_TITLE item:SC_RELAY_V4_NAME];
    return custom.length ? custom : (self.native.title ?: @"");
}
- (NSString *)v4ModeName:(int)mode {
    return mode == SC_RELAY_V4_ICON ? [self v4Text:@"v4.modeIcon" fallback:@"아이콘만"]
         : mode == SC_RELAY_V4_TEXT ? [self v4Text:@"v4.modeText" fallback:@"글자만"] : [self v4Text:@"v4.modeBoth" fallback:@"아이콘과 글자"];
}
- (NSString *)v4WidthName:(int)width {
    return width == SC_RELAY_V4_NARROW ? [self v4Text:@"v4.narrow" fallback:@"좁게"]
         : width == SC_RELAY_V4_WIDE ? [self v4Text:@"v4.wide" fallback:@"넓게"] : [self v4Text:@"v4.normal" fallback:@"보통"];
}
- (BOOL)v4ShowsFrameRate {
    return self.chrome.style == SC_RELAY_STYLE_V4 && sc_relay_v4_shown(&_chrome.v4, SC_RELAY_V4_TITLE, SC_RELAY_V4_FPS);
}
- (NSDictionary *)linkInfo { id value = self.payload[@"link"]; return [value isKindOfClass:NSDictionary.class] ? value : nil; }
- (NSString *)linkValue:(NSString *)key { id value = [self linkInfo][key]; return [value isKindOfClass:NSString.class] ? value : @""; }
- (NSString *)v4LinkText {
    NSString *custom = [self v4CustomLabel:SC_RELAY_V4_TITLE item:SC_RELAY_V4_LINK];
    return custom.length ? custom : [self linkValue:@"chip"];
}
- (BOOL)linkStopped { return [self linkInfo] && ![[self linkValue:@"state"] isEqualToString:@"connected"]; }
- (NSString *)v4LinkHelp {
    NSString *help = [self linkValue:@"help"];
    return help.length ? help : [self linkValue:@"chip"];
}
- (NSString *)v4LinkSymbol {
    NSString *state = [self linkValue:@"state"];
    if ([state isEqualToString:@"connected"]) return @(sc_relay_v4_path_symbol([self linkValue:@"path"].UTF8String));
    if ([state isEqualToString:@"paused"] || [state isEqualToString:@"phoneStopped"]) return @"pause.circle";
    if ([state isEqualToString:@"searching"]) return @"arrow.triangle.2.circlepath";
    return @"xmark.circle";
}
- (NSColor *)v4LinkTint {
    NSString *tone = [self linkValue:@"tone"];
    if ([tone isEqualToString:@"on"]) return NSColor.systemGreenColor;
    if ([tone isEqualToString:@"stopped"]) return NSColor.systemOrangeColor;
    if ([tone isEqualToString:@"trying"]) return NSColor.controlAccentColor;
    return NSColor.secondaryLabelColor;
}
- (CGFloat)v4TextWidth:(NSString *)text font:(NSFont *)font {
    return text.length ? ceil([text sizeWithAttributes:@{NSFontAttributeName: font}].width) : 0;
}
- (void)v4Apply:(enum sc_relay_v4_mode)mode text:(NSString *)text to:(NSButton *)button {
    button.title = mode == SC_RELAY_V4_ICON ? @"" : text;
    button.imagePosition = mode == SC_RELAY_V4_ICON ? NSImageOnly : mode == SC_RELAY_V4_TEXT ? NSNoImage : NSImageLeading;
}
- (NSButton *)v4Button:(NSInteger)tag symbol:(NSString *)symbol image:(NSImage *)image text:(NSString *)text
                  mode:(enum sc_relay_v4_mode)mode tooltip:(NSString *)tooltip {
    NSButton *button = [NSButton buttonWithTitle:@"" target:self action:@selector(performAction:)];
    button.tag = tag; button.bordered = NO; button.font = [NSFont systemFontOfSize:12];
    button.image = image ?: [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:text];
    [self v4Apply:mode text:text to:button];
    button.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    button.accessibilityLabel = text; button.toolTip = tooltip.length ? tooltip : text;
    return button;
}
- (void)rebuildV4 {
    NSView *content = self.native.contentView;
    const struct sc_relay_v4_look look = self.chrome.v4;
    const BOOL live = [self canControl] && !self.disconnected && [self.payload[@"state"] isEqualToString:@"live"];
    const BOOL covering = [self.payload[@"covering"] boolValue];
    self.v4Title = [NSMutableDictionary dictionary]; self.v4Tools = [NSMutableDictionary dictionary]; self.v4Nav = [NSMutableDictionary dictionary];
    NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, SC_RELAY_MIRROR_MIN_WIDTH, SC_RELAY_MIRROR_TOOLBAR_HEIGHT)];
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_TITLE]; ++i) {
        const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_TITLE][i];
        NSButton *button;
        if (e.item == SC_RELAY_V4_NAME) {
            button = [self v4Button:0 symbol:@"iphone" image:nil text:[self v4NameText] mode:e.mode tooltip:self.native.title];
            button.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
            button.action = nil;
        } else if (e.item == SC_RELAY_V4_LINK) {
            button = [self v4Button:0 symbol:[self v4LinkSymbol] image:nil text:[self v4LinkText] mode:e.mode tooltip:[self v4LinkHelp]];
            button.accessibilityLabel = [self v4LinkHelp];
            button.action = @selector(showLinkMenu:);
            button.contentTintColor = [self v4LinkTint];
        } else {
            NSString *suffix = [self v4CustomLabel:SC_RELAY_V4_TITLE item:SC_RELAY_V4_FPS];
            NSString *text = self.v4FrameRateText ?: [@"--" stringByAppendingString:suffix.length ? suffix : @"fps"];
            button = [self v4Button:0 symbol:@"speedometer" image:nil text:text mode:e.mode tooltip:[self v4Label:SC_RELAY_V4_TITLE item:SC_RELAY_V4_FPS]];
            button.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
            button.action = nil;
        }
        button.hidden = !e.shown;
        self.v4Title[@(e.item)] = button; [container addSubview:button];
    }
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_TOOLS]; ++i) {
        const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_TOOLS][i];
        NSInteger tag = RelayMore; NSString *symbol = @"ellipsis", *shortcut = @"⌥⌘0"; NSImage *image = nil; BOOL enabled = YES;
        switch (e.item) {
            case SC_RELAY_V4_COVER: tag = RelayCover; symbol = @"lock.shield"; shortcut = @"⌥⌘4"; enabled = [self.payload[@"canCover"] boolValue]; break;
            case SC_RELAY_V4_ROTATE: tag = RelayRotate; symbol = @"rotate.right"; shortcut = @"⌥⌘3"; enabled = [self canRotate:live]; break;
            case SC_RELAY_V4_SHOT: tag = RelayScreenshot; symbol = @"camera.viewfinder"; shortcut = @"⌥⌘7"; enabled = [self hasShownFrame]; break;
            case SC_RELAY_V4_DRAWER: tag = RelayDrawer; symbol = @"sidebar.right"; shortcut = @"⌥⌘5"; break;
            default: image = relay_more_image([self v4Label:SC_RELAY_V4_TOOLS item:SC_RELAY_V4_MORE]); break;
        }
        NSString *text = [self v4Label:SC_RELAY_V4_TOOLS item:e.item];
        NSButton *button = [self v4Button:tag symbol:symbol image:image text:text mode:e.mode
            tooltip:[NSString stringWithFormat:@"%@ (%@)", text, shortcut]];
        button.enabled = enabled;
        if (e.item == SC_RELAY_V4_COVER) {
            [button setButtonType:NSButtonTypeToggle];
            button.state = covering ? NSControlStateValueOn : NSControlStateValueOff;
            button.accessibilityValue = @(covering);
            NSString *status = [self label:@"coverStatus"];
            button.accessibilityLabel = [self v4CustomLabel:SC_RELAY_V4_TOOLS item:e.item].length
                ? [NSString stringWithFormat:@"%@, %@", text, status] : status;
            button.contentTintColor = covering ? NSColor.controlAccentColor : NSColor.labelColor;
            if (self.coverProblem.length) {
                button.toolTip = [self.coverProblem stringByAppendingString:@" (⌥⌘4)"];
                button.contentTintColor = NSColor.systemOrangeColor;
            }
        }
        button.hidden = !e.shown;
        self.buttons[@(tag)] = button; self.v4Tools[@(e.item)] = button; [container addSubview:button];
    }
    if (content) {
        RelayOverlayView *strip = [[RelayOverlayView alloc] initWithFrame:NSMakeRect(0, 0, content.bounds.size.width, SC_RELAY_V4_STRIP)];
        strip.material = NSVisualEffectMaterialTitlebar; strip.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        strip.state = NSVisualEffectStateActive; strip.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
        NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(0, SC_RELAY_V4_STRIP - 1, content.bounds.size.width, 1)];
        line.boxType = NSBoxSeparator; line.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
        [strip addSubview:line];
        for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_NAV]; ++i) {
            const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_NAV][i];
            NSInteger tag = e.item == SC_RELAY_V4_BACK ? RelayBack : e.item == SC_RELAY_V4_HOME ? RelayHome : RelayRecents;
            NSString *symbol = e.item == SC_RELAY_V4_BACK ? @"arrowtriangle.backward" : e.item == SC_RELAY_V4_HOME ? @"circle" : @"square";
            NSString *shortcut = e.item == SC_RELAY_V4_BACK ? @"Esc" : e.item == SC_RELAY_V4_HOME ? @"⌥⌘1" : @"⌥⌘2";
            NSString *text = [self v4Label:SC_RELAY_V4_NAV item:e.item];
            NSButton *button = [self v4Button:tag symbol:symbol image:nil text:text mode:e.mode
                tooltip:[NSString stringWithFormat:@"%@ (%@)", text, shortcut]];
            button.enabled = live; button.hidden = !e.shown;
            self.buttons[@(tag)] = button; self.v4Nav[@(e.item)] = button; [strip addSubview:button];
        }
        NSTextField *hint = [NSTextField labelWithString:@"⌘K"];
        hint.font = [NSFont systemFontOfSize:10]; hint.textColor = NSColor.secondaryLabelColor; hint.alignment = NSTextAlignmentCenter;
        hint.wantsLayer = YES; hint.layer.cornerRadius = 5; hint.layer.borderWidth = 1;
        hint.layer.borderColor = NSColor.separatorColor.CGColor;
        hint.toolTip = [self v4Text:@"v4.hintHelp" fallback:@"모든 명령 (⌘K)"];
        hint.accessibilityLabel = hint.toolTip;
        [strip addSubview:hint]; self.v4Hint = hint;
        [content addSubview:strip positioned:NSWindowAbove relativeTo:nil];
        self.v4Strip = strip;
    }
    self.controlsWidth = 0; self.deviceLabel = nil;
    self.view = container;
    [self layoutTitle];
    [self buildMenus];
}
- (NSSize)orientedMinimum {
    return self.chromeLandscape ? NSMakeSize(SC_RELAY_MIRROR_MIN_HEIGHT, SC_RELAY_MIRROR_MIN_WIDTH)
                                : NSMakeSize(SC_RELAY_MIRROR_MIN_WIDTH, SC_RELAY_MIRROR_MIN_HEIGHT);
}
- (void)fitWindowToMinimum {
    NSWindow *window = self.native;
    if (!window || self.fittingWindow || window.isMiniaturized || (window.styleMask & NSWindowStyleMaskFullScreen)) return;
    NSRect frame = window.frame;
    const NSSize least = window.minSize;
    if (frame.size.width >= least.width && frame.size.height >= least.height) return;
    struct sc_screen *screen = self.relayScreen;
    if (screen && screen->window && screen->content_size.width && screen->content_size.height
            && sc_relay_window_fit_content(screen->window, screen->content_size.width, screen->content_size.height)) return;
    const CGFloat top = NSMaxY(frame);
    frame.size.width = MAX(frame.size.width, least.width);
    frame.size.height = MAX(frame.size.height, least.height);
    frame.origin.y = top - frame.size.height;
    [window setFrame:frame display:YES animate:NO];
}
- (void)layoutV4:(CGFloat)leading {
    const struct sc_relay_v4_look look = self.chrome.v4;
    NSWindow *window = self.native;
    const CGFloat h = SC_RELAY_MIRROR_TOOLBAR_HEIGHT, control = SC_RELAY_MIRROR_CONTROL_POINTS, symbol = 20;
    NSFont *font = [NSFont systemFontOfSize:12];
    NSButton *name = self.v4Title[@(SC_RELAY_V4_NAME)], *link = self.v4Title[@(SC_RELAY_V4_LINK)], *fps = self.v4Title[@(SC_RELAY_V4_FPS)];
    const struct sc_relay_v4_entry *nameEntry = sc_relay_v4_entry_of(&look, SC_RELAY_V4_TITLE, SC_RELAY_V4_NAME);
    const struct sc_relay_v4_entry *linkEntry = sc_relay_v4_entry_of(&look, SC_RELAY_V4_TITLE, SC_RELAY_V4_LINK);
    const struct sc_relay_v4_entry *fpsEntry = sc_relay_v4_entry_of(&look, SC_RELAY_V4_TITLE, SC_RELAY_V4_FPS);
    NSString *nameText = [self v4NameText];
    if (![name.toolTip isEqualToString:window.title]) { name.toolTip = window.title; name.accessibilityLabel = nameText; }
    if (nameEntry->mode != SC_RELAY_V4_ICON && ![name.title isEqualToString:nameText]) name.title = nameText;
    float nameWidth = nameEntry->shown ? sc_relay_v4_button_width(symbol, nameEntry->mode,
        (float) [self v4TextWidth:nameText font:[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]]) : 0;
    const BOOL hasLink = [self linkInfo] != nil;
    NSString *linkText = [self v4LinkText];
    float linkFull = sc_relay_v4_button_width(symbol, linkEntry->mode, (float) [self v4TextWidth:linkText font:font]);
    NSString *fpsSuffix = [self v4CustomLabel:SC_RELAY_V4_TITLE item:SC_RELAY_V4_FPS];
    NSString *fpsSample = [@"000" stringByAppendingString:fpsSuffix.length ? fpsSuffix : @"fps"];
    float fpsWidth = sc_relay_v4_button_width(symbol, fpsEntry->mode, (float) [self v4TextWidth:fpsSample font:fps.font]);
    float tool[SC_RELAY_V4_MAX_ITEMS] = {0};
    const float box = sc_relay_v4_tool_box(look.top);
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_TOOLS]; ++i) {
        const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_TOOLS][i];
        tool[e.item] = sc_relay_v4_button_width(box, e.mode, (float) [self v4TextWidth:[self v4Label:SC_RELAY_V4_TOOLS item:e.item] font:font]);
    }
    struct sc_relay_v4_look fitted = look;
    if (!hasLink) sc_relay_v4_set_shown(&fitted, SC_RELAY_V4_TITLE, SC_RELAY_V4_LINK, false);
    const NSSize least = [self orientedMinimum];
    CGFloat minimum = MAX(least.width, leading + SC_RELAY_V4_SPACER + sc_relay_v4_title_minimum(&fitted, symbol, tool));
    window.minSize = NSMakeSize(minimum, least.height);
    [self fitWindowToMinimum];
    const CGFloat available = MAX(0, window.frame.size.width - leading - SC_RELAY_V4_SPACER);
    struct sc_relay_v4_title_fit fit = sc_relay_v4_fit_title(&fitted, (float) available, nameWidth, linkFull, symbol, fpsWidth, tool);
    CGFloat x = 0;
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_TITLE]; ++i) {
        const struct sc_relay_v4_entry e = fitted.bars[SC_RELAY_V4_TITLE][i];
        NSButton *button = self.v4Title[@(e.item)];
        CGFloat width = 0; BOOL show = NO;
        if (e.item == SC_RELAY_V4_NAME) { width = fit.name; show = e.shown && width > 0; }
        else if (e.item == SC_RELAY_V4_LINK) {
            show = fit.link;
            [self v4Apply:fit.link_mode text:linkText to:link];
            link.toolTip = [self v4LinkHelp]; link.accessibilityLabel = [self v4LinkHelp];
            width = fit.link_mode == SC_RELAY_V4_ICON ? symbol : linkFull;
        } else { show = fit.fps; width = fpsWidth; }
        if (button.hidden == show) button.hidden = !show;
        if (show) { button.frame = NSMakeRect(x, (h - control) / 2, width, control); x += width + SC_RELAY_V4_GAP; }
    }
    [self.collapsedTags removeAllObjects];
    CGFloat right = available;
    for (int i = sc_relay_v4_counts[SC_RELAY_V4_TOOLS] - 1; i >= 0; --i) {
        const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_TOOLS][i];
        NSButton *button = self.v4Tools[@(e.item)];
        const BOOL show = e.shown && fit.tool_in_bar[e.item];
        if (button.hidden == show) button.hidden = !show;
        if (e.shown && !show) [self.collapsedTags insertObject:@(button.tag) atIndex:0];
        if (show) {
            const CGFloat width = fit.tool_icon_width > 0 ? fit.tool_icon_width : tool[e.item];
            const enum sc_relay_v4_mode mode = fit.tool_icon_width > 0 ? SC_RELAY_V4_ICON : e.mode;
            if ((mode == SC_RELAY_V4_ICON) != (button.imagePosition == NSImageOnly))
                [self v4Apply:mode text:[self v4Label:SC_RELAY_V4_TOOLS item:e.item] to:button];
            right -= width;
            button.frame = NSMakeRect(right, (h - control) / 2, width, control);
            right -= 2;
        }
    }
    self.view.frame = NSMakeRect(0, 0, available, h);
    [self layoutV4Strip];
}
- (void)layoutV4Strip {
    NSView *strip = self.v4Strip, *content = self.native.contentView;
    if (!strip || !content) return;
    const struct sc_relay_v4_look look = self.chrome.v4;
    NSRect bounds = NSMakeRect(0, 0, content.bounds.size.width, SC_RELAY_V4_STRIP);
    if (!NSEqualRects(strip.frame, bounds)) strip.frame = bounds;
    NSFont *font = [NSFont systemFontOfSize:12];
    float text[3] = {0};
    for (int i = 0; i < 3; ++i) text[i] = (float) [self v4TextWidth:[self v4Label:SC_RELAY_V4_NAV item:i] font:font];
    const CGFloat hintWidth = [self v4TextWidth:@"⌘K" font:self.v4Hint.font] + 10;
    struct sc_relay_v4_strip_fit fit = sc_relay_v4_fit_strip(&look, (float) bounds.size.width, text, (float) hintWidth);
    const float slot = sc_relay_v4_nav_slot(fit.width);
    CGFloat total = sc_relay_v4_nav_need(&look, fit.width, fit.icons_only, text);
    CGFloat x = floor((bounds.size.width - total) / 2);
    const CGFloat control = SC_RELAY_MIRROR_CONTROL_POINTS;
    for (int i = 0; i < sc_relay_v4_counts[SC_RELAY_V4_NAV]; ++i) {
        const struct sc_relay_v4_entry e = look.bars[SC_RELAY_V4_NAV][i];
        NSButton *button = self.v4Nav[@(e.item)];
        if (!e.shown) { button.hidden = YES; continue; }
        const enum sc_relay_v4_mode mode = fit.icons_only ? SC_RELAY_V4_ICON : e.mode;
        [self v4Apply:mode text:[self v4Label:SC_RELAY_V4_NAV item:e.item] to:button];
        const CGFloat width = sc_relay_v4_button_width(slot, mode, text[e.item]);
        button.hidden = NO;
        button.frame = NSMakeRect(x, (SC_RELAY_V4_STRIP - control) / 2, width, control);
        x += width + SC_RELAY_V4_GAP;
    }
    self.v4Hint.hidden = !fit.hint;
    self.v4Hint.frame = NSMakeRect(bounds.size.width - SC_RELAY_V4_SPACER - hintWidth, (SC_RELAY_V4_STRIP - 16) / 2, hintWidth, 16);
}
- (void)trackMenu:(NSMenu *)menu from:(NSView *)anchor at:(NSPoint)point {
    if (!menu || !anchor || self.menuFrameTimer || self.menuTracking) return;
    [self beginMenuTracking:menu];
    @try { [menu popUpMenuPositioningItem:nil atLocation:point inView:anchor]; }
    @finally { [self stopMenuFrameTimer]; [self menuTrackingEnded]; }
}
- (void)showLinkMenu:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""]; menu.autoenablesItems = NO;
    id lines = [self linkInfo][@"info"];
    if ([lines isKindOfClass:NSArray.class]) for (id line in lines) if ([line isKindOfClass:NSString.class]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:line action:nil keyEquivalent:@""]; item.enabled = NO; [menu addItem:item];
    }
    NSMutableArray *actions = [NSMutableArray array];
    if ([self linkValue:@"action"].length) [actions addObject:@[[self linkValue:@"action"], [self linkValue:@"actionLabel"]]];
    if ([[self linkValue:@"state"] isEqualToString:@"connected"] && [self linkValue:@"disconnectLabel"].length)
        [actions addObject:@[@"disconnect", [self linkValue:@"disconnectLabel"]]];
    if (actions.count && menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *pair in actions) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[1] action:@selector(linkAction:) keyEquivalent:@""];
        item.target = self; item.representedObject = pair[0]; item.enabled = YES; [menu addItem:item];
    }
    if (!menu.numberOfItems) return;
    [self trackMenu:menu from:sender at:NSMakePoint(0, NSHeight(sender.bounds) + 4)];
}
- (void)linkAction:(id)sender {
    NSString *action = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : [sender identifier];
    if (![action isKindOfClass:NSString.class]
            || ![@[@"connect", @"reconnect", @"retry", @"disconnect", @"lift"] containsObject:action]) return;
    relay_receipt([@"link " stringByAppendingString:action]);
}
- (void)buildLinkOverlay:(BOOL)banner {
    NSView *content = self.native.contentView;
    if (!content) return;
    NSString *action = [self linkValue:@"action"], *title = [self linkValue:@"actionLabel"];
    BOOL hasButton = action.length && title.length;
    RelayOverlayView *overlay = [[RelayOverlayView alloc] init];
    overlay.material = NSVisualEffectMaterialHUDWindow; overlay.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    overlay.state = NSVisualEffectStateActive; overlay.translatesAutoresizingMaskIntoConstraints = NO;
    overlay.passesClicks = banner && !hasButton;
    [self insertOverlay:overlay into:content covering:!banner]; self.overlay = overlay;
    NSStackView *stack = [[NSStackView alloc] init]; stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeCenterX; stack.spacing = SC_RELAY_MIRROR_SPACING_CONTENT / 2;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [overlay addSubview:stack];
    if (banner) {
        [NSLayoutConstraint activateConstraints:@[[overlay.topAnchor constraintEqualToAnchor:
                self.unlockOverlay ? self.unlockOverlay.bottomAnchor : content.topAnchor constant:SC_RELAY_MIRROR_OVERLAY_MARGIN],
            [overlay.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [overlay.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-2 * SC_RELAY_MIRROR_OVERLAY_MARGIN],
            [stack.centerXAnchor constraintEqualToAnchor:overlay.centerXAnchor],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:overlay.leadingAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:overlay.trailingAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT],
            [stack.topAnchor constraintEqualToAnchor:overlay.topAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
            [stack.bottomAnchor constraintEqualToAnchor:overlay.bottomAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT]]];
        overlay.wantsLayer = YES; overlay.layer.cornerRadius = SC_RELAY_MIRROR_OVERLAY_RADIUS;
    } else {
        [NSLayoutConstraint activateConstraints:@[[overlay.topAnchor constraintEqualToAnchor:content.topAnchor],
            [overlay.bottomAnchor constraintEqualToAnchor:self.v4Strip ? self.v4Strip.topAnchor : content.bottomAnchor],
            [overlay.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [overlay.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [stack.centerXAnchor constraintEqualToAnchor:overlay.centerXAnchor],
            [stack.centerYAnchor constraintEqualToAnchor:overlay.centerYAnchor],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:overlay.leadingAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:overlay.trailingAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT]]];
    }
    [self addText:[self linkValue:@"title"] style:banner ? NSFontTextStyleBody : NSFontTextStyleHeadline to:stack];
    [self addText:[self linkValue:@"detail"] style:NSFontTextStyleCaption1 to:stack];
    [self addText:self.localNotice style:NSFontTextStyleCaption1 to:stack];
    if (banner && ![[self payloadNotice] isEqualToString:self.dismissedNotice])
        [self addText:[self payloadNotice] style:NSFontTextStyleCaption1 to:stack];
    if (hasButton) {
        NSButton *button = [NSButton buttonWithTitle:title target:self action:@selector(linkAction:)];
        button.identifier = action; button.bezelStyle = NSBezelStyleRounded;
        button.controlSize = banner ? NSControlSizeRegular : NSControlSizeLarge;
        [stack addArrangedSubview:button];
    }
}

- (void)saveV4Look:(struct sc_relay_v4_look)look labels:(NSDictionary *)labels {
    char text[512]; sc_relay_v4_format(&look, text, sizeof text);
    struct sc_relay_chrome next = self.chrome; next.v4 = look; self.chrome = next;
    self.v4Labels = labels ?: @{};
    [[self chromeDefaults] setObject:self.v4Labels forKey:RelayV4LabelsKey];
    [self saveChromeKey:RelayV4LookKey value:@(text)];
    [self refreshToolbarPlacement];
    if (self.v4Settings) [self refreshV4Settings];
}
- (void)addV4MenuItems {
    NSMenu *menu = self.overflowMenu;
    const struct sc_relay_v4_look look = self.chrome.v4;
    [menu addItem:NSMenuItem.separatorItem];
    NSString *group = [self v4Text:@"v4.titleGroup" fallback:@"제목 줄에 보일 것"];
    NSMenuItem *header;
    if (@available(macOS 14.0, *)) header = [NSMenuItem sectionHeaderWithTitle:group];
    else { header = [[NSMenuItem alloc] initWithTitle:group action:nil keyEquivalent:@""]; header.enabled = NO; }
    [menu addItem:header];
    for (int item = 0; item < sc_relay_v4_counts[SC_RELAY_V4_TITLE]; ++item) {
        NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:[self v4Label:SC_RELAY_V4_TITLE item:item] action:@selector(v4ToggleTitle:) keyEquivalent:@""];
        toggle.target = self; toggle.tag = item; toggle.enabled = YES;
        toggle.state = sc_relay_v4_shown(&look, SC_RELAY_V4_TITLE, item) ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:toggle];
    }
    NSMenuItem *modes = [[NSMenuItem alloc] initWithTitle:[self v4Text:@"v4.titleModes" fallback:@"제목 줄 표시 방식"] action:nil keyEquivalent:@""];
    modes.submenu = [[NSMenu alloc] initWithTitle:modes.title];
    for (int item = 0; item < sc_relay_v4_counts[SC_RELAY_V4_TITLE]; ++item) {
        NSMenuItem *element = [[NSMenuItem alloc] initWithTitle:[self v4Label:SC_RELAY_V4_TITLE item:item] action:nil keyEquivalent:@""];
        element.submenu = [[NSMenu alloc] initWithTitle:element.title];
        for (int mode = 0; mode < 3; ++mode) {
            NSMenuItem *choice = [[NSMenuItem alloc] initWithTitle:[self v4ModeName:mode] action:@selector(v4SetTitleMode:) keyEquivalent:@""];
            choice.target = self; choice.tag = item * 10 + mode; choice.enabled = YES;
            choice.state = (int) sc_relay_v4_entry_of(&look, SC_RELAY_V4_TITLE, item)->mode == mode ? NSControlStateValueOn : NSControlStateValueOff;
            [element.submenu addItem:choice];
        }
        [modes.submenu addItem:element];
    }
    [menu addItem:modes];
    NSMenuItem *widths = [[NSMenuItem alloc] initWithTitle:[self v4Text:@"v4.widths" fallback:@"버튼 폭"] action:nil keyEquivalent:@""];
    widths.submenu = [[NSMenu alloc] initWithTitle:widths.title];
    for (int bar = 0; bar < 2; ++bar) {
        NSMenuItem *which = [[NSMenuItem alloc] initWithTitle:bar == 0 ? [self v4Text:@"v4.widthTop" fallback:@"위 막대"]
            : [self v4Text:@"v4.widthBottom" fallback:@"아래 줄"] action:nil keyEquivalent:@""];
        which.submenu = [[NSMenu alloc] initWithTitle:which.title];
        for (int width = 0; width < 3; ++width) {
            NSMenuItem *choice = [[NSMenuItem alloc] initWithTitle:[self v4WidthName:width] action:@selector(v4SetWidth:) keyEquivalent:@""];
            choice.target = self; choice.tag = bar * 10 + width; choice.enabled = YES;
            choice.state = (int) (bar == 0 ? look.top : look.bottom) == width ? NSControlStateValueOn : NSControlStateValueOff;
            [which.submenu addItem:choice];
        }
        [widths.submenu addItem:which];
    }
    [menu addItem:widths];
    NSMenuItem *hint = [[NSMenuItem alloc] initWithTitle:[self v4Text:@"v4.hint" fallback:@"⌘K 안내"] action:@selector(v4ToggleHint:) keyEquivalent:@""];
    hint.target = self; hint.enabled = YES; hint.state = look.hint ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:hint];
}
- (void)v4ToggleTitle:(NSMenuItem *)sender {
    struct sc_relay_v4_look look = self.chrome.v4; int item = (int) sender.tag;
    if (sc_relay_v4_set_shown(&look, SC_RELAY_V4_TITLE, item, !sc_relay_v4_shown(&look, SC_RELAY_V4_TITLE, item))) [self saveV4Look:look labels:self.v4Labels];
}
- (void)v4SetTitleMode:(NSMenuItem *)sender {
    struct sc_relay_v4_look look = self.chrome.v4;
    if (sc_relay_v4_set_mode(&look, SC_RELAY_V4_TITLE, (int) sender.tag / 10, (enum sc_relay_v4_mode) (sender.tag % 10))) [self saveV4Look:look labels:self.v4Labels];
}
- (void)v4SetWidth:(id)sender {
    struct sc_relay_v4_look look = self.chrome.v4;
    NSInteger tag = [sender tag];
    if ([sender isKindOfClass:NSPopUpButton.class]) tag = tag * 10 + [sender indexOfSelectedItem];
    enum sc_relay_v4_width width = (enum sc_relay_v4_width) (tag % 10);
    if (tag / 10 == 0) look.top = width; else look.bottom = width;
    [self saveV4Look:look labels:self.v4Labels];
}
- (void)v4ToggleHint:(id)sender {
    (void) sender;
    struct sc_relay_v4_look look = self.chrome.v4; look.hint = !look.hint;
    [self saveV4Look:look labels:self.v4Labels];
}
- (void)showV4Settings {
    if (self.v4Settings) return;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 600) styleMask:NSWindowStyleMaskTitled
        backing:NSBackingStoreBuffered defer:NO];
    panel.title = [self v4Text:@"v4.customize" fallback:@"막대 꾸미기"]; self.v4Settings = panel;
    [self rebuildV4Settings]; [self.native beginSheet:panel completionHandler:nil];
}
- (void)closeV4Settings:(id)sender {
    (void) sender;
    [self.v4Settings makeFirstResponder:nil];
    [self.native endSheet:self.v4Settings]; [self.v4Settings orderOut:nil]; self.v4Settings = nil;
}
- (void)v4SheetEdit:(NSControl *)sender {
    struct sc_relay_v4_look look = self.chrome.v4;
    const int bar = (int) sender.tag / 100, item = (int) sender.tag % 100;
    NSMutableDictionary *labels = [self.v4Labels ?: @{} mutableCopy];
    NSString *kind = sender.identifier;
    BOOL changed = NO;
    if ([kind isEqualToString:@"shown"]) changed = sc_relay_v4_set_shown(&look, bar, item, ((NSButton *) sender).state == NSControlStateValueOn);
    else if ([kind isEqualToString:@"mode"]) changed = sc_relay_v4_set_mode(&look, bar, item, (enum sc_relay_v4_mode) ((NSPopUpButton *) sender).indexOfSelectedItem);
    else if ([kind isEqualToString:@"up"]) changed = sc_relay_v4_move(&look, bar, item, -1);
    else if ([kind isEqualToString:@"down"]) changed = sc_relay_v4_move(&look, bar, item, 1);
    else if ([kind isEqualToString:@"name"]) {
        NSString *text = [sender.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *key = [self v4LabelKey:bar item:item];
        if (text.length > 40) {
            NSUInteger end = 0;
            for (int n = 0; n < 40 && end < text.length; ++n)
                end = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:end]);
            text = [text substringToIndex:end];
        }
        if (![sender.stringValue isEqualToString:text]) sender.stringValue = text;
        changed = ![text isEqualToString:[self v4CustomLabel:bar item:item]];
        if (text.length) labels[key] = text; else [labels removeObjectForKey:key];
    }
    if (changed) [self saveV4Look:look labels:labels];
}
- (void)v4SheetReset:(id)sender {
    (void) sender;
    struct sc_relay_v4_look look; sc_relay_v4_default(&look);
    [self.v4Settings endEditingFor:nil];
    [self saveV4Look:look labels:@{}];
}
- (void)rebuildV4Settings {
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 600)];
    self.v4Settings.contentView = content;
    NSStackView *stack = [[NSStackView alloc] init]; stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading; stack.spacing = 6; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20]]];
    for (int bar = 0; bar < 2; ++bar) {
        NSStackView *row = [[NSStackView alloc] init]; row.spacing = 8;
        NSTextField *title = [NSTextField labelWithString:bar == 0 ? [self v4Text:@"v4.widthTopTitle" fallback:@"위 막대 버튼 폭"]
            : [self v4Text:@"v4.widthBottomTitle" fallback:@"아래 줄 버튼 폭"]];
        [title.widthAnchor constraintEqualToConstant:150].active = YES;
        NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        for (int width = 0; width < 3; ++width) [popup addItemWithTitle:[self v4WidthName:width]];
        popup.tag = bar; popup.target = self; popup.action = @selector(v4SetWidth:); popup.accessibilityLabel = title.stringValue;
        [row addArrangedSubview:title]; [row addArrangedSubview:popup]; [stack addArrangedSubview:row];
    }
    NSButton *hint = [NSButton checkboxWithTitle:[self v4Text:@"v4.hint" fallback:@"⌘K 안내"] target:self action:@selector(v4ToggleHint:)];
    [stack addArrangedSubview:hint];
    NSArray *sections = @[[self v4Text:@"v4.bar.title" fallback:@"제목 줄에 보일 것"], [self v4Text:@"v4.bar.tools" fallback:@"위 도구"],
        [self v4Text:@"v4.bar.nav" fallback:@"아래 폰 버튼"]];
    for (int bar = 0; bar < SC_RELAY_V4_BAR_COUNT; ++bar) {
        NSTextField *section = [NSTextField labelWithString:sections[bar]];
        section.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize]; [stack addArrangedSubview:section];
        for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) {
            const int item = self.chrome.v4.bars[bar][i].item;
            NSString *name = [self v4DefaultLabel:bar item:item];
            NSStackView *row = [[NSStackView alloc] init]; row.spacing = 6; row.identifier = [self v4LabelKey:bar item:item];
            NSButton *shown = [NSButton checkboxWithTitle:name target:self action:@selector(v4SheetEdit:)];
            shown.identifier = @"shown"; shown.tag = bar * 100 + item; shown.enabled = !sc_relay_v4_required(bar, item);
            [shown.widthAnchor constraintEqualToConstant:120].active = YES;
            NSPopUpButton *mode = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
            for (int m = 0; m < 3; ++m) [mode addItemWithTitle:[self v4ModeName:m]];
            mode.identifier = @"mode"; mode.tag = shown.tag; mode.target = self;
            mode.action = @selector(v4SheetEdit:); mode.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, [self v4Text:@"v4.mode" fallback:@"표시 방식"]];
            NSTextField *rename = [NSTextField textFieldWithString:@""];
            rename.placeholderString = bar == SC_RELAY_V4_TITLE && item == SC_RELAY_V4_NAME ? (self.native.title ?: name) : name;
            rename.identifier = @"name"; rename.tag = shown.tag; rename.target = self; rename.action = @selector(v4SheetEdit:);
            rename.cell.sendsActionOnEndEditing = YES;
            rename.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, [self v4Text:@"v4.rename" fallback:@"이름 바꾸기"]];
            [rename.widthAnchor constraintEqualToConstant:140].active = YES;
            NSButton *up = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.up" accessibilityDescription:nil] target:self action:@selector(v4SheetEdit:)];
            up.identifier = @"up"; up.tag = shown.tag;
            up.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, [self label:@"toolbarEarlier"]];
            NSButton *down = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil] target:self action:@selector(v4SheetEdit:)];
            down.identifier = @"down"; down.tag = shown.tag;
            down.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, [self label:@"toolbarLater"]];
            for (NSView *view in @[shown, mode, rename, up, down]) [row addArrangedSubview:view];
            [stack addArrangedSubview:row];
        }
    }
    NSStackView *footer = [[NSStackView alloc] init]; footer.spacing = 12;
    [footer addArrangedSubview:[NSButton buttonWithTitle:[self label:@"toolbarReset"] target:self action:@selector(v4SheetReset:)]];
    NSButton *done = [NSButton buttonWithTitle:[self label:@"done"] target:self action:@selector(closeV4Settings:)];
    done.keyEquivalent = @"\r"; [footer addArrangedSubview:done]; [stack addArrangedSubview:footer];
    NSSize fit = stack.fittingSize;
    [self.v4Settings setContentSize:NSMakeSize(MAX(560, fit.width + 40), fit.height + 40)];
    [self refreshV4Settings];
}
- (void)refreshV4Settings {
    const struct sc_relay_v4_look look = self.chrome.v4;
    NSStackView *stack = self.v4Settings.contentView.subviews.firstObject;
    [((NSPopUpButton *)((NSStackView *)stack.arrangedSubviews[0]).arrangedSubviews[1]) selectItemAtIndex:look.top];
    [((NSPopUpButton *)((NSStackView *)stack.arrangedSubviews[1]).arrangedSubviews[1]) selectItemAtIndex:look.bottom];
    ((NSButton *)stack.arrangedSubviews[2]).state = look.hint ? NSControlStateValueOn : NSControlStateValueOff;
    NSInteger at = 3;
    for (int bar = 0; bar < SC_RELAY_V4_BAR_COUNT; ++bar) {
        ++at;
        for (int i = 0; i < sc_relay_v4_counts[bar]; ++i) {
            const struct sc_relay_v4_entry e = look.bars[bar][i];
            NSString *key = [self v4LabelKey:bar item:e.item];
            NSUInteger found = [stack.arrangedSubviews indexOfObjectPassingTest:^BOOL(NSView *view, NSUInteger index, BOOL *stop) {
                (void)index; (void)stop; return [view.identifier isEqualToString:key];
            }];
            NSStackView *row = stack.arrangedSubviews[found];
            [stack insertArrangedSubview:row atIndex:at++];
            NSButton *shown = row.arrangedSubviews[0], *up = row.arrangedSubviews[3], *down = row.arrangedSubviews[4];
            NSPopUpButton *mode = row.arrangedSubviews[1];
            NSTextField *rename = row.arrangedSubviews[2];
            shown.state = e.shown ? NSControlStateValueOn : NSControlStateValueOff;
            [mode selectItemAtIndex:e.mode];
            if (!rename.currentEditor) rename.stringValue = [self v4CustomLabel:bar item:e.item];
            up.enabled = i > 0; down.enabled = i + 1 < sc_relay_v4_counts[bar];
        }
    }
    [self.v4Settings layoutIfNeeded]; [self.v4Settings recalculateKeyViewLoop];
}
- (void)layoutTitle {
    if (!self.native || (!self.deviceLabel && self.chrome.style != SC_RELAY_STYLE_V4)) return;
    self.native.titleVisibility = NSWindowTitleHidden;
    if (self.chrome.style == SC_RELAY_STYLE_V4) {
        if (self.v4Title) [self layoutV4:[self titleLeading]];
        [self syncChromeGeometry];
        return;
    }
    if (self.chromeBar && [self barPlace] == SC_RELAY_PLACE_FLOAT && self.chromeBar.superview == self.native.contentView) [self placeFloatBar];
    self.deviceLabel.stringValue = self.native.title ?: @"";
    self.deviceLabel.toolTip = self.native.title;
    self.deviceLabel.accessibilityLabel = self.native.title;
    CGFloat leading = 3 * SC_RELAY_MIRROR_TOOLBAR_HEIGHT;
    for (NSNumber *kind in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)]) {
        NSButton *button = [self.native standardWindowButton:kind.unsignedIntegerValue];
        if (button && !button.hidden) leading = MAX(leading,
            NSMaxX([button convertRect:button.bounds toView:nil]) + SC_RELAY_MIRROR_SPACING_CONTENT);
    }
    [self fitToolbar:leading];
    const CGFloat required = 2 * SC_RELAY_MIRROR_CONTROL_POINTS + SC_RELAY_MIRROR_SPACING_TIGHT;
    BOOL bottom = ![self barInTitlebar];
    CGFloat titleControls = bottom ? 0 : self.controlsWidth;
    CGFloat minimum = bottom ? MAX(SC_RELAY_MIRROR_MIN_WIDTH, MIN(self.controlsWidth, required) + 2 * SC_RELAY_MIRROR_SPACING_CONTENT)
        : relay_titlebar_minimum_width(MIN(self.controlsWidth, required), leading);
    const NSSize least = [self orientedMinimum];
    minimum = MAX(minimum, least.width);
    self.native.minSize = NSMakeSize(minimum, least.height);
    [self fitWindowToMinimum];
    CGFloat labelWidth = relay_titlebar_label_width(self.native.frame.size.width, titleControls, leading);
    self.view.frame = NSMakeRect(0, 0, titleControls + SC_RELAY_MIRROR_SPACING_CONTENT + labelWidth,
        SC_RELAY_MIRROR_TOOLBAR_HEIGHT);
    [self syncChromeGeometry];
}
- (void)rebuildControls {
    RelayHoverView *old = self.chromeBar;
    if (old.dragging) { old.dragging = NO; if (old.onDragEnd) old.onDragEnd(); }
    old.onDragStart = nil; old.onDragEnd = nil;
    self.floatDragging = NO;
    [self.chromeBar removeFromSuperview]; self.chromeBar = nil;
    [self.edgeStrip removeFromSuperview]; self.edgeStrip = nil;
    [self.deviceFrame removeFromSuperview]; self.deviceFrame = nil;
    [self.v4Strip removeFromSuperview]; self.v4Strip = nil; self.v4Hint = nil;
    self.edgeToken++;
    self.buttons = [NSMutableDictionary dictionary];
    self.toolbarItemButtons = [NSMutableDictionary dictionary];
    self.collapsedTags = [NSMutableArray array];
    self.toolbarGroups = nil; self.toolbarGroupLengths = nil; self.toolbarRow = nil; self.edgeBarLength = nil;
    if (self.chrome.style == SC_RELAY_STYLE_V4) { [self rebuildV4]; return; }
    const int place = [self barPlace];
    const BOOL edgeStyle = self.chrome.style == SC_RELAY_STYLE_EDGE;
    const BOOL verticalBar = place == SC_RELAY_PLACE_LEFT || place == SC_RELAY_PLACE_RIGHT
        || (edgeStyle && (self.chrome.edge == SC_RELAY_PLACE_LEFT || self.chrome.edge == SC_RELAY_PLACE_RIGHT));
    BOOL live = [self canControl] && !self.disconnected && [self.payload[@"state"] isEqualToString:@"live"];
    BOOL covering = [self.payload[@"covering"] boolValue];
    struct sc_relay_toolbar_layout layout = [self toolbarLayout];
    NSStackView *groups[2];
    for (int side = 0; side < 2; ++side) {
        NSStackView *group = [[NSStackView alloc] init];
        group.orientation = verticalBar ? NSUserInterfaceLayoutOrientationVertical : NSUserInterfaceLayoutOrientationHorizontal;
        group.spacing = SC_RELAY_MIRROR_SPACING_TIGHT;
        group.translatesAutoresizingMaskIntoConstraints = NO; group.detachesHiddenViews = YES;
        [group setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:verticalBar ? NSLayoutConstraintOrientationVertical : NSLayoutConstraintOrientationHorizontal];
        for (int i = 0; i < SC_RELAY_ITEM_COUNT; ++i) {
            struct sc_relay_toolbar_entry entry = layout.entries[i];
            if (!entry.visible || entry.right != (side == 1)) continue;
            NSButton *button = nil;
            switch (entry.item) {
                case SC_RELAY_ITEM_BACK: button = [self button:RelayBack label:@"back" symbol:@"chevron.backward" shortcut:@"Esc"]; button.enabled = live; break;
                case SC_RELAY_ITEM_HOME: button = [self button:RelayHome label:@"home" symbol:@"house" shortcut:@"⌥⌘1"]; button.enabled = live; break;
                case SC_RELAY_ITEM_RECENTS: button = [self button:RelayRecents label:@"recents" symbol:@"square.on.square" shortcut:@"⌥⌘2"]; button.enabled = live; break;
                case SC_RELAY_ITEM_ROTATE: button = [self button:RelayRotate label:@"rotate" symbol:@"rotate.right" shortcut:@"⌥⌘3"]; button.enabled = [self canRotate:live]; break;
                case SC_RELAY_ITEM_COVER:
                    button = [self button:RelayCover label:covering ? @"uncover" : @"cover" symbol:@"lock.shield" shortcut:@"⌥⌘4"];
                    [button setButtonType:NSButtonTypeToggle];
                    button.state = covering ? NSControlStateValueOn : NSControlStateValueOff;
                    button.accessibilityValue = @(covering);
                    button.accessibilityLabel = [self label:@"coverStatus"];
                    button.toolTip = [[self label:@"coverStatus"] stringByAppendingString:@" (⌥⌘4)"];
                    button.contentTintColor = covering ? NSColor.controlAccentColor : NSColor.labelColor;
                    if (self.coverProblem.length) button.contentTintColor = NSColor.systemOrangeColor;
                    button.enabled = [self.payload[@"canCover"] boolValue];
                    break;
                case SC_RELAY_ITEM_MORE:
                    button = [self button:RelayMore label:@"more" symbol:@"ellipsis" shortcut:@"⌥⌘0"];
                    button.image = relay_more_image([self label:@"more"]) ?: button.image;
                    break;
                case SC_RELAY_ITEM_DRAWER: button = [self button:RelayDrawer label:@"drawer" symbol:@"sidebar.right" shortcut:@"⌥⌘5"]; break;
                case SC_RELAY_ITEM_WAKE_SLEEP:
                    button = [self button:RelayWakeSleep label:@"wakeSleep" symbol:@"power" shortcut:@""];
                    button.enabled = [self canControl] && !self.disconnected && ([self.payload[@"state"] isEqualToString:@"live"] || [self.payload[@"state"] isEqualToString:@"screenOff"]);
                    break;
                case SC_RELAY_ITEM_VOLUME_DOWN: button = [self button:RelayVolumeDown label:@"volumeDown" symbol:@"speaker.minus" shortcut:@"⌥⌘↓"]; button.enabled = live; break;
                case SC_RELAY_ITEM_VOLUME_UP: button = [self button:RelayVolumeUp label:@"volumeUp" symbol:@"speaker.plus" shortcut:@"⌥⌘↑"]; button.enabled = live; break;
                case SC_RELAY_ITEM_VOLUME_MUTE: button = [self button:RelayVolumeMute label:@"volumeMute" symbol:@"speaker.slash" shortcut:@""]; button.enabled = live; break;
                case SC_RELAY_ITEM_AUDIO: button = [self button:RelayAudio label:@"audio" symbol:@"speaker.wave.2" shortcut:@""]; break;
                case SC_RELAY_ITEM_ROTATION_GUARD: button = [self button:RelayRotationGuard label:@"rotationGuard" symbol:@"lock.rotation" shortcut:@""]; break;
            }
            if (!button) continue;
            for (NSString *command in [self hostCommandsForItem:entry.item]) {
                if (![self hostCommandAvailable:command]) {
                    button.enabled = NO;
                    NSString *note = [self hostCommandNote:command];
                    button.toolTip = [NSString stringWithFormat:@"%@: %@", [self toolbarLabel:entry.item], note];
                    button.accessibilityHelp = note;
                } else button.enabled = !self.disconnected;
            }
            self.toolbarItemButtons[@(entry.item)] = button;
            [group addArrangedSubview:button];
        }
        groups[side] = group;
    }
    NSStackView *leftGroup = groups[0], *rightGroup = groups[1];
    CGFloat leftWidth = leftGroup.arrangedSubviews.count ? (verticalBar ? leftGroup.fittingSize.height : leftGroup.fittingSize.width) : 0;
    CGFloat rightWidth = rightGroup.arrangedSubviews.count ? (verticalBar ? rightGroup.fittingSize.height : rightGroup.fittingSize.width) : 0;
    const CGFloat gap = leftWidth > 0 && rightWidth > 0 ? SC_RELAY_MIRROR_SPACING_CONTENT : 0;
    const BOOL horizontalEdgeBar = place == SC_RELAY_PLACE_TOP || place == SC_RELAY_PLACE_BOTTOM;
    self.controlsWidth = horizontalEdgeBar ? leftWidth + rightWidth + gap : 0;
    NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, self.controlsWidth, SC_RELAY_MIRROR_TOOLBAR_HEIGHT)];
    NSTextField *label = [NSTextField labelWithString:self.native.title ?: @""];
    label.font = [NSFont preferredFontForTextStyle:NSFontTextStyleCaption1 options:@{}];
    label.lineBreakMode = NSLineBreakByTruncatingTail; label.maximumNumberOfLines = 1;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [container addSubview:label];
    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [label.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
        [label.widthAnchor constraintGreaterThanOrEqualToConstant:0]]];
    NSView *content = self.native.contentView;
    BOOL phoneFrame = self.chrome.style == SC_RELAY_STYLE_DEVICE_FRAME;
    self.toolbarVertical = verticalBar;
    if (!phoneFrame) {
        NSLayoutConstraint *l = verticalBar ? [leftGroup.heightAnchor constraintEqualToConstant:leftWidth] : [leftGroup.widthAnchor constraintEqualToConstant:leftWidth];
        NSLayoutConstraint *r = verticalBar ? [rightGroup.heightAnchor constraintEqualToConstant:rightWidth] : [rightGroup.widthAnchor constraintEqualToConstant:rightWidth];
        [constraints addObject:l]; [constraints addObject:r];
        self.toolbarGroups = @[leftGroup, rightGroup]; self.toolbarGroupLengths = @[l, r];
    }
    if (phoneFrame) {
        [constraints addObjectsFromArray:@[[label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
            [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]]];
    } else if (place == SC_RELAY_PLACE_BOTTOM || place == SC_RELAY_PLACE_LEFT || place == SC_RELAY_PLACE_RIGHT) {
        RelayHoverView *bar = [[RelayHoverView alloc] init]; bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.material = NSVisualEffectMaterialTitlebar; bar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        bar.state = NSVisualEffectStateActive;
        [content addSubview:bar positioned:NSWindowAbove relativeTo:nil]; [bar addSubview:leftGroup]; [bar addSubview:rightGroup]; self.chromeBar = bar;
        const CGFloat edge = SC_RELAY_MIRROR_SPACING_CONTENT;
        if (place == SC_RELAY_PLACE_BOTTOM) {
            [constraints addObjectsFromArray:@[
                [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [bar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
                [bar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor], [bar.heightAnchor constraintEqualToConstant:SC_RELAY_BAR_THICKNESS],
                [leftGroup.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:edge],
                [rightGroup.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-edge],
                [leftGroup.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor], [rightGroup.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor]]];
        } else {
            [constraints addObjectsFromArray:@[
                place == SC_RELAY_PLACE_LEFT ? [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor]
                                             : [bar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
                [bar.topAnchor constraintEqualToAnchor:content.topAnchor], [bar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
                [bar.widthAnchor constraintEqualToConstant:SC_RELAY_BAR_THICKNESS],
                [leftGroup.topAnchor constraintEqualToAnchor:bar.topAnchor constant:edge / 2],
                [rightGroup.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-edge / 2],
                [leftGroup.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor], [rightGroup.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor]]];
        }
        [constraints addObjectsFromArray:@[[label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
            [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]]];
    } else if (place == SC_RELAY_PLACE_FLOAT || edgeStyle) {
        RelayHoverView *bar = [[RelayHoverView alloc] init];
        bar.material = NSVisualEffectMaterialMenu; bar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        bar.state = NSVisualEffectStateActive; bar.wantsLayer = YES; bar.layer.cornerRadius = SC_RELAY_MIRROR_OVERLAY_RADIUS; bar.layer.masksToBounds = YES;
        bar.accessibilityLabel = [self label:@"toolbarPosition"];
        NSStackView *row = [[NSStackView alloc] init];
        row.orientation = verticalBar ? NSUserInterfaceLayoutOrientationVertical : NSUserInterfaceLayoutOrientationHorizontal;
        self.toolbarRow = row;
        row.spacing = gap; row.translatesAutoresizingMaskIntoConstraints = NO;
        [row addArrangedSubview:leftGroup]; [row addArrangedSubview:rightGroup];
        [bar addSubview:row];
        const CGFloat pad = 8, thick = SC_RELAY_BAR_THICKNESS + 8, length = leftWidth + rightWidth + gap + 2 * pad;
        [constraints addObjectsFromArray:@[
            verticalBar ? [row.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor] : [row.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            verticalBar ? [row.topAnchor constraintEqualToAnchor:bar.topAnchor constant:pad] : [row.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:pad],
            [label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor], [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]]];
        [content addSubview:bar positioned:NSWindowAbove relativeTo:nil];
        self.chromeBar = bar;
        if (place == SC_RELAY_PLACE_FLOAT) {
            bar.frame = NSMakeRect(0, 0, length, thick); bar.draggable = YES;
            [self placeFloatBar];
            __weak RelayTitlebarController *weak = self;
            bar.onDragStart = ^{ weak.floatDragging = YES; };
            __weak RelayHoverView *dragged = bar;
            bar.onDragEnd = ^{
                RelayTitlebarController *owner = weak; RelayHoverView *source = dragged;
                if (!owner || !source || owner.chromeBar != source) return;
                NSRect f = source.frame, b = owner.native.contentView.bounds;
                struct sc_relay_chrome next = owner.chrome;
                struct sc_relay_rect dropped = {(float) f.origin.x, (float) f.origin.y, (float) f.size.width, (float) f.size.height};
                sc_relay_float_origin(dropped, (float) b.size.width, (float) b.size.height, &next.float_x, &next.float_y);
                owner.chrome = next;
                owner.floatDragging = NO;
                [owner saveChromeKey:@"RelayToolbarFloatOrigin" value:[NSString stringWithFormat:@"%g,%g", next.float_x, next.float_y]];
            };
        } else {
            bar.translatesAutoresizingMaskIntoConstraints = NO;
            const CGFloat away = 6;
            NSSize size = verticalBar ? NSMakeSize(thick, length) : NSMakeSize(length, thick);
            NSLayoutConstraint *w = [bar.widthAnchor constraintEqualToConstant:size.width], *h = [bar.heightAnchor constraintEqualToConstant:size.height];
            [constraints addObjectsFromArray:@[w, h]];
            self.edgeBarLength = verticalBar ? h : w;
            switch (self.chrome.edge) {
                case SC_RELAY_PLACE_TOP: [constraints addObjectsFromArray:@[[bar.centerXAnchor constraintEqualToAnchor:content.centerXAnchor], [bar.topAnchor constraintEqualToAnchor:content.topAnchor constant:away]]]; break;
                case SC_RELAY_PLACE_LEFT: [constraints addObjectsFromArray:@[[bar.centerYAnchor constraintEqualToAnchor:content.centerYAnchor], [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:away]]]; break;
                case SC_RELAY_PLACE_RIGHT: [constraints addObjectsFromArray:@[[bar.centerYAnchor constraintEqualToAnchor:content.centerYAnchor], [bar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-away]]]; break;
                default: [constraints addObjectsFromArray:@[[bar.centerXAnchor constraintEqualToAnchor:content.centerXAnchor], [bar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-away]]]; break;
            }
            [self installEdgeBar:bar constraints:constraints content:content];
        }
    } else {
        [container addSubview:leftGroup]; [container addSubview:rightGroup];
        [constraints addObjectsFromArray:@[
            [leftGroup.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
            [label.leadingAnchor constraintEqualToAnchor:leftGroup.trailingAnchor constant:leftWidth > 0 ? SC_RELAY_MIRROR_SPACING_CONTENT : 0],
            [label.trailingAnchor constraintEqualToAnchor:rightGroup.leadingAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT],
            [rightGroup.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
            [leftGroup.centerYAnchor constraintEqualToAnchor:container.centerYAnchor], [rightGroup.centerYAnchor constraintEqualToAnchor:container.centerYAnchor]
        ]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    if (phoneFrame) [self buildDeviceFrame:live content:content];
    self.deviceLabel = label;
    self.view = container;
    [self layoutTitle];
    [self buildMenus];
}
- (void)buildMenus {
    self.deviceMenu = [[NSMenu alloc] initWithTitle:[self label:@"deviceMenu"]];
    self.deviceMenu.autoenablesItems = NO; self.deviceMenu.delegate = self;
    [self addMenu:RelayBack label:@"back" shortcut:@"\033"];
    [self.deviceMenu itemWithTag:RelayBack].keyEquivalentModifierMask = 0;
    [self addMenu:RelayHome label:@"home" shortcut:@"1"];
    [self addMenu:RelayRecents label:@"recents" shortcut:@"2"];
    [self addMenu:RelayRotate label:@"rotate" shortcut:@"3"];
    [self addMenu:RelayCover label:[self.payload[@"covering"] boolValue] ? @"uncover" : @"cover" shortcut:@"4"];
    [self.deviceMenu itemWithTag:RelayCover].enabled = [self.payload[@"canCover"] boolValue];
    [self addMenu:RelayDrawer label:@"drawer" shortcut:@"5"];
    [self.deviceMenu addItem:NSMenuItem.separatorItem];
    [self addMenu:RelayVolumeUp label:@"volumeUp" shortcut:[NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey]];
    [self addMenu:RelayVolumeDown label:@"volumeDown" shortcut:[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]];
    [self.deviceMenu addItem:NSMenuItem.separatorItem];
    [self addMenu:RelayNotifications label:@"notifications" shortcut:@"6"];
    [self addMenu:RelayScreenshot label:@"screenshot" shortcut:@"7"];
    self.deviceScreenshotItem = [self.deviceMenu itemWithTag:RelayScreenshot];
    [self addMenu:RelayCopyImage label:@"copyImage" shortcut:@""];
    self.deviceCopyImageItem = [self.deviceMenu itemWithTag:RelayCopyImage];
    self.deviceCopyImageItem.keyEquivalentModifierMask = 0;
    if ([self offersUnlock]) [self.deviceMenu addItem:[self unlockMenuItem]];
    [self addMenu:RelayPanelOff label:@"panelOff" shortcut:@"o"];
    [self.deviceMenu itemWithTag:RelayPanelOff].keyEquivalentModifierMask = NSEventModifierFlagOption;
    [self addMenu:RelayPanelOn label:@"panelOn" shortcut:@"o"];
    [self.deviceMenu itemWithTag:RelayPanelOn].keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagShift;
    [self.deviceMenu addItem:NSMenuItem.separatorItem];
    [self addMenu:RelayScreenOff label:@"screenOff" shortcut:@"8"];
    [self.deviceMenu addItem:NSMenuItem.separatorItem];
    [self addMenu:RelayActualSize label:@"actualSize" shortcut:@"9"];
    [self addMenu:RelayOnTop label:@"alwaysOnTop" shortcut:[NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey]];
    [self.deviceMenu itemWithTag:RelayOnTop].state = self.native.level == NSFloatingWindowLevel ? NSControlStateValueOn : NSControlStateValueOff;
    self.overflowMenu = [[NSMenu alloc] initWithTitle:[self label:@"more"]];
    self.overflowMenu.autoenablesItems = NO; self.overflowMenu.delegate = self;
    for (NSMenuItem *item in self.deviceMenu.itemArray) {
        if ((item.tag >= RelayVolumeUp && item.tag <= RelayOnTop) || item.tag == RelayPanelOff || item.tag == RelayPanelOn || item.tag == RelayCopyImage) {
            if (item.tag == RelayNotifications || item.tag == RelayActualSize || item.tag == RelayScreenOff)
                [self.overflowMenu addItem:NSMenuItem.separatorItem];
            [self.overflowMenu addItem:[item copy]];
        }
    }
    self.overflowCopyImageItem = [self.overflowMenu itemWithTag:RelayCopyImage];
    self.overflowScreenshotItem = [self.overflowMenu itemWithTag:RelayScreenshot];
    if ([self offersUnlock]) { [self.overflowMenu addItem:NSMenuItem.separatorItem]; [self.overflowMenu addItem:[self unlockMenuItem]]; }
    [self addQualityMenu];
    [self addSensitivityControls];
    const BOOL v4 = self.chrome.style == SC_RELAY_STYLE_V4;
    if (v4) [self addV4MenuItems];
    else if ([self label:@"frameRate"].length) {
        [self.overflowMenu addItem:NSMenuItem.separatorItem];
        NSMenuItem *frameRate = [[NSMenuItem alloc] initWithTitle:[self label:@"frameRate"] action:@selector(performAction:) keyEquivalent:@""];
        frameRate.target = self; frameRate.tag = RelayFrameRate; frameRate.enabled = YES;
        frameRate.state = self.showsFrameRate ? NSControlStateValueOn : NSControlStateValueOff;
        [self.overflowMenu addItem:frameRate];
    }
    for (NSMenu *menu in @[self.deviceMenu, self.overflowMenu]) {
        [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:v4 ? [self v4Text:@"v4.customize" fallback:@"막대 꾸미기"] : [self label:@"toolbarCustomize"]
            action:@selector(performAction:) keyEquivalent:@""];
        item.target = self; item.tag = v4 ? RelayV4Customize : RelayToolbarSettings; item.enabled = YES; [menu addItem:item];
    }
    if (!self.deviceMenuItem) {
        self.deviceMenuItem = [[NSMenuItem alloc] initWithTitle:[self label:@"deviceMenu"] action:nil keyEquivalent:@""];
        [NSApp.mainMenu addItem:self.deviceMenuItem];
    }
    self.deviceMenuItem.title = [self label:@"deviceMenu"];
    self.deviceMenuItem.submenu = self.deviceMenu;
    [self localizeMenu:NSApp.mainMenu];
}
- (void)localizeMenu:(NSMenu *)menu {
    NSDictionary<NSString *, NSString *> *keys = @{@"orderFrontStandardAboutPanel:": @"menu.about", @"hide:": @"menu.hide",
        @"hideOtherApplications:": @"menu.hideOthers", @"unhideAllApplications:": @"menu.showAll", @"terminate:": @"menu.quit",
        @"performClose:": @"menu.close", @"performMiniaturize:": @"menu.minimize", @"performZoom:": @"menu.zoom",
        @"toggleFullScreen:": @"menu.fullScreen"};
    for (NSMenuItem *item in [menu.itemArray copy]) {
        if (item == self.deviceMenuItem) continue;
        NSString *key = item.action ? keys[NSStringFromSelector(item.action)] : nil;
        if (item.submenu && item.submenu == NSApp.servicesMenu) key = @"menu.services";
        else if (item.submenu && item.submenu == NSApp.windowsMenu) key = @"menu.window";
        if (key) {
            item.title = [self v4Text:key fallback:item.title];
            item.submenu.title = item.title;
        } else if (!item.action && [item.keyEquivalent isEqualToString:@","]) {
            const NSInteger at = [menu indexOfItem:item];
            [menu removeItemAtIndex:at];
            if (at < menu.numberOfItems && [menu itemAtIndex:at].isSeparatorItem) [menu removeItemAtIndex:at];
        }
        if (item.submenu && item.submenu != NSApp.servicesMenu) [self localizeMenu:item.submenu];
    }
}
- (void)addText:(NSString *)value style:(NSFontTextStyle)style to:(NSStackView *)stack {
    if (!value.length) return;
    NSTextField *label = [NSTextField wrappingLabelWithString:value];
    label.font = [NSFont preferredFontForTextStyle:style options:@{}]; label.alignment = NSTextAlignmentCenter;
    label.textColor = NSColor.labelColor;
    [stack addArrangedSubview:label];
    NSView *content = self.native.contentView;
    if (content) [label.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor
        constant:-2 * (SC_RELAY_MIRROR_SPACING_CONTENT + SC_RELAY_MIRROR_OVERLAY_MARGIN)].active = YES;
}
- (NSButton *)actionButton:(NSInteger)tag key:(NSString *)key {
    NSButton *button = [NSButton buttonWithTitle:[self label:key] target:self action:@selector(performAction:)];
    button.tag = tag; button.bezelStyle = NSBezelStyleRounded; return button;
}
- (NSString *)payloadNotice {
    id value = self.payload[@"notice"];
    return [value isKindOfClass:NSString.class] ? value : @"";
}
- (void)scheduleNoticeDismissal:(NSString *)notice {
    self.scheduledNotice = notice.length ? notice : nil;
    if (!notice.length) return;
    __weak RelayTitlebarController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)SC_RELAY_MIRROR_NOTICE_MS * (int64_t)NSEC_PER_MSEC),
            dispatch_get_main_queue(), ^{
        RelayTitlebarController *owner = weakSelf;
        if (!owner || ![owner.scheduledNotice isEqualToString:notice]) return;
        owner.scheduledNotice = nil; owner.dismissedNotice = notice;
        [owner rebuildOverlay];
    });
}
- (void)showLocalNotice:(NSString *)notice {
    if (!notice.length) return;
    self.localNotice = notice;
    NSUInteger serial = ++self.localNoticeSerial;
    [self rebuildOverlay];
    if (self.native) NSAccessibilityPostNotificationWithUserInfo(self.native, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: notice, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)SC_RELAY_MIRROR_NOTICE_MS * (int64_t)NSEC_PER_MSEC),
            dispatch_get_main_queue(), ^{
        [weakSelf expireLocalNotice:serial];
    });
}
- (void)expireLocalNotice:(NSUInteger)serial {
    if (serial != self.localNoticeSerial || !self.localNotice) return;
    self.localNotice = nil;
    [self rebuildOverlay];
}
- (void)insertOverlay:(NSView *)overlay into:(NSView *)content covering:(BOOL)covering {
    NSView *lowest = nil;
    for (NSView *view in content.subviews) {
        if (view == self.unlockOverlay || view == self.chromeBar || view == self.edgeStrip || (covering && view == self.deviceFrame)) {
            lowest = view; break;
        }
    }
    if (lowest) [content addSubview:overlay positioned:NSWindowBelow relativeTo:lowest];
    else [content addSubview:overlay positioned:NSWindowAbove relativeTo:nil];
}
- (void)rebuildOverlay {
    [self.overlay removeFromSuperview]; self.overlay = nil;
    NSString *state = self.disconnected && !([self.payload[@"holdLastFrame"] boolValue] && [self.payload[@"state"] isEqualToString:@"screenOff"]) ? @"reconnecting" : self.payload[@"state"];
    if (self.chrome.style == SC_RELAY_STYLE_V4 && [self linkStopped]) {
        BOOL keep = [state isEqualToString:@"live"] || [state isEqualToString:@"reconnecting"]
            || ([self.payload[@"holdLastFrame"] boolValue] && self.relayScreen && self.relayScreen->relay_first_frame_presented);
        [self buildLinkOverlay:keep]; return;
    }
    BOOL live = [state isEqualToString:@"live"];
    BOOL undo = [self.payload[@"canUndo"] boolValue];
    NSString *notice = live && ![[self payloadNotice] isEqualToString:self.dismissedNotice] ? [self payloadNotice] : @"";
    NSString *local = self.localNotice ?: @"";
    if (live && !local.length && self.relayScreen && self.relayScreen->relay_pause.manual) {
        local = [self label:@"pauseHint"];
    }
    if (live && !undo && !notice.length && !local.length) return;
    NSView *content = self.native.contentView;
    if (!content) return;
    RelayOverlayView *overlay = [[RelayOverlayView alloc] init];
    overlay.material = NSVisualEffectMaterialHUDWindow; overlay.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    overlay.state = NSVisualEffectStateActive; overlay.translatesAutoresizingMaskIntoConstraints = NO;
    BOOL reconnecting = [state isEqualToString:@"reconnecting"];
    overlay.passesClicks = (reconnecting || live) && !undo;
    [self insertOverlay:overlay into:content covering:!(reconnecting || live)]; self.overlay = overlay;
    if (reconnecting || live) {
        [NSLayoutConstraint activateConstraints:@[[overlay.topAnchor constraintEqualToAnchor:
                self.unlockOverlay ? self.unlockOverlay.bottomAnchor : content.topAnchor constant:SC_RELAY_MIRROR_OVERLAY_MARGIN],
            [overlay.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [overlay.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-2 * SC_RELAY_MIRROR_OVERLAY_MARGIN]]];
        overlay.wantsLayer = YES; overlay.layer.cornerRadius = SC_RELAY_MIRROR_OVERLAY_RADIUS;
    } else {
        [NSLayoutConstraint activateConstraints:@[[overlay.topAnchor constraintEqualToAnchor:content.topAnchor],
            [overlay.bottomAnchor constraintEqualToAnchor: self.v4Strip ? self.v4Strip.topAnchor :
                self.chromeBar && [self barPlace] == SC_RELAY_PLACE_BOTTOM ? self.chromeBar.topAnchor : content.bottomAnchor],
            [overlay.leadingAnchor constraintEqualToAnchor:
                self.chromeBar && [self barPlace] == SC_RELAY_PLACE_LEFT ? self.chromeBar.trailingAnchor : content.leadingAnchor],
            [overlay.trailingAnchor constraintEqualToAnchor:
                self.chromeBar && [self barPlace] == SC_RELAY_PLACE_RIGHT ? self.chromeBar.leadingAnchor : content.trailingAnchor]]];
    }
    NSStackView *stack = [[NSStackView alloc] init]; stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeCenterX; stack.spacing = SC_RELAY_MIRROR_SPACING_CONTENT; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [overlay addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.centerXAnchor constraintEqualToAnchor:overlay.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:overlay.centerYAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:overlay.leadingAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:overlay.trailingAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.topAnchor constraintGreaterThanOrEqualToAnchor:overlay.topAnchor constant:SC_RELAY_MIRROR_SPACING_CONTENT],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:overlay.bottomAnchor constant:-SC_RELAY_MIRROR_SPACING_CONTENT]]];
    if (live) {
        [self addText:local style:NSFontTextStyleCaption1 to:stack];
        [self addText:notice style:NSFontTextStyleCaption1 to:stack];
        if (undo) {
            [self addText:[self label:@"wakeDetail"] style:NSFontTextStyleCaption1 to:stack];
            [stack addArrangedSubview:[self actionButton:RelayUndo key:@"undo"]];
        }
        return;
    }
    BOOL connecting = [state isEqualToString:@"connecting"] || [state isEqualToString:@"awaitingFrame"];
    if (connecting || reconnecting) {
        NSProgressIndicator *spinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, SC_RELAY_MIRROR_CONTROL_POINTS, SC_RELAY_MIRROR_CONTROL_POINTS)];
        spinner.style = NSProgressIndicatorStyleSpinning; [spinner startAnimation:nil]; [stack addArrangedSubview:spinner];
    }
    NSString *title = reconnecting ? [self label:@"reconnecting"] : [self label:@"stateTitle"];
    [self addText:title style:NSFontTextStyleHeadline to:stack];
    [self addText:local style:NSFontTextStyleCaption1 to:stack];
    if (connecting) {
        [self addText:[@"✓  " stringByAppendingString:[self label:@"deviceStep"]] style:NSFontTextStyleBody to:stack];
        [self addText:[@"✓  " stringByAppendingString:[self label:@"videoStep"]] style:NSFontTextStyleBody to:stack];
        [self addText:[@"◌  " stringByAppendingString:[self label:@"frameStep"]] style:NSFontTextStyleBody to:stack];
        [self addText:[self label:@"waitingDetail"] style:NSFontTextStyleCaption1 to:stack];
    }
    BOOL off = [state isEqualToString:@"screenOff"];
    if ((connecting || off) && [self canControl]) {
        [self addText:[self label:@"wakeDetail"] style:NSFontTextStyleCaption1 to:stack];
        [stack addArrangedSubview:[self actionButton:RelayWake key:connecting ? @"wakeConnecting" : @"wake"]];
    }
    if (undo) [stack addArrangedSubview:[self actionButton:RelayUndo key:@"undo"]];
    if (!reconnecting && !off) [stack addArrangedSubview:[self actionButton:RelayRetry key:connecting ? @"retryNow" : @"retry"]];
}
- (void)applyDrawerFit:(NSDictionary *)fit {
    NSWindow *window = self.native;
    self.drawerFitPending = self.fullScreenTransition || (window.styleMask & NSWindowStyleMaskFullScreen)
        || self.hasLiveFrame || window.inLiveResize || window.isMiniaturized;
    if (!window || self.closing || self.drawerFitPending) return;
    NSRect current = window.frame, next;
    if (fit) {
        if (![fit isKindOfClass:NSDictionary.class] || [fit[@"windowNumber"] integerValue] != window.windowNumber) return;
        CGFloat width = MAX(window.minSize.width, floor([fit[@"width"] doubleValue]));
        if (width <= 0 || width >= NSWidth(current)) return;
        NSRect content = [window contentRectForFrameRect:current];
        next = current;
        next.size.width = width;
        CGFloat scale = NSWidth([window contentRectForFrameRect:next]) / MAX(1, NSWidth(content));
        next.size.height = MAX(window.minSize.height, NSHeight(current) - NSHeight(content) + round(NSHeight(content) * scale));
        next.origin.y = NSMaxY(current) - NSHeight(next);
        if ([fit[@"left"] boolValue]) next.origin.x = NSMaxX(current) - NSWidth(next);
        self.drawerOriginal = current;
        if (window.frameAutosaveName.length) {
            self.drawerAutosave = window.frameAutosaveName;
            [window saveFrameUsingName:self.drawerAutosave];
            [window setFrameAutosaveName:@""];
        }
    } else {
        if (NSIsEmptyRect(self.drawerFitted)) return;
        if (!NSEqualRects(current, self.drawerFitted)) {
            [self finishDrawerFit];
            return;
        }
        next = self.drawerOriginal;
    }
    self.drawerFitted = NSZeroRect;
    SDL_Window *sdl = self.relayScreen ? self.relayScreen->window : NULL;
    if (sdl) {
        NSSize size = [window contentRectForFrameRect:next].size;
        if (SDL_GetWindowFlags(sdl) & SDL_WINDOW_MAXIMIZED) SDL_RestoreWindow(sdl);
        SDL_SetWindowSize(sdl, (int)size.width, (int)size.height);
    }
    [window setFrame:next display:YES animate:NO];
    if (fit) self.drawerFitted = window.frame;
    else [self finishDrawerFit];
    [self publishFrame];
}

- (void)applyPayload:(NSDictionary *)payload {
    if (![payload isKindOfClass:NSDictionary.class] || [payload[@"version"] integerValue] != 1
            || ![payload[@"labels"] isKindOfClass:NSDictionary.class]
            || ![payload[@"title"] isKindOfClass:NSString.class]) return;
    if ([self.payload isEqual:payload]) return;
    BOOL controlsChanged = relay_ui_changed(self.payload, payload, @[@"labels", @"state", @"covering", @"canCover", @"coverProblem", @"canControl", @"controls", @"link"]);
    BOOL labelsChanged = relay_ui_changed(self.payload, payload, @[@"labels"]);
    BOOL overlayChanged = relay_ui_changed(self.payload, payload, @[@"labels", @"state", @"canUndo", @"notice", @"link", @"holdLastFrame"]);
    BOOL qualityChanged = relay_ui_changed(self.payload, payload, @[@"quality"]);
    BOOL capChanged = qualityChanged && [self.payload[@"quality"] isKindOfClass:NSDictionary.class]
        && relay_ui_changed(self.payload[@"quality"], payload[@"quality"], @[@"current", @"choices", @"enabled"]);
    if (self.panelOffRequested && !self.disconnected && relay_ui_changed(self.payload, payload, @[@"wakes"])) [self sendPanel:YES];
    NSString *previousNotice = [self payloadNotice];
    if ([payload[@"waitForFrame"] boolValue] && ![self.payload[@"waitForFrame"] boolValue]) {
        self.awaitingNewFrame = YES;
        self.previousFramePTS = self.relayScreen && self.relayScreen->frame ? self.relayScreen->frame->pts : INT64_MIN;
    }
    if (self.relayScreen) sc_screen_set_host_hold(self.relayScreen,
        [payload[@"holdLastFrame"] boolValue] && self.relayScreen->relay_first_frame_presented);
    BOOL drawerChanged = relay_ui_changed(self.payload, payload, @[@"drawerFit"]);
    self.payload = payload;
    if (drawerChanged) [self applyDrawerFit:payload[@"drawerFit"]];
    NSNumber *trackpad=payload[@"trackpadSensitivity"], *wheel=payload[@"wheelSensitivity"];
    if ([trackpad isKindOfClass:NSNumber.class] && isfinite(trackpad.doubleValue) && trackpad.doubleValue >= .1 && trackpad.doubleValue <= 1.5) {
        if (self.relayScreen) sc_relay_trackpad_set_sensitivity(self.relayScreen->window,trackpad.doubleValue);
        self.trackpadSlider.doubleValue=trackpad.doubleValue;
    }
    if ([wheel isKindOfClass:NSNumber.class] && isfinite(wheel.doubleValue) && wheel.doubleValue >= .1 && wheel.doubleValue <= 2.) {
        if (self.relayScreen) self.relayScreen->im.scroll_sensitivity=(float)wheel.doubleValue;
        self.wheelSlider.doubleValue=wheel.doubleValue;
    }
    [self updateSensitivityLabels];
    BOOL titleChanged = ![self.native.title isEqualToString:payload[@"title"]];
    if (titleChanged) self.native.title = payload[@"title"];
    if (titleChanged || controlsChanged) [self layoutTitle];
    NSString *detail = payload[@"detail"];
    NSString *subtitle = [detail isKindOfClass:NSString.class] ? detail : @"";
    if (![self.native.subtitle isEqualToString:subtitle]) self.native.subtitle = subtitle;
    if (![[self payloadNotice] isEqualToString:previousNotice]) {
        self.dismissedNotice = nil;
        [self scheduleNoticeDismissal:[self payloadNotice]];
    }
    if ((controlsChanged || qualityChanged) && self.menuTracking) {
        self.chromeRebuildPending = YES;
        if (capChanged && (self.trackedMenu == self.overflowMenu || self.trackedMenu == self.deviceMenu || [self menuBarShowsPhoneMenu]))
            [self.trackedMenu cancelTrackingWithoutAnimation];
    }
    else if (controlsChanged) [self rebuildControls];
    else if (qualityChanged) [self buildMenus];
    if (self.toolbarSettings && labelsChanged) [self rebuildToolbarSettings];
    else if (self.toolbarSettings && controlsChanged) [self refreshToolbarSettings];
    if (overlayChanged || (controlsChanged && !self.menuTracking)) [self rebuildOverlay];
    [self syncShownFrameItems];
    if (![self showsPhonePicture]) { [self showSecureButtons:nil]; _dark = (struct sc_relay_dark){0}; }
    else if (_dark.told == SC_RELAY_DARK_SAME) [self checkDarkSoon];
}
- (BOOL)showsPhonePicture {
    return !self.disconnected && self.relayController && self.relayScreen && self.payload && [self canControl]
        && [self.payload[@"state"] isEqualToString:@"live"];
}
- (void)showSecureButtons:(NSDictionary *)reading {
    [self.secureButtons removeFromSuperview]; self.secureButtons = nil;
    NSView *content = self.native.contentView;
    if (![reading isKindOfClass:NSDictionary.class] || !content || ![self showsPhonePicture]) return;
    NSNumber *width = reading[@"width"], *height = reading[@"height"];
    NSArray *buttons = [RelaySecureButtonsView buttonsFrom:reading[@"buttons"]];
    if (![width isKindOfClass:NSNumber.class] || ![height isKindOfClass:NSNumber.class]
            || width.doubleValue < 1 || height.doubleValue < 1 || !buttons.count) return;
    RelaySecureButtonsView *view = [[RelaySecureButtonsView alloc] initWithFrame:content.bounds];
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    view.screen = self.relayScreen; view.buttons = buttons;
    view.phone = NSMakeSize(width.doubleValue, height.doubleValue);
    [self insertOverlay:view into:content covering:YES];
    if (self.overlay.superview == content) [content addSubview:view positioned:NSWindowBelow relativeTo:self.overlay];
    self.secureButtons = view;
}
- (void)checkDarkSoon {
    if (self.darkCheckPending || ![self showsPhonePicture]) return;
    self.darkCheckPending = YES;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, RelayDarkCheckMilliseconds * (int64_t)NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        weakSelf.darkCheckPending = NO;
        [weakSelf checkDark];
    });
}
- (void)checkDark {
    if (![self showsPhonePicture]) return;
    int share = sc_relay_black_share(self.relayScreen->frame, (struct sc_relay_share){0, 0, 1, 1});
    if (share < 0) return;
    bool again = false;
    switch (sc_relay_dark_step(&_dark, share, &again)) {
        case SC_RELAY_DARK_SAME: break;
        case SC_RELAY_DARK_LIT: [self showSecureButtons:nil]; relay_receipt(@"lit"); break;
        case SC_RELAY_DARK_PART: relay_receipt(@"darkened"); break;
        case SC_RELAY_DARK_WHOLE: relay_receipt(@"blacked"); break;
    }
    if (again) [self checkDarkSoon];
}
- (void)disconnect {
    if (self.disconnected) return;
    [self showSecureButtons:nil];
    self.disconnected = YES; [self stopMenuFrameTimer];
    [self stopUnlockWatch];
    [self rebuildUnlockOverlay];
    if (self.relayScreen) sc_screen_set_host_hold(self.relayScreen, true);
    [self rebuildControls]; [self rebuildOverlay];
    relay_receipt(@"recovering");
}
@end

static RelayTitlebarController *relay_accessory(SDL_Window *window) {
    for (NSTitlebarAccessoryViewController *item in relay_window(window).titlebarAccessoryViewControllers)
        if ([item isKindOfClass:RelayTitlebarController.class]) return (RelayTitlebarController *)item;
    return nil;
}
struct sc_relay_insets sc_relay_titlebar_insets(SDL_Window *window) {
    RelayTitlebarController *owner = relay_accessory(window);
    struct sc_relay_insets none = {0, 0, 0, 0};
    return owner ? [owner chromeInsets] : none;
}
bool sc_relay_titlebar_blocks_input(SDL_Window *window) {
    RelayTitlebarController *owner = relay_accessory(window);
    return owner.payload && (![owner canControl] || owner.disconnected || ![owner.payload[@"state"] isEqualToString:@"live"]);
}
void sc_relay_titlebar_pause_changed(SDL_Window *window) {
    [relay_accessory(window) rebuildOverlay];
}
void sc_relay_file_drop(const char *path) {
    if (!path || path[0] != '/') return;
    NSData *data = [NSData dataWithBytes:path length:strlen(path)];
    relay_receipt([@"drop " stringByAppendingString:[data base64EncodedStringWithOptions:0]]);
}
void sc_relay_titlebar_notice(SDL_Window *window, const char *key) {
    RelayTitlebarController *owner = relay_accessory(window);
    [owner showLocalNotice:[owner label:@(key)]];
}
void sc_relay_titlebar_frame_held(SDL_Window *window) {
    [relay_accessory(window) syncShownFrameItems];
}
void sc_relay_titlebar_frame_presented(SDL_Window *window) {
    RelayTitlebarController *owner = relay_accessory(window);
    if (owner.relayScreen) {
        struct sc_size content = owner.relayScreen->content_size;
        if (content.width && content.height) [owner setChromeOrientation:content.width > content.height];
        [owner syncChromeGeometry];
    }
    [owner syncShownFrameItems];
    [owner.secureButtons setNeedsDisplay:YES];
    if (owner.relayScreen && owner.relayScreen->relay_frame_serial != owner.darkSerial) {
        owner.darkSerial = owner.relayScreen->relay_frame_serial;
        [owner checkDarkSoon];
    }
    if (owner.showsFrameRate || [owner v4ShowsFrameRate]) [owner countPresentedFrame];
    if (!owner.awaitingNewFrame || !owner.relayScreen || !owner.relayScreen->frame || owner.disconnected) return;
    if (owner.relayScreen->frame->pts == owner.previousFramePTS) return;
    owner.awaitingNewFrame = NO;
    relay_receipt(@"frameReady");
}
void sc_relay_titlebar_update(SDL_Window *window, const char *base64) {
    @autoreleasepool {
        if (!base64) { [relay_accessory(window) tickUnlock]; return; }
        NSData *data = [[NSData alloc] initWithBase64EncodedString:@(base64) options:0];
        if (!data || data.length > 24000) return;
        NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        [relay_accessory(window) applyPayload:payload];
    }
}
void sc_relay_titlebar_secure_buttons(SDL_Window *window, const char *base64) {
    @autoreleasepool {
        NSData *data = base64 ? [[NSData alloc] initWithBase64EncodedString:@(base64) options:0] : nil;
        id reading = data.length && data.length <= 8000 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        [relay_accessory(window) showSecureButtons:reading];
    }
}
bool sc_relay_titlebar_disconnected(SDL_Window *window) {
    RelayTitlebarController *accessory = relay_accessory(window);
    if (!accessory.payload) return false;
    [accessory disconnect]; return true;
}
void sc_relay_titlebar_install(SDL_Window *window, struct sc_controller *controller, struct sc_screen *screen) {
    NSWindow *native = relay_window(window);
    if (!native || !(native.styleMask & NSWindowStyleMaskTitled)) return;
    const char *initial = getenv("ANDROID_RELAY_UI_STATE");
    RelayTitlebarController *accessory = [[RelayTitlebarController alloc] init];
    accessory.relayController = controller; accessory.relayScreen = screen; accessory.native = native;
    accessory.layoutAttribute = NSLayoutAttributeRight;
    accessory.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, SC_RELAY_MIRROR_TOOLBAR_HEIGHT, SC_RELAY_MIRROR_TOOLBAR_HEIGHT)];
    [native addTitlebarAccessoryViewController:accessory];
    if (!initial) {
        NSButton *rotate = [NSButton buttonWithTitle:@"" target:accessory action:@selector(performAction:)];
        rotate.tag = RelayRotate; rotate.frame = NSMakeRect(SC_RELAY_MIRROR_SPACING_TIGHT, SC_RELAY_MIRROR_SPACING_TIGHT, SC_RELAY_MIRROR_CONTROL_POINTS, SC_RELAY_MIRROR_CONTROL_POINTS); rotate.bordered = NO;
        const char *copy = getenv("ANDROID_RELAY_ROTATE_LABEL");
        NSString *label = copy ? @(copy) : @"";
        rotate.image = [NSImage imageWithSystemSymbolName:@"rotate.right" accessibilityDescription:label];
        rotate.accessibilityLabel = label; rotate.toolTip = [label stringByAppendingString:@" (⌥⌘3)"];
        rotate.keyEquivalent = @"3";
        rotate.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
        [accessory.view addSubview:rotate];
        return;
    }
    accessory.showsFrameRate = [[accessory chromeDefaults] boolForKey:RelayShowFrameRateKey];
    struct sc_relay_chrome look; sc_relay_chrome_default(&look);
    const char *chromeText = getenv("ANDROID_RELAY_CHROME");
    if (chromeText) {
        sc_relay_chrome_parse(chromeText, &look);
        NSUserDefaults *own = NSUserDefaults.standardUserDefaults, *shared = [accessory chromeDefaults];
        if ([own boolForKey:@"RelayToolbarAtBottom"]) {
            if (![shared stringForKey:@"RelayToolbarPlacement"].length) {
                [shared setObject:@"bottom" forKey:@"RelayToolbarPlacement"];
                if (look.style == SC_RELAY_STYLE_TOOLBAR && look.placement == SC_RELAY_PLACE_TOP) look.placement = SC_RELAY_PLACE_BOTTOM;
            }
            [own removeObjectForKey:@"RelayToolbarAtBottom"];
        }
    }
    accessory.chrome = look;
    accessory.launchStyle = look.style;
    accessory.v4Labels = [[accessory chromeDefaults] dictionaryForKey:RelayV4LabelsKey] ?: @{};
    [accessory applyStoredAppearance];
    [NSDistributedNotificationCenter.defaultCenter addObserver:accessory selector:@selector(chromeStoreChanged:) name:RelayChromeChanged object:nil];
    sc_relay_titlebar_update(window, initial);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:accessory selector:@selector(windowClosing:) name:NSWindowWillCloseNotification object:native];
    for (NSString *name in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification, NSWindowDidEndLiveResizeNotification,
        NSWindowDidChangeScreenNotification, NSWindowDidMiniaturizeNotification, NSWindowDidDeminiaturizeNotification, NSWindowDidChangeOcclusionStateNotification,
        NSWindowDidBecomeKeyNotification, NSWindowDidBecomeMainNotification, NSWindowDidChangeBackingPropertiesNotification,
        NSWindowWillEnterFullScreenNotification, NSWindowDidEnterFullScreenNotification,
        NSWindowWillExitFullScreenNotification, NSWindowDidExitFullScreenNotification]) {
        [center addObserver:accessory selector:@selector(windowChanged:) name:name object:native];
    }
    [center addObserver:accessory selector:@selector(windowWillMove:) name:NSWindowWillMoveNotification object:native];
    [center addObserver:accessory selector:@selector(mainMenuTrackingChanged:) name:NSMenuDidBeginTrackingNotification object:NSApp.mainMenu];
    [center addObserver:accessory selector:@selector(mainMenuTrackingChanged:) name:NSMenuDidEndTrackingNotification object:NSApp.mainMenu];
    for (NSString *name in @[NSApplicationWillHideNotification, NSApplicationDidHideNotification,
        NSApplicationDidUnhideNotification, NSApplicationDidBecomeActiveNotification]) {
        [center addObserver:accessory selector:@selector(windowChanged:) name:name object:NSApp];
    }
    __weak RelayTitlebarController *weak = accessory;
    NSMutableIndexSet *shortcuts = [NSMutableIndexSet indexSet];
    accessory.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskKeyUp handler:^NSEvent *(NSEvent *event) {
        RelayTitlebarController *owner = weak;
        if (!owner || !event.window) return event;
        if (event.type == NSEventTypeKeyDown && event.keyCode == 53
                && (event.window == owner.toolbarSettings || event.window == owner.v4Settings)) {
            id editor = event.window.firstResponder;
            if ([editor respondsToSelector:@selector(hasMarkedText)] && [editor hasMarkedText]) return event;
            if (event.window == owner.v4Settings) [owner closeV4Settings:nil];
            else [owner closeToolbarSettings:nil];
            return nil;
        }
        if (event.window != owner.native) return event;
        if (event.type == NSEventTypeKeyUp || event.isARepeat) {
            if (![shortcuts containsIndex:event.keyCode]) return event;
            if (event.type == NSEventTypeKeyUp) [shortcuts removeIndex:event.keyCode];
            return nil;
        }
        [shortcuts removeIndex:event.keyCode];
        NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
        if ((owner.chrome.style == SC_RELAY_STYLE_EDGE || owner.chrome.style == SC_RELAY_STYLE_V4) && (flags & (NSEventModifierFlagCommand | NSEventModifierFlagOption
                | NSEventModifierFlagControl | NSEventModifierFlagShift)) == NSEventModifierFlagCommand
                && [[event charactersByApplyingModifiers:NSEventModifierFlagCommand] isEqualToString:@"k"]) {
            [shortcuts addIndex:event.keyCode];
            [owner showCommands];
            return nil;
        }
        if ((flags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl)) == NSEventModifierFlagOption
                && [[event charactersByApplyingModifiers:NSEventModifierFlagCommand] isEqualToString:@"o"]) {
            [shortcuts addIndex:event.keyCode];
            [owner switchPanel:(flags & NSEventModifierFlagShift) != 0];
            return nil;
        }
        if ((flags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift))
                != (NSEventModifierFlagCommand | NSEventModifierFlagOption)) return event;
        NSString *key = event.charactersIgnoringModifiers;
        NSDictionary *map = @{@"1": @(RelayHome), @"2": @(RelayRecents), @"3": @(RelayRotate), @"4": @(RelayCover),
            @"0": @(RelayMore), @"5": @(RelayDrawer), @"6": @(RelayNotifications), @"7": @(RelayScreenshot),
            @"8": @(RelayScreenOff), @"9": @(RelayActualSize),
            [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey]: @(RelayVolumeUp),
            [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]: @(RelayVolumeDown),
            [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey]: @(RelayOnTop)};
        NSNumber *tag = map[key]; if (!tag) return event;
        [shortcuts addIndex:event.keyCode];
        NSMenuItem *sender = [[NSMenuItem alloc] init]; sender.tag = tag.integerValue;
        [owner performAction:sender];
        return nil;
    }];
    accessory.mouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskOtherMouseDown | NSEventMaskOtherMouseUp handler:^NSEvent *(NSEvent *event) {
        RelayTitlebarController *owner = weak;
        if (!owner) return event;
        NSNumber *tag = [owner mappedTagForButton:event.buttonNumber];
        bool down = event.type == NSEventTypeOtherMouseDown;
        bool focused = event.window == owner.native && owner.native.isKeyWindow;
        bool admitted = down && focused && tag && [owner admitsMappedButton:tag.integerValue];
        struct sc_relay_mouse_press state = owner.mousePress;
        enum sc_relay_mouse_decision decision = sc_relay_mouse_press_event(&state, (int)event.buttonNumber,
            down, focused, tag != nil, admitted);
        owner.mousePress = state;
        if (decision == SC_RELAY_MOUSE_PASS) return event;
        if (decision == SC_RELAY_MOUSE_FIRE) {
            NSMenuItem *sender = [[NSMenuItem alloc] init]; sender.tag = tag.integerValue;
            [owner performAction:sender];
        }
        return nil;
    }];
    @autoreleasepool {
        [accessory layoutTitle];
        [accessory applyFrameRateVisibility];
        NSRect minimumContent = [native contentRectForFrameRect:NSMakeRect(0, 0, native.minSize.width, native.minSize.height)];
        SDL_SetWindowMinimumSize(window, (int)ceil(minimumContent.size.width), (int)ceil(minimumContent.size.height));
        if (getenv("ANDROID_RELAY_BACKGROUND")) SDL_SetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "0");
        SDL_SetWindowSize(window, SC_RELAY_MIRROR_STARTUP_WIDTH, SC_RELAY_MIRROR_STARTUP_HEIGHT);
        sc_relay_window_restore_geometry(window);
        SDL_ShowWindow(window);
    }
    [accessory publishFrame]; relay_receipt(@"ready");
}

bool sc_relay_window_fit_content(SDL_Window *window, unsigned width, unsigned height) {
    NSWindow *native = relay_window(window);
    if (!native || !width || !height || native.isMiniaturized
            || (native.styleMask & NSWindowStyleMaskFullScreen)
            || ((SDL_GetWindowFlags(window) & SDL_WINDOW_MAXIMIZED) && native.isZoomed)) return false;
    RelayTitlebarController *chrome = relay_accessory(window);
    struct sc_relay_insets insets = {0, 0, 0, 0};
    if (chrome) {
        chrome.fittingWindow = YES;
        [chrome setChromeOrientation:width > height];
        insets = [chrome chromeInsets];
    }
    NSRect oldFrame = native.frame;
    NSRect oldContent = [native contentRectForFrameRect:oldFrame];
    CGFloat edge = MAX(oldContent.size.width, oldContent.size.height);
    CGFloat ratio = (CGFloat) width / height;
    CGFloat extraW = insets.left + insets.right, extraH = insets.top + insets.bottom;
    CGFloat pictureEdge = MAX(1, edge - (width > height ? extraW : extraH));
    NSSize target = width > height ? NSMakeSize(pictureEdge, pictureEdge / ratio)
                                  : NSMakeSize(pictureEdge * ratio, pictureEdge);
    target.width += extraW; target.height += extraH;
    NSScreen *screen = native.screen ?: NSScreen.mainScreen;
    NSRect available = screen.visibleFrame;
    CGFloat title = oldFrame.size.height - oldContent.size.height;
    const NSSize room = NSMakeSize(MAX(1, available.size.width), MAX(1, available.size.height - title));
    NSSize least = [native contentRectForFrameRect:NSMakeRect(0, 0, native.minSize.width, native.minSize.height)].size;
    least = NSMakeSize(MIN(ceil(least.width), floor(room.width)), MIN(ceil(least.height), floor(room.height)));
    CGFloat grow = MAX(1, MAX(least.width / target.width, least.height / target.height));
    target.width *= grow; target.height *= grow;
    CGFloat scale = MIN(1, MIN(room.width / target.width, room.height / target.height));
    const NSSize shaped = NSMakeSize(floor(target.width * scale), floor(target.height * scale));
    const NSSize size = NSMakeSize(MAX(shaped.width, least.width), MAX(shaped.height, least.height));
    const BOOL letterboxed = !NSEqualSizes(size, shaped);
    NSRect content = NSMakeRect(0, 0, size.width, size.height);
    NSRect next = [native frameRectForContentRect:content];
    next.origin.x = MIN(MAX(oldFrame.origin.x, NSMinX(available)), NSMaxX(available) - next.size.width);
    next.origin.y = MIN(MAX(NSMaxY(oldFrame) - next.size.height, NSMinY(available)),
        NSMaxY(available) - next.size.height);
    BOOL padded = extraW > 0 || extraH > 0 || letterboxed;
    float total = padded ? (float) (content.size.width / content.size.height) : (float) ratio;
    SDL_SetWindowMinimumSize(window, (int) least.width, (int) least.height);
    SDL_SetWindowAspectRatio(window, total, total);
    if (SDL_GetWindowFlags(window) & SDL_WINDOW_MAXIMIZED) SDL_RestoreWindow(window);
    SDL_SetWindowSize(window, (int) content.size.width, (int) content.size.height);
    [native setContentAspectRatio:padded ? NSMakeSize(content.size.width, content.size.height) : NSMakeSize(width, height)];
    [native setFrame:next display:YES animate:NO];
    if (chrome) chrome.fittingWindow = NO;
    fprintf(stderr, "ANDROID_RELAY_ROTATION_V1 %ux%u window=%.0fx%.0f\n",
        width, height, next.size.width, next.size.height);
    fflush(stderr);
    return true;
}

void sc_relay_window_present(SDL_Window *window) {
    NSWindow *native = relay_window(window);
    if (!native) return;
    [NSApp activateIgnoringOtherApps:YES];
    if (native.isMiniaturized) [native deminiaturize:nil];
    [native makeKeyAndOrderFront:nil];
    fputs("ANDROID_RELAY_WINDOW_PRESENTED_V1\n", stderr);
    fflush(stderr);
}

void sc_relay_window_restore_geometry(SDL_Window *window) {
    NSWindow *native = relay_window(window);
    if (!native) return;
    NSString *name = [NSString stringWithFormat:@"%@.MirrorFrameV1", RelayChromeSuite];
    [native setFrameUsingName:name force:YES];
    [native setFrameAutosaveName:name];
}

void sc_relay_titlebar_remove(SDL_Window *window) {
    NSWindow *native = relay_window(window);
    if (native.isVisible && native.frameAutosaveName.length && !(native.styleMask & NSWindowStyleMaskFullScreen))
        [native saveFrameUsingName:native.frameAutosaveName];
    RelayTitlebarController *accessory = relay_accessory(window);
    if (!accessory) return;
    [accessory.moveTimer invalidate]; accessory.moveTimer = nil; [accessory stopMenuFrameTimer]; [accessory stopFrameRate];
    [accessory stopUnlockWatch]; [accessory.unlockOverlay removeFromSuperview];
    [[NSNotificationCenter defaultCenter] removeObserver:accessory];
    [NSObject cancelPreviousPerformRequestsWithTarget:accessory];
    [NSDistributedNotificationCenter.defaultCenter removeObserver:accessory];
    if (accessory.keyMonitor) [NSEvent removeMonitor:accessory.keyMonitor];
    if (accessory.mouseMonitor) [NSEvent removeMonitor:accessory.mouseMonitor];
    [accessory.overlay removeFromSuperview];
    [accessory.chromeBar removeFromSuperview]; [accessory.edgeStrip removeFromSuperview]; [accessory.deviceFrame removeFromSuperview];
    [accessory.v4Strip removeFromSuperview];
    [accessory showSecureButtons:nil];
    if (accessory.toolbarSettings) [accessory closeToolbarSettings:nil];
    if (accessory.v4Settings) [accessory closeV4Settings:nil];
    if (accessory.deviceMenuItem) [NSApp.mainMenu removeItem:accessory.deviceMenuItem];
    accessory.relayController = NULL; accessory.relayScreen = NULL;
    [native removeTitlebarAccessoryViewControllerAtIndex:[native.titlebarAccessoryViewControllers indexOfObject:accessory]];
    if (accessory.screenshotWrites) dispatch_sync(accessory.screenshotWrites, ^{});
}
