#ifndef SC_RELAY_GUARD_SAMPLE_H
#define SC_RELAY_GUARD_SAMPLE_H
#include <libavutil/frame.h>
#include <limits.h>
#include <stddef.h>
#include <stdlib.h>
#ifdef __APPLE__
#include <CoreVideo/CoreVideo.h>
#endif
static inline int sc_relay_guard_pixels_visible(const AVFrame *f) {
    if (!f || (f->format != AV_PIX_FMT_YUV420P && f->format != AV_PIX_FMT_YUVJ420P
                && f->format != AV_PIX_FMT_NV12)
            || f->width <= 0 || f->height <= 0 || f->width > 16384 || f->height > 16384
            || !f->data[0] || !f->data[1]
            || llabs((long long) f->linesize[0]) < f->width
            || llabs((long long) f->linesize[1]) < (f->width+1)/2 * (f->format == AV_PIX_FMT_NV12 ? 2 : 1)
            || (f->format != AV_PIX_FMT_NV12 && (!f->data[2]
                || llabs((long long) f->linesize[2]) < (f->width+1)/2))) return -1;
    double kr = .299, kb = .114;
    if (f->colorspace == AVCOL_SPC_BT709) { kr = .2126; kb = .0722; }
    else if (f->colorspace == AVCOL_SPC_BT2020_NCL) { kr = .2627; kb = .0593; }
    else if (f->colorspace != AVCOL_SPC_UNSPECIFIED && f->colorspace != AVCOL_SPC_BT470BG
            && f->colorspace != AVCOL_SPC_SMPTE170M) return -1;
    const int full = f->color_range == AVCOL_RANGE_JPEG || f->format == AV_PIX_FMT_YUVJ420P;
    unsigned tested = 0, bright = 0;
    for (int sy = 28; sy < 129; sy += 2) for (int sx = 9; sx < 86; sx += 2) {
        int x = sx*f->width/96, y = sy*f->height/144;
        double luma = f->data[0][(ptrdiff_t)y*f->linesize[0]+x];
        const uint8_t *chroma = f->data[1] + (ptrdiff_t)(y/2)*f->linesize[1];
        double u, v;
        if (f->format == AV_PIX_FMT_NV12) {
            u = chroma[(x/2)*2]-128.;
            v = chroma[(x/2)*2+1]-128.;
        } else {
            u = chroma[x/2]-128.;
            v = f->data[2][(ptrdiff_t)(y/2)*f->linesize[2]+x/2]-128.;
        }
        if (!full) { luma = (luma-16.)*255./219.; u *= 255./224.; v *= 255./224.; }
        double r = luma+2.*(1.-kr)*v, b = luma+2.*(1.-kb)*u;
        double g = luma-2.*kb*(1.-kb)/(1.-kr-kb)*u-2.*kr*(1.-kr)/(1.-kr-kb)*v;
        ++tested;
        if (r > 48. || g > 48. || b > 48.) ++bright;
    }
    return bright*100 >= tested;
}

static inline int sc_relay_frame_sample(const AVFrame *f, int (*sample)(const AVFrame *, const void *), const void *context) {
#ifdef __APPLE__
    if (f && f->format == AV_PIX_FMT_VIDEOTOOLBOX) {
        CVPixelBufferRef pb = (CVPixelBufferRef) f->data[3];
        if (!pb || f->width <= 0 || f->height <= 0 || f->width > 16384 || f->height > 16384) return -1;
        OSType format = CVPixelBufferGetPixelFormatType(pb);
        if ((format != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                && format != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
                || CVPixelBufferGetPlaneCount(pb) != 2
                || CVPixelBufferGetWidth(pb) != (size_t) f->width
                || CVPixelBufferGetHeight(pb) != (size_t) f->height
                || CVPixelBufferGetWidthOfPlane(pb, 0) < (size_t) f->width
                || CVPixelBufferGetHeightOfPlane(pb, 0) < (size_t) f->height
                || CVPixelBufferGetWidthOfPlane(pb, 1) < (size_t) (f->width+1)/2
                || CVPixelBufferGetHeightOfPlane(pb, 1) < (size_t) (f->height+1)/2) return -1;
        size_t ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
        size_t uvs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
        if (ys > INT_MAX || uvs > INT_MAX
                || CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return -1;
        AVFrame mapped = {.format = AV_PIX_FMT_NV12, .width = f->width, .height = f->height,
                          .colorspace = f->colorspace, .color_range = f->color_range};
        mapped.data[0] = CVPixelBufferGetBaseAddressOfPlane(pb, 0);
        mapped.data[1] = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
        mapped.linesize[0] = (int) ys; mapped.linesize[1] = (int) uvs;
        int result = sample(&mapped, context);
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        return result;
    }
#endif
    return sample(f, context);
}

static inline int sc_relay_guard_sample(const AVFrame *f, const void *context) {
    (void) context;
    return sc_relay_guard_pixels_visible(f);
}

static inline int sc_relay_guard_frame_visible(const AVFrame *f) {
    return sc_relay_frame_sample(f, sc_relay_guard_sample, NULL);
}
#endif
