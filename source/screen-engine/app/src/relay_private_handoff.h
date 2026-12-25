#ifndef SC_RELAY_PRIVATE_HANDOFF_H
#define SC_RELAY_PRIVATE_HANDOFF_H
#include <errno.h>
#include <stdbool.h>
#include <stdlib.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "util/binary.h"
#include "util/net_intr.h"
#include "util/relay_unlock.h"
#include "util/tick.h"

static char relay_nonces[3][65];
static unsigned relay_lane_count = 2;
static bool relay_audio_only;
static bool relay_video_only;
static bool relay_private_initialized;
static const char *relay_operation(unsigned lane) {
    if (relay_audio_only) return "audioStart";
    if (lane == 0) return "screenStart";
    return relay_lane_count == 3 && lane == 1 ? "audioStart" : "screenControl";
}
static bool relay_private_enabled;

static bool relay_private_read(void *buffer, size_t length, sc_tick deadline) {
    size_t offset = 0;
    while (offset < length) {
        sc_tick remaining = deadline - sc_tick_now();
        if (remaining <= 0) return false;
        struct pollfd fd = {.fd = STDIN_FILENO, .events = POLLIN};
        int result = poll(&fd, 1, (int) (remaining / SC_TICK_FROM_MS(1)) + 1);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0 || !(fd.revents & POLLIN)) return false;
        ssize_t count = read(STDIN_FILENO, (char *) buffer + offset, length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return false;
        offset += count;
    }
    return true;
}

static bool relay_private_parse(const char *json, unsigned lane) {
    const char *prefix = "{\"expiresAfterMs\":5000,\"nonce\":\"";
    size_t start = strlen(prefix);
    if (strncmp(json, prefix, start) || strlen(json) < start + 64) return false;
    for (unsigned i = 0; i < 64; ++i) {
        char c = json[start + i];
        if (!(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f')) return false;
    }
    char expected[256];
    snprintf(expected, sizeof(expected),
        "{\"expiresAfterMs\":5000,\"nonce\":\"%.64s\",\"operation\":\"%s\",\"type\":\"helperHandoff\",\"version\":2}",
        json + start, relay_operation(lane));
    bool matched = !strcmp(json, expected);
    sc_unlock_wipe(expected, sizeof(expected));
    if (!matched) return false;
    memcpy(relay_nonces[lane], json + start, 64);
    relay_nonces[lane][64] = 0;
    return true;
}

static bool relay_private_init(void) {
    if (relay_private_initialized) return true;
    const char *profile = getenv("ANDROID_RELAY_GATEWAY_PROFILE");
    relay_audio_only = profile && !strcmp(profile, "audio");
    relay_video_only = profile && !strcmp(profile, "screenViewOnly");
    relay_lane_count = relay_audio_only || relay_video_only ? 1 : (profile && !strcmp(profile, "screenAudio") ? 3 : 2);
    const char *flag = getenv("ANDROID_RELAY_PRIVATE_HANDOFF");
    relay_private_enabled = flag && !strcmp(flag, "1");
    if (!relay_private_enabled) return true;
    sc_tick deadline = sc_tick_now() + SC_TICK_FROM_MS(5000);
    for (unsigned lane = 0; lane < relay_lane_count; ++lane) {
        uint8_t header[4]; char json[4097];
        if (!relay_private_read(header, sizeof(header), deadline)) return false;
        uint32_t size = sc_read32be(header);
        bool parsed = size && size <= 4096 && relay_private_read(json, size, deadline);
        if (parsed) { json[size] = 0; parsed = strlen(json) == size && relay_private_parse(json, lane); }
        sc_unlock_wipe(json, sizeof(json));
        if (!parsed) return false;
    }
    relay_private_initialized = true;
    return true;
}

static bool relay_private_options_match(bool video, bool audio, bool control) {
    if (relay_audio_only) return !video && audio && !control;
    if (relay_video_only) return video && !audio && !control;
    return video && control && audio == (relay_lane_count == 3);
}

static bool relay_private_authenticate(struct sc_intr *intr, sc_socket socket, unsigned lane) {
    if (!relay_private_enabled) return true;
    if (lane >= relay_lane_count || !relay_nonces[lane][0]) return false;
    char json[256]; uint8_t header[4];
    int length = snprintf(json, sizeof(json),
        "{\"nonce\":\"%s\",\"operation\":\"%s\",\"type\":\"helperAuthenticate\"}",
        relay_nonces[lane], relay_operation(lane));
    sc_write32be(header, length);
    bool sent = net_send_all_intr(intr, socket, header, 4) == 4
        && net_send_all_intr(intr, socket, json, length) == length;
    sc_unlock_wipe(json, sizeof(json));
    if (!sent || net_recv_all_intr(intr, socket, header, 4) != 4) return false;
    uint32_t count = sc_read32be(header);
    const char *success = "{\"ok\":true,\"type\":\"helperResult\"}";
    if (count != strlen(success) || net_recv_all_intr(intr, socket, json, count) != count) return false;
    json[count] = 0;
    if (strcmp(json, success)) return false;
    sc_unlock_wipe(relay_nonces[lane], sizeof(relay_nonces[lane]));
    return true;
}
#endif
