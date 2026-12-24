#include "relay_rtc.h"
#include <rtc/rtc.hpp>
#include <usrsctp.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <atomic>
#include <condition_variable>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>

namespace {
constexpr size_t maximumMessage = 64 * 1024;
constexpr std::array<const char *, 4> labels = {
    "ar-control-v1", "ar-bulk-v1", "ar-motion-v1", "ar-stream-v1"
};
constexpr std::array<size_t, 4> queueLimits = {64 * 1024, 128 * 1024, 4 * 1024, 64 * 1024};
constexpr size_t sctpSendBufferSize = 128 * 1024;
static_assert(sctpSendBufferSize >= 2 * maximumMessage);

bool ownsLane(int profile, int lane) {
    if (lane < 0 || lane > 3) return false;
    switch (profile) {
        case AR_RTC_ASSOCIATION_LEGACY: return true;
        case AR_RTC_ASSOCIATION_CONTROL_V1: return lane != AR_RTC_STREAM;
        case AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1:
        case AR_RTC_ASSOCIATION_VIDEO_V1: return lane == AR_RTC_STREAM;
        default: return false;
    }
}
const char *profileProtocol(int profile) {
    switch (profile) {
        case AR_RTC_ASSOCIATION_CONTROL_V1: return "android-relay-control-association-v1";
        case AR_RTC_ASSOCIATION_VIDEO_V1: return "android-relay-video-association-v1";
        case AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1: return "android-relay-video-expiring-100ms-v1";
        default: return "android-relay-e2e-v1";
    }
}
uint64_t monotonicNs() {
    return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count());
}

struct State : std::enable_shared_from_this<State> {
    std::shared_ptr<rtc::PeerConnection> peer;
    std::array<std::shared_ptr<rtc::DataChannel>, 4> channels;
    ar_rtc_callback callback;
    void *context;
    bool offerer;
    const int profile;
    bool started = false;
    std::mutex mutex;
    std::mutex sendMutex;
    std::mutex metricsMutex;
    std::array<ar_rtc_send_metrics_v1, 4> sendMetrics{};
    std::array<ar_rtc_receive_metrics_v1, 4> receiveMetrics{};
    std::condition_variable callbackFinished;
    bool closing = false;
    unsigned callbacks = 0;
    std::array<bool, 4> opened{};

    State(ar_rtc_callback cb, void *ctx, bool offer, int role) : callback(cb), context(ctx), offerer(offer), profile(role) {}

    void emit(int event, int lane = -1, const std::string &first = {},
              const std::string &second = {}, const uint8_t *bytes = nullptr,
              size_t size = 0, uint64_t value = 0) {
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (closing) return;
            if (event == AR_RTC_OPEN) {
                if (lane < 0 || lane >= int(opened.size()) || opened[lane]) return;
                opened[lane] = true;
            }
            ++callbacks;
        }
        callback(context, event, lane, first.c_str(), second.c_str(), bytes, size, value);
        {
            std::lock_guard<std::mutex> lock(mutex);
            --callbacks;
            callbackFinished.notify_all();
        }
    }

    void attach(const std::shared_ptr<rtc::DataChannel> &channel) {
        int lane = -1;
        for (int index = 0; index < 4; ++index) {
            if (channel->label() == labels[index]) lane = index;
        }
        if (!ownsLane(profile, lane) || channel->protocol() != profileProtocol(profile)) {
            channel->close(); return;
        }
        const auto reliability = channel->reliability();
        const bool reliable = !reliability.maxPacketLifeTime && !reliability.maxRetransmits;
        const bool expiringVideo = profile == AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1;
        if ((expiringVideo && (!reliability.unordered || reliability.maxRetransmits ||
                reliability.maxPacketLifeTime != std::chrono::milliseconds(100))) ||
            (!expiringVideo && ((lane == AR_RTC_MOTION && (!reliability.unordered || reliable)) ||
            (lane != AR_RTC_MOTION && (reliability.unordered || !reliable))))) {
            channel->close(); return;
        }
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (closing || channels[lane]) { channel->close(); return; }
            channels[lane] = channel;
        }
        std::weak_ptr<State> weak = shared_from_this();
        channel->setBufferedAmountLowThreshold(0);
        channel->onBufferedAmountLow([weak, lane] {
            if (auto self = weak.lock()) self->emit(AR_RTC_BUFFERED_LOW, lane);
        });
        channel->onOpen([weak, lane] { if (auto self = weak.lock()) self->emit(AR_RTC_OPEN, lane); });
        channel->onClosed([weak, lane] { if (auto self = weak.lock()) self->emit(AR_RTC_CLOSED, lane); });
        channel->onError([weak, lane](std::string) {
            if (auto self = weak.lock()) self->emit(AR_RTC_ERROR, lane, "channel_error");
        });
        channel->onMessage([weak, lane](rtc::binary bytes) {
            if (auto self = weak.lock()) {
                if (bytes.empty() || bytes.size() > maximumMessage) {
                    self->emit(AR_RTC_ERROR, lane, "invalid_frame_size"); return;
                }
                {
                    std::lock_guard<std::mutex> lock(self->metricsMutex);
                    auto &metrics = self->receiveMetrics[lane];
                    ++metrics.callback_count;
                    metrics.bytes_received += bytes.size();
                    metrics.last_callback_ns = monotonicNs();
                }
                self->emit(AR_RTC_BINARY, lane, {}, {},
                    reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size());
            }
        }, [weak, lane](std::string) {
            if (auto self = weak.lock()) self->emit(AR_RTC_ERROR, lane, "text_frame_rejected");
        });
        if (channel->isOpen()) emit(AR_RTC_OPEN, lane);
    }

    void wire() {
        std::weak_ptr<State> weak = shared_from_this();
        peer->onLocalDescription([weak](rtc::Description value) {
            if (auto self = weak.lock()) self->emit(AR_RTC_DESCRIPTION, -1, std::string(value), value.typeString());
        });
        peer->onLocalCandidate([weak](rtc::Candidate value) {
            if (auto self = weak.lock()) self->emit(AR_RTC_CANDIDATE, -1, std::string(value), value.mid());
        });
        peer->onStateChange([weak](rtc::PeerConnection::State value) {
            if (auto self = weak.lock()) self->emit(AR_RTC_STATE, -1, {}, {}, nullptr, 0, uint64_t(value));
        });
        peer->onDataChannel([weak](std::shared_ptr<rtc::DataChannel> channel) {
            if (auto self = weak.lock()) self->attach(channel);
            else channel->close();
        });
    }

    void close() {
        {
            std::unique_lock<std::mutex> lock(mutex);
            closing = true;
            callbackFinished.wait(lock, [&] { return callbacks == 0; });
        }
        peer->resetCallbacks();
        for (auto &channel : channels) {
            if (channel) { channel->resetCallbacks(); channel->close(); }
            channel.reset();
        }
        peer->close();
        peer.reset();
    }
};
}

struct ar_rtc_handle { std::shared_ptr<State> state; };

extern "C" ar_rtc_handle *ar_rtc_create(int offerer, const char *const *servers, int count,
    ar_rtc_callback callback, void *context) {
    return ar_rtc_create_profile_v1(offerer, servers, count, AR_RTC_ASSOCIATION_LEGACY, callback, context);
}

extern "C" int ar_rtc_profile_owns_lane_v1(int profile, int lane) {
    return ownsLane(profile, lane) ? 1 : 0;
}

extern "C" ar_rtc_handle *ar_rtc_create_profile_v1(int offerer, const char *const *servers,
    int count, int profile, ar_rtc_callback callback, void *context) {
    if (profile < AR_RTC_ASSOCIATION_LEGACY || profile > AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1 ||
        !callback || count < 0 || count > 8 || (count > 0 && !servers)) return nullptr;
    try {
        static std::once_flag defaults;
        std::call_once(defaults, [] {
            rtc::InitLogger(rtc::LogLevel::None);
            rtc::SctpSettings settings;
            settings.sendBufferSize = sctpSendBufferSize;
            rtc::SetSctpSettings(settings);
        });
        rtc::Configuration configuration;
        configuration.disableAutoNegotiation = true;
        configuration.disableFingerprintVerification = false;
        configuration.enableIceTcp = false;
        configuration.mtu = 1200;
        configuration.maxMessageSize = maximumMessage;
        for (int index = 0; index < count; ++index) {
            if (!servers[index] || strnlen(servers[index], 4097) > 4096) return nullptr;
            configuration.iceServers.emplace_back(servers[index]);
        }
        auto state = std::make_shared<State>(callback, context, offerer != 0, profile);
        state->peer = std::make_shared<rtc::PeerConnection>(configuration);
        state->wire();
        return new ar_rtc_handle{std::move(state)};
    } catch (...) { return nullptr; }
}

extern "C" int ar_rtc_start(ar_rtc_handle *handle) {
    if (!handle) return -1;
    try {
        auto self = handle->state;
        if (self->started) return -2;
        self->started = true;
        if (self->offerer) {
            for (int lane = 0; lane < 4; ++lane) {
                if (!ownsLane(self->profile, lane)) continue;
                rtc::DataChannelInit options;
                options.protocol = profileProtocol(self->profile);
                if (self->profile == AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1) {
                    options.reliability.unordered = true;
                    options.reliability.maxPacketLifeTime = std::chrono::milliseconds(100);
                } else if (lane == AR_RTC_MOTION) {
                    options.reliability.unordered = true;
                    options.reliability.maxRetransmits = 0;
                }
                self->attach(self->peer->createDataChannel(labels[lane], options));
            }
            self->peer->setLocalDescription(rtc::Description::Type::Offer);
        }
        return 0;
    } catch (...) { return -2; }
}

extern "C" int ar_rtc_set_description(ar_rtc_handle *handle, const char *sdp, const char *type) {
    if (!handle || !sdp || !type || strnlen(sdp, 65537) > 65536 ||
        (std::strcmp(type, "offer") != 0 && std::strcmp(type, "answer") != 0)) return -2;
    try {
        auto self = handle->state;
        if ((self->offerer && std::strcmp(type, "answer") != 0) ||
            (!self->offerer && std::strcmp(type, "offer") != 0)) return -2;
        self->peer->setRemoteDescription(rtc::Description(sdp, type));
        if (!self->offerer) self->peer->setLocalDescription(rtc::Description::Type::Answer);
        return 0;
    } catch (...) { return -2; }
}

extern "C" int ar_rtc_add_candidate(ar_rtc_handle *handle, const char *candidate, const char *mid) {
    if (!handle || !candidate || !mid || strnlen(candidate, 4097) > 4096 || strnlen(mid, 65) > 64) return -2;
    try { handle->state->peer->addRemoteCandidate(rtc::Candidate(candidate, mid)); return 0; }
    catch (...) { return -2; }
}

namespace {
void recordSend(const std::shared_ptr<State> &self, int lane,
                const ar_rtc_send_metrics_v1 &sample, bool immediate) {
    try {
        std::lock_guard<std::mutex> lock(self->metricsMutex);
        auto &metrics = self->sendMetrics[lane];
        const auto previous = metrics;
        metrics = sample;
        metrics.accepted_count = previous.accepted_count + (sample.last_result == 0);
        metrics.immediate_count = previous.immediate_count + (sample.last_result == 0 && immediate);
        metrics.buffered_count = previous.buffered_count + (sample.last_result == 0 && !immediate);
        metrics.queue_full_count = previous.queue_full_count + (sample.last_result == -3);
        metrics.unavailable_count = previous.unavailable_count + (sample.last_result == -1);
        metrics.max_mutex_wait_ns = std::max(previous.max_mutex_wait_ns, sample.last_mutex_wait_ns);
        metrics.max_library_send_ns = std::max(previous.max_library_send_ns, sample.last_library_send_ns);
    } catch (...) {}
}
}
extern "C" int ar_rtc_send(ar_rtc_handle *handle, int lane, const uint8_t *bytes, size_t size) {
    if (!handle || lane < 0 || lane > 3 || !bytes || size == 0 || size > maximumMessage) return -2;
    auto self = handle->state;
    if (!ownsLane(self->profile, lane)) return -2;
    ar_rtc_send_metrics_v1 sample{};
    sample.last_started_ns = monotonicNs();
    sample.last_size = size;
    sample.last_result = -1;
    bool immediate = false;
    try {
        std::shared_ptr<rtc::DataChannel> channel;
        { std::lock_guard<std::mutex> lock(self->mutex); channel = self->channels[lane]; }
        if (channel && channel->isOpen()) {
            const auto waiting = monotonicNs();
            std::lock_guard<std::mutex> lock(self->sendMutex);
            sample.last_mutex_wait_ns = monotonicNs() - waiting;
            sample.last_buffered_before = channel->bufferedAmount();
            sample.last_buffered_after = sample.last_buffered_before;
            if (sample.last_buffered_before + size > queueLimits[lane]) {
                sample.last_result = -3;
            } else {
                const auto sending = monotonicNs();
                immediate = channel->send(reinterpret_cast<const std::byte *>(bytes), size);
                sample.last_library_send_ns = monotonicNs() - sending;
                sample.last_result = 0;
                try { sample.last_buffered_after = channel->bufferedAmount(); } catch (...) {}
            }
        }
    } catch (...) { sample.last_result = -1; }
    sample.last_completed_ns = monotonicNs();
    recordSend(self, lane, sample, immediate);
    return int(sample.last_result);
}

extern "C" int ar_rtc_get_send_metrics_v1(ar_rtc_handle *handle, int lane, ar_rtc_send_metrics_v1 *result) {
    if (!handle || !result || lane < 0 || lane > 3) return -1;
    try {
        std::lock_guard<std::mutex> lock(handle->state->metricsMutex);
        *result = handle->state->sendMetrics[lane];
        return 0;
    } catch (...) { return -1; }
}

extern "C" int ar_rtc_get_receive_metrics_v1(ar_rtc_handle *handle, int lane, ar_rtc_receive_metrics_v1 *result) {
    if (!handle || !result || lane < 0 || lane > 3) return -1;
    try {
        std::lock_guard<std::mutex> lock(handle->state->metricsMutex);
        *result = handle->state->receiveMetrics[lane];
        return 0;
    } catch (...) { return -1; }
}

extern "C" int ar_rtc_get_sctp_process_metrics_v1(ar_rtc_handle *handle, ar_rtc_sctp_process_metrics_v1 *result) {
    if (!handle || !result) return -1;
    struct sctpstat stats{};
    usrsctp_get_stat(&stats);
    *result = {};
    result->sampled_at_ns = monotonicNs();
    result->t3_data_timeouts_total = stats.sctps_timodata;
    result->retransmitted_data_chunks_total = stats.sctps_sendretransdata;
    result->fast_retransmitted_data_chunks_total = stats.sctps_sendfastretrans;
    result->default_min_rto_ms = usrsctp_sysctl_get_sctp_rto_min_default();
    result->default_initial_rto_ms = usrsctp_sysctl_get_sctp_rto_initial_default();
    return 0;
}

extern "C" int ar_rtc_buffered_amount(ar_rtc_handle *handle, int lane) {
    if (!handle || lane < 0 || lane > 3) return -1;
    try {
        std::shared_ptr<rtc::DataChannel> channel;
        { std::lock_guard<std::mutex> lock(handle->state->mutex); channel = handle->state->channels[lane]; }
        return channel ? int(channel->bufferedAmount()) : -1;
    } catch (...) { return -1; }
}

extern "C" int ar_rtc_get_statistics(ar_rtc_handle *handle, ar_rtc_statistics *result) {
    if (!handle || !result) return -1;
    try {
        auto peer = handle->state->peer;
        *result = {};
        result->state = int(peer->state());
        const auto rtt = peer->rtt();
        result->rtt_milliseconds = rtt ? rtt->count() : -1;
        result->bytes_sent = peer->bytesSent();
        result->bytes_received = peer->bytesReceived();
        rtc::Candidate local, remote;
        if (peer->getSelectedCandidatePair(&local, &remote)) {
            result->local_candidate_type = int(local.type());
            result->remote_candidate_type = int(remote.type());
            result->udp = local.transportType() == rtc::Candidate::TransportType::Udp &&
                remote.transportType() == rtc::Candidate::TransportType::Udp;
        }
        return 0;
    } catch (...) { return -1; }
}

extern "C" void ar_rtc_destroy(ar_rtc_handle *handle) {
    if (!handle) return;
    handle->state->close();
    delete handle;
}
