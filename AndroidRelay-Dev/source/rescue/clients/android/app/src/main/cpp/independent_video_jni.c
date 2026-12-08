#include "relay_video.h"
#include <jni.h>
#include <stdlib.h>
#include <string.h>

typedef struct { JNIEnv *env; jobjectArray packets; jsize at; } packet_output;

typedef struct {
    JNIEnv *env;
    jobject callbacks;
    jmethodID frame, recovery;
    rv_receiver *receiver;
} receiver_owner;

static bool receive_frame(void *context, const rv_config *config, const rv_frame *frame,
                          const uint8_t *bytes, size_t size) {
    (void)config;
    receiver_owner *owner = context;
    if (!owner->env || size > 4u * 1024u * 1024u) return false;
    JNIEnv *env = owner->env;
    jbyteArray data = (*env)->NewByteArray(env, (jsize)size);
    if (!data) return false;
    (*env)->SetByteArrayRegion(env, data, 0, (jsize)size, (const jbyte *)bytes);
    jboolean accepted = (*env)->CallBooleanMethod(env, owner->callbacks, owner->frame,
        (jlong)frame->id, (jlong)frame->pts, (jboolean)frame->keyframe, data);
    (*env)->DeleteLocalRef(env, data);
    return !(*env)->ExceptionCheck(env) && accepted == JNI_TRUE;
}
static void receive_recovery(void *context, const rv_recovery *request) {
    (void)request;
    receiver_owner *owner = context;
    if (owner->env && !(*owner->env)->ExceptionCheck(owner->env))
        (*owner->env)->CallVoidMethod(owner->env, owner->callbacks, owner->recovery);
}

JNIEXPORT jlong JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_receiverCreate(JNIEnv *env, jobject self,
        jbyteArray configuration, jobject callbacks) {
    (void)self;
    if (!configuration || !callbacks) return 0;
    jsize size = (*env)->GetArrayLength(env, configuration);
    if (size < (jsize)RV_CONFIG_HEADER || size > 32768) return 0;
    jbyte *bytes = (*env)->GetByteArrayElements(env, configuration, NULL);
    if (!bytes) return 0;
    rv_config config; const uint8_t *extra; size_t extra_size;
    rv_result result = rv_config_decode((const uint8_t *)bytes, (size_t)size, &config, &extra, &extra_size);
    (*env)->ReleaseByteArrayElements(env, configuration, bytes, JNI_ABORT);
    if (result != RV_OK) return 0;
    receiver_owner *owner = calloc(1, sizeof(*owner));
    if (!owner) return 0;
    jclass klass = (*env)->GetObjectClass(env, callbacks);
    owner->frame = (*env)->GetMethodID(env, klass, "onFrame", "(JJZ[B)Z");
    owner->recovery = (*env)->GetMethodID(env, klass, "onRecovery", "()V");
    (*env)->DeleteLocalRef(env, klass);
    if (!owner->frame || !owner->recovery || (*env)->ExceptionCheck(env)) { free(owner); return 0; }
    owner->callbacks = (*env)->NewGlobalRef(env, callbacks);
    if (!owner->callbacks) { free(owner); return 0; }
    rv_limits limits = {8u * 1024u * 1024u, 4, 250, 250};
    owner->receiver = rv_receiver_create(&config, &limits, receive_frame, receive_recovery, owner);
    if (!owner->receiver) { (*env)->DeleteGlobalRef(env, owner->callbacks); free(owner); return 0; }
    return (jlong)(intptr_t)owner;
}
JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_receiverFeed(JNIEnv *env, jobject self,
        jlong handle, jbyteArray packet, jlong now) {
    (void)self;
    receiver_owner *owner = (receiver_owner *)(intptr_t)handle;
    if (!owner || !packet || now < 0) return RV_INVALID;
    jsize size = (*env)->GetArrayLength(env, packet);
    if (size <= 0 || size > 32768) return RV_INVALID;
    jbyte *bytes = (*env)->GetByteArrayElements(env, packet, NULL);
    if (!bytes) return RV_LIMIT;
    owner->env = env;
    rv_result result = rv_receiver_feed(owner->receiver, (const uint8_t *)bytes, (size_t)size, (uint64_t)now);
    owner->env = NULL;
    (*env)->ReleaseByteArrayElements(env, packet, bytes, JNI_ABORT);
    return (jint)result;
}
JNIEXPORT jint JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_receiverTick(JNIEnv *env, jobject self,
        jlong handle, jlong now, jboolean recover) {
    (void)self;
    receiver_owner *owner = (receiver_owner *)(intptr_t)handle;
    if (!owner || now < 0) return RV_INVALID;
    owner->env = env;
    rv_result result = recover ? rv_receiver_require_keyframe(owner->receiver, RV_DECODER, (uint64_t)now)
                               : rv_receiver_tick(owner->receiver, (uint64_t)now);
    owner->env = NULL;
    return (jint)result;
}
JNIEXPORT void JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_receiverDestroy(JNIEnv *env, jobject self, jlong handle) {
    (void)self;
    receiver_owner *owner = (receiver_owner *)(intptr_t)handle;
    if (!owner) return;
    rv_receiver_destroy(owner->receiver);
    (*env)->DeleteGlobalRef(env, owner->callbacks);
    free(owner);
}
JNIEXPORT jlong JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_receiverDelay(JNIEnv *env, jobject self,
        jlong handle, jlong now) {
    (void)env; (void)self;
    receiver_owner *owner = (receiver_owner *)(intptr_t)handle;
    if (!owner || now < 0) return -1;
    uint64_t next = rv_receiver_next_tick(owner->receiver);
    if (next == UINT64_MAX) return -1;
    return next > (uint64_t)now ? (jlong)(next - (uint64_t)now) : 0;
}

static bool emit_packet(void *opaque, const uint8_t *bytes, size_t size) {
    packet_output *out = opaque;
    jbyteArray packet = (*out->env)->NewByteArray(out->env, (jsize)size);
    if (!packet) return false;
    (*out->env)->SetByteArrayRegion(out->env, packet, 0, (jsize)size, (const jbyte *)bytes);
    (*out->env)->SetObjectArrayElement(out->env, out->packets, out->at++, packet);
    (*out->env)->DeleteLocalRef(out->env, packet);
    return !(*out->env)->ExceptionCheck(out->env);
}

JNIEXPORT jbyteArray JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_config(JNIEnv *env, jobject self,
        jbyteArray session, jint generation, jint width, jint height, jbyteArray extra, jint quarter_turns, jint codec) {
    (void)self;
    if (!session || !extra || (*env)->GetArrayLength(env, session) != 16 || generation <= 0 ||
        width <= 0 || height <= 0 || quarter_turns < 0 || quarter_turns > 3 || (*env)->GetArrayLength(env, extra) > 32704 ||
        (codec != RV_H264 && codec != RV_H265)) return NULL;
    rv_config config = {0};
    (*env)->GetByteArrayRegion(env, session, 0, 16, (jbyte *)config.session);
    config.stream = 1; config.generation = (uint32_t)generation; config.config_id = (uint32_t)generation;
    config.codec = (rv_codec)codec; config.width = (uint32_t)width; config.height = (uint32_t)height;
    config.quarter_turns = (uint8_t)quarter_turns;
    config.ticks_per_second = 1000000; config.max_frame_bytes = 4u * 1024u * 1024u;
    jsize count = (*env)->GetArrayLength(env, extra);
    jbyte *data = (*env)->GetByteArrayElements(env, extra, NULL);
    uint8_t *wire = malloc(RV_CONFIG_HEADER + (size_t)count);
    size_t written = 0;
    jbyteArray result = NULL;
    if (data && wire && rv_config_encode(&config, (const uint8_t *)data, (size_t)count,
            wire, RV_CONFIG_HEADER + (size_t)count, &written) == RV_OK) {
        result = (*env)->NewByteArray(env, (jsize)written);
        if (result) (*env)->SetByteArrayRegion(env, result, 0, (jsize)written, (const jbyte *)wire);
    }
    free(wire);
    if (data) (*env)->ReleaseByteArrayElements(env, extra, data, JNI_ABORT);
    return result;
}

JNIEXPORT jobjectArray JNICALL
Java_local_androidrelay_companion_relay_IndependentVideoNative_packetize(JNIEnv *env, jobject self,
        jbyteArray configuration, jlong id, jlong reference, jlong pts, jboolean keyframe, jbyteArray frame) {
    (void)self;
    if (!configuration || !frame || id <= 0 || reference < 0 || pts < 0) return NULL;
    jsize count = (*env)->GetArrayLength(env, frame), config_size = (*env)->GetArrayLength(env, configuration);
    if (count <= 0 || count > 4 * 1024 * 1024 || config_size < (jsize)RV_CONFIG_HEADER || config_size > 32768) return NULL;
    jbyte *config_wire = (*env)->GetByteArrayElements(env, configuration, NULL);
    if (!config_wire) return NULL;
    rv_config config; const uint8_t *extra; size_t extra_size;
    rv_result decoded = rv_config_decode((const uint8_t *)config_wire, (size_t)config_size, &config, &extra, &extra_size);
    (*env)->ReleaseByteArrayElements(env, configuration, config_wire, JNI_ABORT);
    if (decoded != RV_OK) return NULL;
    jbyte *bytes = (*env)->GetByteArrayElements(env, frame, NULL);
    if (!bytes) return NULL;
    const size_t mtu = 8192, payload = mtu - RV_PACKET_HEADER;
    jsize packets = (jsize)(((size_t)count + payload - 1) / payload);
    jclass klass = (*env)->FindClass(env, "[B");
    jobjectArray result = klass ? (*env)->NewObjectArray(env, packets, klass, NULL) : NULL;
    if (klass) (*env)->DeleteLocalRef(env, klass);
    uint8_t *scratch = malloc(mtu);
    packet_output output = {env, result, 0};
    rv_frame identity = {(uint64_t)id, (uint64_t)reference, (uint64_t)pts, keyframe != JNI_FALSE};
    if (!result || !scratch || rv_packetize(&config, &identity, (const uint8_t *)bytes, (size_t)count,
            scratch, mtu, emit_packet, &output) != RV_OK) result = NULL;
    free(scratch);
    (*env)->ReleaseByteArrayElements(env, frame, bytes, JNI_ABORT);
    return result;
}
