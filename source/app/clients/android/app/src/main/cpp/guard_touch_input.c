#define _GNU_SOURCE
#include <jni.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "guard_touch_parser.h"

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static int touch_fd = -1, ever_started;
static int wake_pipe[2] = {-1, -1};
static pthread_cond_t changed;
static int64_t expires_at;
static struct input_absinfo range_x, range_y;
static struct guard_touch_parser parser;

static int64_t now_ms(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}
static int has_bit(const unsigned char *bits, unsigned code) { return (bits[code / 8] >> (code % 8)) & 1; }
static void close_locked(void) {
    if (touch_fd >= 0) {
        ioctl(touch_fd, EVIOCGRAB, 0); close(touch_fd); touch_fd = -1;
        pthread_cond_broadcast(&changed);
        if (wake_pipe[1] >= 0) { char byte = 1; (void)write(wake_pipe[1], &byte, 1); }
    }
}
static void *watchdog(void *unused) {
    (void)unused;
    pthread_mutex_lock(&mutex);
    while (touch_fd >= 0) {
        if (now_ms() >= expires_at) { close_locked(); break; }
        struct timespec deadline = {.tv_sec = expires_at / 1000, .tv_nsec = (expires_at % 1000) * 1000000};
        pthread_cond_timedwait(&changed, &mutex, &deadline);
    }
    pthread_mutex_unlock(&mutex);
    return NULL;
}

JNIEXPORT jboolean JNICALL
Java_local_androidrelay_companion_guard_shell_GuardPhysicalInput_acquireNative(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    if (getuid() != 2000) return JNI_FALSE;
    pthread_mutex_lock(&mutex);
    if (ever_started) { pthread_mutex_unlock(&mutex); return JNI_FALSE; }
    ever_started = 1;
    int candidate = -1, unsupported = 0;
    struct input_absinfo slots;
    for (int n = 0; n < 64; ++n) {
        char path[48], name[80] = {0};
        snprintf(path, sizeof(path), "/dev/input/event%d", n);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) continue;
        struct stat st; struct input_id id;
        unsigned char keys[(KEY_MAX + 8) / 8] = {0}, props[(INPUT_PROP_MAX + 8) / 8] = {0};
        int direct = !fstat(fd, &st) && S_ISCHR(st.st_mode) && !ioctl(fd, EVIOCGID, &id)
            && id.bustype != BUS_USB && id.bustype != BUS_BLUETOOTH && id.bustype != BUS_VIRTUAL
            && ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) >= 0 && has_bit(keys, BTN_TOUCH)
            && ioctl(fd, EVIOCGPROP(sizeof(props)), props) >= 0 && has_bit(props, INPUT_PROP_DIRECT);
        if (!direct) { close(fd); continue; }
        if (candidate >= 0 || has_bit(keys, KEY_POWER) || ioctl(fd, EVIOCGNAME(sizeof(name)), name) < 0
            || strcmp(name, "sec_touchscreen") || ioctl(fd, EVIOCGABS(ABS_MT_SLOT), &slots)
            || slots.minimum != 0 || slots.maximum >= GUARD_TOUCH_SLOTS || slots.value < 0 || slots.value > slots.maximum
            || ioctl(fd, EVIOCGABS(ABS_MT_POSITION_X), &range_x)
            || ioctl(fd, EVIOCGABS(ABS_MT_POSITION_Y), &range_y)
            || range_x.maximum <= range_x.minimum || range_y.maximum <= range_y.minimum) {
            unsupported = 1; close(fd); continue;
        }
        candidate = fd;
    }
    unsigned char down[(KEY_MAX + 8) / 8] = {0};
    int clock_id = CLOCK_MONOTONIC;
    if (unsupported || candidate < 0 || ioctl(candidate, EVIOCGKEY(sizeof(down)), down) < 0
        || has_bit(down, BTN_TOUCH) || ioctl(candidate, EVIOCSCLOCKID, &clock_id) < 0
        || ioctl(candidate, EVIOCGRAB, 1) < 0) {
        if (candidate >= 0) close(candidate);
        pthread_mutex_unlock(&mutex); return JNI_FALSE;
    }
    pthread_condattr_t attributes;
    pthread_condattr_init(&attributes);
    pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC);
    pthread_cond_init(&changed, &attributes);
    pthread_condattr_destroy(&attributes);
    if (pipe2(wake_pipe, O_CLOEXEC | O_NONBLOCK)) {
        ioctl(candidate, EVIOCGRAB, 0); close(candidate); pthread_mutex_unlock(&mutex); return JNI_FALSE;
    }
    touch_fd = candidate;
    guard_touch_reset(&parser, slots.value); expires_at = now_ms() + 3000;
    pthread_t thread;
    if (pthread_create(&thread, NULL, watchdog, NULL)) {
        close_locked(); pthread_mutex_unlock(&mutex); return JNI_FALSE;
    }
    pthread_detach(thread);
    pthread_mutex_unlock(&mutex); return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL
Java_local_androidrelay_companion_guard_shell_GuardPhysicalInput_pulseNative(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    pthread_mutex_lock(&mutex);
    if (touch_fd >= 0 && now_ms() >= expires_at) close_locked();
    int alive = touch_fd >= 0;
    if (alive) { expires_at = now_ms() + 3000; pthread_cond_broadcast(&changed); }
    pthread_mutex_unlock(&mutex); return alive ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jlongArray JNICALL
Java_local_androidrelay_companion_guard_shell_GuardPhysicalInput_nextNative(JNIEnv *env, jclass cls) {
    (void)cls;
    jlong sample[5]; int found = 0;
    pthread_mutex_lock(&mutex);
    if (touch_fd < 0 || now_ms() >= expires_at) { close_locked(); pthread_mutex_unlock(&mutex); return NULL; }
    int descriptor = touch_fd;
    int delay = (int)(expires_at - now_ms());
    struct pollfd pending[2] = {{ .fd = descriptor, .events = POLLIN }, { .fd = wake_pipe[0], .events = POLLIN }};
    pthread_mutex_unlock(&mutex);
    int ready = poll(pending, 2, delay > 0 ? delay : 1);
    pthread_mutex_lock(&mutex);
    if (touch_fd != descriptor || touch_fd < 0) { pthread_mutex_unlock(&mutex); return NULL; }
    if ((ready < 0 && errno != EINTR) || pending[0].revents & (POLLERR | POLLHUP | POLLNVAL)) close_locked();
    else if (ready > 0) for (int n = 0; n < 128 && touch_fd >= 0; ++n) {
        struct input_event event;
        ssize_t bytes = read(touch_fd, &event, sizeof(event));
        if (bytes < 0 && (errno == EAGAIN || errno == EINTR)) break;
        if (bytes != sizeof(event)) { close_locked(); break; }
        if (event.type == EV_SYN && event.code == SYN_DROPPED) { close_locked(); break; }
        if (event.type == EV_ABS) {
            if (event.code == ABS_MT_SLOT) {
                if (event.value < 0 || event.value >= GUARD_TOUCH_SLOTS) { close_locked(); break; }
                parser.slot = event.value;
            } else if (event.code == ABS_MT_TRACKING_ID) parser.slots[parser.slot].tracking = event.value;
            else if (event.code == ABS_MT_POSITION_X) parser.slots[parser.slot].x = event.value;
            else if (event.code == ABS_MT_POSITION_Y) parser.slots[parser.slot].y = event.value;
        } else if (event.type == EV_SYN && event.code == SYN_REPORT) {
            struct guard_touch_sample result;
            if (!guard_touch_frame(&parser, &result)) continue;
            sample[0] = result.action;
            sample[1] = (int64_t)event.time.tv_sec * 1000 + event.time.tv_usec / 1000;
            sample[2] = guard_touch_coordinate(result.x, range_x.minimum, range_x.maximum);
            sample[3] = guard_touch_coordinate(result.y, range_y.minimum, range_y.maximum);
            sample[4] = result.count; found = 1; break;
        }
    }
    int alive = touch_fd >= 0;
    pthread_mutex_unlock(&mutex);
    if (!alive) return NULL;
    jlongArray output = (*env)->NewLongArray(env, found ? 5 : 0);
    if (found && output) (*env)->SetLongArrayRegion(env, output, 0, 5, sample);
    return output;
}

JNIEXPORT void JNICALL
Java_local_androidrelay_companion_guard_shell_GuardPhysicalInput_closeNative(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    pthread_mutex_lock(&mutex); close_locked(); pthread_mutex_unlock(&mutex);
}
