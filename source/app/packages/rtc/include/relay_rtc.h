#ifndef ANDROID_RELAY_RTC_H
#define ANDROID_RELAY_RTC_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ar_rtc_handle ar_rtc_handle;
enum ar_rtc_event {
    AR_RTC_DESCRIPTION = 1, AR_RTC_CANDIDATE = 2, AR_RTC_STATE = 3,
    AR_RTC_OPEN = 4, AR_RTC_BINARY = 5, AR_RTC_CLOSED = 6, AR_RTC_ERROR = 7, AR_RTC_BUFFERED_LOW = 8
};
enum ar_rtc_lane {
    AR_RTC_CONTROL = 0, AR_RTC_BULK = 1, AR_RTC_MOTION = 2, AR_RTC_STREAM = 3
};
enum ar_rtc_association_profile {
    AR_RTC_ASSOCIATION_LEGACY = 0,
    AR_RTC_ASSOCIATION_CONTROL_V1 = 1,
    AR_RTC_ASSOCIATION_VIDEO_V1 = 2,
    AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1 = 3
};
typedef void (*ar_rtc_callback)(void *context, int event, int lane,
    const char *first, const char *second, const uint8_t *bytes, size_t size, uint64_t value);

typedef struct ar_rtc_statistics {
    int state;
    int local_candidate_type;
    int remote_candidate_type;
    int udp;
    int64_t rtt_milliseconds;
    uint64_t bytes_sent;
    uint64_t bytes_received;
} ar_rtc_statistics;

typedef struct ar_rtc_send_metrics_v1 {
    uint64_t accepted_count, immediate_count, buffered_count;
    uint64_t queue_full_count, unavailable_count;
    uint64_t last_started_ns, last_completed_ns, last_size;
    uint64_t last_mutex_wait_ns, max_mutex_wait_ns;
    uint64_t last_library_send_ns, max_library_send_ns;
    uint64_t last_buffered_before, last_buffered_after;
    int64_t last_result;
} ar_rtc_send_metrics_v1;

typedef struct ar_rtc_receive_metrics_v1 {
    uint64_t callback_count, bytes_received, last_callback_ns;
} ar_rtc_receive_metrics_v1;

typedef struct ar_rtc_sctp_process_metrics_v1 {
    uint64_t sampled_at_ns;
    uint64_t t3_data_timeouts_total;
    uint64_t retransmitted_data_chunks_total;
    uint64_t fast_retransmitted_data_chunks_total;
    uint32_t default_min_rto_ms;
    uint32_t default_initial_rto_ms;
} ar_rtc_sctp_process_metrics_v1;

ar_rtc_handle *ar_rtc_create(int offerer, const char *const *ice_servers, int server_count,
    ar_rtc_callback callback, void *context);
ar_rtc_handle *ar_rtc_create_profile_v1(int offerer, const char *const *ice_servers,
    int server_count, int profile, ar_rtc_callback callback, void *context);
int ar_rtc_profile_owns_lane_v1(int profile, int lane);
int ar_rtc_start(ar_rtc_handle *handle);
int ar_rtc_set_description(ar_rtc_handle *handle, const char *sdp, const char *type);
int ar_rtc_add_candidate(ar_rtc_handle *handle, const char *candidate, const char *mid);
int ar_rtc_send(ar_rtc_handle *handle, int lane, const uint8_t *bytes, size_t size);
int ar_rtc_buffered_amount(ar_rtc_handle *handle, int lane);
int ar_rtc_get_statistics(ar_rtc_handle *handle, ar_rtc_statistics *statistics);
int ar_rtc_get_send_metrics_v1(ar_rtc_handle *handle, int lane, ar_rtc_send_metrics_v1 *metrics);
int ar_rtc_get_receive_metrics_v1(ar_rtc_handle *handle, int lane, ar_rtc_receive_metrics_v1 *metrics);
int ar_rtc_get_sctp_process_metrics_v1(ar_rtc_handle *handle, ar_rtc_sctp_process_metrics_v1 *metrics);
void ar_rtc_destroy(ar_rtc_handle *handle);

#ifdef __cplusplus
}
#endif
#endif
