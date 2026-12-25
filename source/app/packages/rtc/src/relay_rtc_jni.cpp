#include "relay_rtc.h"
#include <jni.h>
#include <memory>
#include <string>
#include <vector>

namespace {
struct Owner { JavaVM *vm; jobject object; jmethodID callback; ar_rtc_handle *peer = nullptr; };
void callback(void *opaque, int event, int lane, const char *first, const char *second,
              const uint8_t *bytes, size_t size, uint64_t value) {
    auto owner = static_cast<Owner *>(opaque);
    JNIEnv *env = nullptr;
    if (owner->vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        if (owner->vm->AttachCurrentThread(&env, nullptr) != JNI_OK) return;
        struct Attachment {
            JavaVM *vm;
            ~Attachment() { vm->DetachCurrentThread(); }
        };
        thread_local Attachment attachment{owner->vm};
    }
    if (env->PushLocalFrame(4) == JNI_OK) {
        auto a = env->NewStringUTF(first);
        auto b = env->NewStringUTF(second);
        auto data = env->NewByteArray(jsize(size));
        if (data && size) env->SetByteArrayRegion(data, 0, jsize(size), reinterpret_cast<const jbyte *>(bytes));
        if (!env->ExceptionCheck()) env->CallVoidMethod(owner->object, owner->callback, event, lane, a, b, data, jlong(value));
        if (env->ExceptionCheck()) env->ExceptionClear();
        env->PopLocalFrame(nullptr);
    }
}
std::string string(JNIEnv *env, jstring value) {
    if (!value) return {};
    const char *bytes = env->GetStringUTFChars(value, nullptr);
    if (!bytes) return {};
    std::string result(bytes);
    env->ReleaseStringUTFChars(value, bytes);
    return result;
}
Owner *owner(jlong handle) { return reinterpret_cast<Owner *>(handle); }
}
static jlong createPeer(JNIEnv *env, jobject object, int profile) {
    auto value = std::make_unique<Owner>();
    env->GetJavaVM(&value->vm);
    value->object = env->NewGlobalRef(object);
    auto klass = env->GetObjectClass(object);
    value->callback = env->GetMethodID(klass, "onNativeEvent", "(IILjava/lang/String;Ljava/lang/String;[BJ)V");
    env->DeleteLocalRef(klass);
    if (!value->object || !value->callback) return 0;
    const char *servers[] = {"stun:stun.cloudflare.com:3478"};
    value->peer = ar_rtc_create_profile_v1(0, servers, 1, profile, callback, value.get());
    if (!value->peer) { env->DeleteGlobalRef(value->object); return 0; }
    return reinterpret_cast<jlong>(value.release());
}
extern "C" JNIEXPORT jlong JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeCreate(JNIEnv *env, jobject object) {
    return createPeer(env, object, AR_RTC_ASSOCIATION_LEGACY);
}
extern "C" JNIEXPORT jlong JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeCreateProfile(JNIEnv *env, jobject object, jint profile) {
    if (profile < AR_RTC_ASSOCIATION_LEGACY || profile > AR_RTC_ASSOCIATION_VIDEO_EXPIRING_V1) return 0;
    return createPeer(env, object, profile);
}
extern "C" JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeStart(JNIEnv *, jobject, jlong handle) {
    return handle ? ar_rtc_start(owner(handle)->peer) : -1;
}
extern "C" JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeDescription(JNIEnv *env, jobject, jlong handle, jstring sdp, jstring type) {
    return handle ? ar_rtc_set_description(owner(handle)->peer, string(env, sdp).c_str(), string(env, type).c_str()) : -1;
}
extern "C" JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeCandidate(JNIEnv *env, jobject, jlong handle, jstring candidate, jstring mid) {
    return handle ? ar_rtc_add_candidate(owner(handle)->peer, string(env, candidate).c_str(), string(env, mid).c_str()) : -1;
}
extern "C" JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeBufferedAmount(JNIEnv *, jobject, jlong handle, jint lane) {
    return handle ? ar_rtc_buffered_amount(owner(handle)->peer, lane) : -1;
}
extern "C" JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeSend(JNIEnv *env, jobject, jlong handle, jint lane, jbyteArray data) {
    if (!handle || !data) return -1;
    const auto size = env->GetArrayLength(data);
    if (size <= 0 || size > 65536) return -2;
    std::vector<uint8_t> copy(size);
    env->GetByteArrayRegion(data, 0, size, reinterpret_cast<jbyte *>(copy.data()));
    return ar_rtc_send(owner(handle)->peer, lane, copy.data(), copy.size());
}
extern "C" JNIEXPORT jlongArray JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeStatistics(JNIEnv *env, jobject, jlong handle) {
    ar_rtc_statistics stats{};
    if (!handle || ar_rtc_get_statistics(owner(handle)->peer, &stats)) return nullptr;
    jlong values[] = {stats.state, stats.local_candidate_type, stats.remote_candidate_type, stats.udp,
                     stats.rtt_milliseconds, jlong(stats.bytes_sent), jlong(stats.bytes_received)};
    auto array = env->NewLongArray(7);
    if (array) env->SetLongArrayRegion(array, 0, 7, values);
    return array;
}
extern "C" JNIEXPORT jlongArray JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeSendMetrics(JNIEnv *env, jobject, jlong handle, jint lane) {
    ar_rtc_send_metrics_v1 metrics{};
    if (!handle || ar_rtc_get_send_metrics_v1(owner(handle)->peer, lane, &metrics)) return nullptr;
    jlong values[] = {1, jlong(metrics.accepted_count), jlong(metrics.immediate_count),
        jlong(metrics.buffered_count), jlong(metrics.queue_full_count), jlong(metrics.unavailable_count),
        jlong(metrics.last_started_ns), jlong(metrics.last_completed_ns), jlong(metrics.last_size),
        jlong(metrics.last_mutex_wait_ns), jlong(metrics.max_mutex_wait_ns),
        jlong(metrics.last_library_send_ns), jlong(metrics.max_library_send_ns),
        jlong(metrics.last_buffered_before), jlong(metrics.last_buffered_after), jlong(metrics.last_result)};
    auto array = env->NewLongArray(16);
    if (array) env->SetLongArrayRegion(array, 0, 16, values);
    return array;
}
extern "C" JNIEXPORT jlongArray JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeReceiveMetrics(JNIEnv *env, jobject, jlong handle, jint lane) {
    ar_rtc_receive_metrics_v1 metrics{};
    if (!handle || ar_rtc_get_receive_metrics_v1(owner(handle)->peer, lane, &metrics)) return nullptr;
    jlong values[] = {1, jlong(metrics.callback_count), jlong(metrics.bytes_received), jlong(metrics.last_callback_ns)};
    auto array = env->NewLongArray(4);
    if (array) env->SetLongArrayRegion(array, 0, 4, values);
    return array;
}
extern "C" JNIEXPORT jlongArray JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeSctpProcessMetrics(JNIEnv *env, jobject, jlong handle) {
    ar_rtc_sctp_process_metrics_v1 metrics{};
    if (!handle || ar_rtc_get_sctp_process_metrics_v1(owner(handle)->peer, &metrics)) return nullptr;
    jlong values[] = {1, jlong(metrics.t3_data_timeouts_total), jlong(metrics.retransmitted_data_chunks_total),
        jlong(metrics.fast_retransmitted_data_chunks_total), metrics.default_min_rto_ms,
        metrics.default_initial_rto_ms, jlong(metrics.sampled_at_ns)};
    auto array = env->NewLongArray(7);
    if (array) env->SetLongArrayRegion(array, 0, 7, values);
    return array;
}
extern "C" JNIEXPORT void JNICALL
Java_local_androidrelay_companion_relay_RelayNativePeer_nativeClose(JNIEnv *env, jobject, jlong handle) {
    if (!handle) return;
    std::unique_ptr<Owner> value(owner(handle));
    ar_rtc_destroy(value->peer);
    env->DeleteGlobalRef(value->object);
}
