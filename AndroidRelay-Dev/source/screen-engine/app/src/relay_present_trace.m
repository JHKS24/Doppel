#include "relay_present_trace.h"

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

static atomic_ullong sc_relay_trace_submitted;
static atomic_ullong sc_relay_trace_confirmed;
static atomic_ullong sc_relay_trace_unconfirmed;
static atomic_bool sc_relay_trace_armed;
static Class sc_relay_trace_base;
static uint64_t sc_relay_trace_printed_at;
static bool sc_relay_trace_printed;

static id
sc_relay_trace_next_drawable(id self, SEL cmd) {
    struct objc_super parent = {self, sc_relay_trace_base};
    id<CAMetalDrawable> drawable =
        ((id (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&parent, cmd);
    if (drawable && atomic_exchange(&sc_relay_trace_armed, false)) {
        [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
            if (shown.presentedTime > 0) {
                atomic_fetch_add(&sc_relay_trace_confirmed, 1);
            } else {
                atomic_fetch_add(&sc_relay_trace_unconfirmed, 1);
            }
        }];
    }
    return drawable;
}

bool
sc_relay_present_trace_install(SDL_Renderer *renderer) {
    const char *value = getenv("ANDROID_RELAY_PRESENT_TRACE");
    if (!value || strcmp(value, "1")) {
        return false;
    }
    CAMetalLayer *layer = (__bridge CAMetalLayer *) SDL_GetRenderMetalLayer(renderer);
    if (!layer || sc_relay_trace_base) {
        fputs("ANDROID_RELAY_PRESENT_TRACE_V1 unavailable\n", stderr);
        fflush(stderr);
        return false;
    }
    Class base = object_getClass(layer);
    char name[256];
    snprintf(name, sizeof(name), "AndroidRelayPresentTrace_%s", class_getName(base));
    Class traced = objc_allocateClassPair(base, name, 0);
    Method method = class_getInstanceMethod(base, @selector(nextDrawable));
    if (!traced || !method) {
        fputs("ANDROID_RELAY_PRESENT_TRACE_V1 unavailable\n", stderr);
        fflush(stderr);
        return false;
    }
    class_addMethod(traced, @selector(nextDrawable),
                    (IMP) sc_relay_trace_next_drawable,
                    method_getTypeEncoding(method));
    objc_registerClassPair(traced);
    sc_relay_trace_base = base;
    object_setClass(layer, traced);
    return true;
}

void
sc_relay_present_trace_arm(void) {
    atomic_store(&sc_relay_trace_armed, true);
}

void
sc_relay_present_trace_disarm(void) {
    atomic_store(&sc_relay_trace_armed, false);
}

void
sc_relay_present_trace_submitted(FILE *output) {
    unsigned long long submitted = atomic_fetch_add(&sc_relay_trace_submitted, 1) + 1;
    uint64_t now = SDL_GetTicks();
    if (sc_relay_trace_printed && now - sc_relay_trace_printed_at < 1000) {
        return;
    }
    sc_relay_trace_printed = true;
    sc_relay_trace_printed_at = now;
    fprintf(output, "ANDROID_RELAY_PRESENT_TRACE_V1 presentSubmitted=%llu "
            "presentConfirmed=%llu presentUnconfirmed=%llu\n", submitted,
            (unsigned long long) atomic_load(&sc_relay_trace_confirmed),
            (unsigned long long) atomic_load(&sc_relay_trace_unconfirmed));
    fflush(output);
}
