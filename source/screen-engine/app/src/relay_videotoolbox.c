#include "relay_videotoolbox.h"

#include <errno.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#ifdef __APPLE__
#include <CoreVideo/CoreVideo.h>
#endif

static enum AVPixelFormat
sc_relay_video_software_format(const enum AVPixelFormat *formats) {
    for (const enum AVPixelFormat *p = formats; *p != AV_PIX_FMT_NONE; ++p) {
        const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(*p);
        if (desc && !(desc->flags & AV_PIX_FMT_FLAG_HWACCEL)) {
            return *p;
        }
    }
    return AV_PIX_FMT_NONE;
}

static enum AVPixelFormat
sc_relay_video_format(AVCodecContext *ctx, const enum AVPixelFormat *formats) {
    if (ctx->sw_pix_fmt == AV_PIX_FMT_YUV420P
            || ctx->sw_pix_fmt == AV_PIX_FMT_YUVJ420P) {
        for (const enum AVPixelFormat *p = formats; *p != AV_PIX_FMT_NONE; ++p) {
            if (*p == AV_PIX_FMT_VIDEOTOOLBOX) {
                fputs("ANDROID_RELAY_DECODER_V1 videotoolbox\n", stderr);
                return *p;
            }
        }
    }
    fputs("ANDROID_RELAY_DECODER_V1 software\n", stderr);
    return sc_relay_video_software_format(formats);
}

void
sc_relay_videotoolbox_configure(AVCodecContext *ctx) {
    const char *software = getenv("ANDROID_RELAY_SOFTWARE_DECODE");
    if ((ctx->codec_id != AV_CODEC_ID_H264 && ctx->codec_id != AV_CODEC_ID_HEVC)
            || (software && !strcmp(software, "1"))) {
        fputs("ANDROID_RELAY_DECODER_V1 software\n", stderr);
        return;
    }
    AVBufferRef *device = NULL;
    int ret = av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX,
                                    NULL, NULL, 0);
    if (ret < 0) {
        fputs("ANDROID_RELAY_DECODER_V1 software\n", stderr);
        av_log(ctx, AV_LOG_WARNING,
               "VideoToolbox unavailable; keeping software decoding (%d)\n", ret);
        return;
    }
    ctx->hw_device_ctx = device;
    ctx->get_format = sc_relay_video_format;
}

int
sc_relay_video_copy_i420(AVFrame *dst, const AVFrame *src) {
    if (src->width <= 0 || src->height <= 0
            || src->width > 16384 || src->height > 16384) {
        return AVERROR(EINVAL);
    }
    if (src->format != AV_PIX_FMT_NV12 && src->format != AV_PIX_FMT_YUV420P
            && src->format != AV_PIX_FMT_YUVJ420P) {
        return AVERROR(ENOSYS);
    }
    const int cw = (src->width + 1) / 2;
    const int ch = (src->height + 1) / 2;
    if (!src->data[0] || !src->data[1]
            || llabs((long long) src->linesize[0]) < src->width
            || llabs((long long) src->linesize[1]) < (src->format == AV_PIX_FMT_NV12 ? cw * 2 : cw)
            || (src->format != AV_PIX_FMT_NV12
                && (!src->data[2] || llabs((long long) src->linesize[2]) < cw))) {
        return AVERROR(EINVAL);
    }
    int ret;
    if (dst->format != AV_PIX_FMT_YUV420P || dst->width != src->width
            || dst->height != src->height || !av_frame_is_writable(dst)) {
        av_frame_unref(dst);
        dst->format = AV_PIX_FMT_YUV420P;
        dst->width = src->width;
        dst->height = src->height;
        ret = av_frame_get_buffer(dst, 32);
        if (ret < 0) return ret;
    }
    for (int y = 0; y < src->height; ++y) {
        memcpy(dst->data[0] + y * dst->linesize[0],
               src->data[0] + y * src->linesize[0], src->width);
    }
    for (int y = 0; y < ch; ++y) {
        uint8_t *u = dst->data[1] + y * dst->linesize[1];
        uint8_t *v = dst->data[2] + y * dst->linesize[2];
        const uint8_t *uv = src->data[1] + y * src->linesize[1];
        if (src->format == AV_PIX_FMT_NV12) {
            for (int x = 0; x < cw; ++x) {
                u[x] = uv[2 * x];
                v[x] = uv[2 * x + 1];
            }
        } else {
            memcpy(u, uv, cw);
            memcpy(v, src->data[2] + y * src->linesize[2], cw);
        }
    }
    while (dst->nb_side_data) av_frame_remove_side_data(dst, dst->side_data[0]->type);
    av_dict_free(&dst->metadata);
    ret = av_frame_copy_props(dst, src);
    if (ret < 0) {
        av_frame_unref(dst);
    }
    return ret;
}

int
sc_relay_videotoolbox_download(AVFrame *dst, const AVFrame *src) {
    AVFrame *mapped = av_frame_alloc();
    if (!mapped) {
        return AVERROR(ENOMEM);
    }
    int ret = av_hwframe_map(mapped, src, AV_HWFRAME_MAP_READ);
    if (ret < 0) {
        av_frame_unref(mapped);
        ret = av_hwframe_transfer_data(mapped, src, 0);
        if (ret >= 0) {
            ret = av_frame_copy_props(mapped, src);
        }
    }
    if (ret >= 0) {
        ret = sc_relay_video_copy_i420(dst, mapped);
    }
    av_frame_free(&mapped);
    return ret;
}

static atomic_int sc_relay_zero_copy_state = 0;
static atomic_bool sc_relay_zero_copy_reported_draw = false;
#ifdef __APPLE__
static atomic_bool check_layout;

const char *
sc_relay_zero_copy_layout_error(const AVFrame *frame) {
    CVPixelBufferRef buffer = frame->format == AV_PIX_FMT_VIDEOTOOLBOX
                            ? (CVPixelBufferRef) frame->data[3] : NULL;
    if (!buffer) return "frame";
    OSType type = CVPixelBufferGetPixelFormatType(buffer);
    if (type != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            && type != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) return "format";
    if (frame->width <= 0 || frame->height <= 0
            || CVPixelBufferGetWidth(buffer) != (size_t) frame->width
            || CVPixelBufferGetHeight(buffer) != (size_t) frame->height) return "size";
    return NULL;
}

bool
sc_relay_zero_copy_layout_rejected(const AVFrame *frame) {
    if (!atomic_load(&check_layout)) return false;
    if (sc_relay_zero_copy_layout_error(frame)) return true;
    atomic_store(&check_layout, false);
    return false;
}
#endif

bool
sc_relay_zero_copy_enabled(void) {
    int state = atomic_load(&sc_relay_zero_copy_state);
    if (!state) {
        const char *value = getenv("ANDROID_RELAY_ZERO_COPY");
        int read = value && !strcmp(value, "0") ? 2 : 1;
        if (atomic_compare_exchange_strong(&sc_relay_zero_copy_state, &state, read)) {
            state = read;
        }
    }
    return state == 1;
}

void
sc_relay_zero_copy_refuse(const char *reason) {
#ifdef __APPLE__
    if (!strcmp(reason, "size") || !strcmp(reason, "format")) atomic_store(&check_layout, true);
#endif
    if (strcmp(reason, "renderer")) return;
    int expected = 1;
    if (atomic_compare_exchange_strong(&sc_relay_zero_copy_state, &expected, 3)) {
        fprintf(stderr, "ANDROID_RELAY_ZERO_COPY_V1 fallback %s\n", reason);
        fflush(stderr);
    }
}

void
sc_relay_zero_copy_drawn(void) {
    if (!atomic_exchange(&sc_relay_zero_copy_reported_draw, true)) {
        fputs("ANDROID_RELAY_ZERO_COPY_V1 on\n", stderr);
        fflush(stderr);
    }
}
