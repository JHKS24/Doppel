#ifndef RELAY_VIDEO_H
#define RELAY_VIDEO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RV_VERSION 1u
#define RV_CONFIG_HEADER 64u
#define RV_PACKET_HEADER 80u
#define RV_RECOVERY_BYTES 48u
#define RV_MAX_FRAME (16u * 1024u * 1024u)
#define RV_MAX_CODEC_CONFIG 65536u
#define RV_MAX_FRAGMENTS 16384u
#define RV_MAX_INFLIGHT 32u

typedef enum { RV_OK, RV_INVALID, RV_STALE, RV_DUPLICATE, RV_LIMIT, RV_REJECTED, RV_NOMEM } rv_result;
typedef enum { RV_H264 = 1, RV_H265 = 2, RV_AV1 = 3 } rv_codec;
typedef enum { RV_START = 1, RV_LOSS, RV_CAPACITY, RV_CONFLICT, RV_DECODER } rv_recovery_reason;

typedef struct {
    uint8_t session[16];
    uint32_t stream, generation, config_id;
    rv_codec codec;
    uint8_t quarter_turns;
    uint32_t width, height, ticks_per_second, max_frame_bytes;
} rv_config;

typedef struct { uint64_t id, reference, pts; bool keyframe; } rv_frame;
typedef struct { rv_config config; uint64_t after_frame; rv_recovery_reason reason; } rv_recovery;

rv_result rv_config_encode(const rv_config *, const uint8_t *codec_private, size_t private_bytes,
                           uint8_t *out, size_t capacity, size_t *written);
rv_result rv_config_decode(const uint8_t *, size_t, rv_config *, const uint8_t **private_out, size_t *private_bytes);
rv_result rv_recovery_encode(const rv_recovery *, uint8_t out[RV_RECOVERY_BYTES]);
rv_result rv_recovery_decode(const uint8_t *, size_t, const rv_config *expected, rv_recovery *);

typedef bool (*rv_packet_sink)(void *, const uint8_t *, size_t);
rv_result rv_packet_validate_v1(const uint8_t *, size_t, const uint8_t session[16],
                              uint32_t stream, uint32_t maximum_frame);
rv_result rv_packetize(const rv_config *, const rv_frame *, const uint8_t *, size_t,
                       uint8_t *scratch, size_t mtu, rv_packet_sink, void *);

typedef struct {
    size_t memory_budget;
    uint32_t max_inflight;
    uint64_t frame_ttl_ms;
    uint64_t recovery_interval_ms;
} rv_limits;
typedef struct rv_receiver rv_receiver;
typedef bool (*rv_frame_sink)(void *, const rv_config *, const rv_frame *, const uint8_t *, size_t);
typedef void (*rv_recovery_sink)(void *, const rv_recovery *);

rv_receiver *rv_receiver_create(const rv_config *, const rv_limits *, rv_frame_sink, rv_recovery_sink, void *);
void rv_receiver_destroy(rv_receiver *);
rv_result rv_receiver_set_keyframe_ttl(rv_receiver *, uint64_t ttl_ms);
rv_result rv_receiver_set_keyframe_completion_budget(rv_receiver *);
rv_result rv_receiver_set_frame_ttl(rv_receiver *, uint64_t ttl_ms);
rv_result rv_receiver_reset(rv_receiver *, const rv_config *, uint64_t now_ms);
rv_result rv_receiver_feed(rv_receiver *, const uint8_t *, size_t, uint64_t now_ms);
rv_result rv_receiver_tick(rv_receiver *, uint64_t now_ms);
uint64_t rv_receiver_next_tick(const rv_receiver *);
rv_result rv_receiver_require_keyframe(rv_receiver *, rv_recovery_reason, uint64_t now_ms);
size_t rv_receiver_memory(const rv_receiver *);
uint32_t rv_receiver_inflight(const rv_receiver *);
bool rv_receiver_needs_keyframe(const rv_receiver *);
uint64_t rv_receiver_last_frame(const rv_receiver *);

#ifdef __cplusplus
}
#endif
#endif
