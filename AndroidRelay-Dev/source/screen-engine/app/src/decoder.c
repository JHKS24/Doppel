#include "decoder.h"

#include <errno.h>
#include <libavcodec/packet.h>
#include <libavutil/avutil.h>

#include "util/log.h"

#ifdef __APPLE__
#include "relay_videotoolbox.h"
#endif

/** Downcast packet_sink to decoder */
#define DOWNCAST(SINK) container_of(SINK, struct sc_decoder, packet_sink)

static bool
sc_decoder_open(struct sc_decoder *decoder, AVCodecContext *ctx,
                const struct sc_stream_session *session) {
    decoder->frame = av_frame_alloc();
    if (!decoder->frame) {
        LOG_OOM();
        return false;
    }

#ifdef __APPLE__
    decoder->software_frame = av_frame_alloc();
    decoder->reported_hardware_frame = false;
    if (!decoder->software_frame) {
        LOG_OOM();
        av_frame_free(&decoder->frame);
        return false;
    }
#endif

    if (!sc_frame_source_sinks_open(&decoder->frame_source, ctx, session)) {
#ifdef __APPLE__
        av_frame_free(&decoder->software_frame);
#endif
        av_frame_free(&decoder->frame);
        return false;
    }

    decoder->ctx = ctx;

    // A video stream must have a session
    assert(session || ctx->codec_type != AVMEDIA_TYPE_VIDEO);

    if (session) {
        decoder->session = *session;
    }

    memset(&decoder->frame_size, 0, sizeof(decoder->frame_size));

    return true;
}

static void
sc_decoder_close(struct sc_decoder *decoder) {
    sc_frame_source_sinks_close(&decoder->frame_source);
    av_frame_free(&decoder->frame);
#ifdef __APPLE__
    av_frame_free(&decoder->software_frame);
#endif
}

// Drain before retrying an input rejected with EAGAIN. The packet remains owned
// by the caller until send_packet accepts it; receiving frames does not consume it.
static bool
sc_decoder_drain(struct sc_decoder *decoder, bool *received) {
    for (;;) {
        int ret = avcodec_receive_frame(decoder->ctx, decoder->frame);
        if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) {
            break;
        }

        if (ret) {
            LOGE("Decoder '%s', could not receive video frame: %d",
                 decoder->name, ret);
            return false;
        }

        *received = true;
        // a frame was received

        if (decoder->ctx->codec_type == AVMEDIA_TYPE_VIDEO) {
            assert(decoder->frame->width >= 0);
            assert(decoder->frame->height >= 0);
            struct sc_size frame_size = {
                .width = decoder->frame->width,
                .height = decoder->frame->height,
            };
            if (decoder->frame_size.width != frame_size.width
                    || decoder->frame_size.height != frame_size.height) {
                // The frame size has changed, check if it matches the session
                uint32_t sw = decoder->session.video.width;
                uint32_t sh = decoder->session.video.height;
                if (frame_size.width != sw || frame_size.height != sh) {
                    LOGW("Unexpected video size: %" PRIu32 "x%" PRIu32
                         " (expected %" PRIu32 "x%" PRIu32 ")",
                         frame_size.width, frame_size.height, sw, sh);

                    LOGW("The encoder did not respect the requested size, "
                         "please retry with a lower resolution (-m/--max-size)");
                }
            }

            decoder->frame_size = frame_size;
        }

        AVFrame *output = decoder->frame;
#ifdef __APPLE__
        if (output->format == AV_PIX_FMT_VIDEOTOOLBOX
                && !decoder->reported_hardware_frame) {
            LOGI("Decoder '%s': VideoToolbox hardware frame received",
                 decoder->name);
            decoder->reported_hardware_frame = true;
        }
        // With zero-copy drawing on, the hardware frame goes to the window
        // as it is; the window downloads it itself if it cannot draw it.
        if (output->format == AV_PIX_FMT_VIDEOTOOLBOX
                && !sc_relay_zero_copy_enabled()) {
            ret = sc_relay_videotoolbox_download(decoder->software_frame, output);
            if (ret < 0) {
                av_frame_unref(decoder->frame);
                av_frame_unref(decoder->software_frame);
                // The encoded packet was decoded successfully. A temporary
                // local copy failure loses only this display frame; later
                // packets still carry the decoder's valid reference chain.
                if (ret == AVERROR(ENOMEM) || ret == AVERROR(EAGAIN)
                        || ret == AVERROR(EIO) || ret == AVERROR_EXTERNAL) continue;
                LOGE("Decoder '%s': could not map VideoToolbox frame: %d",
                     decoder->name, ret);
                return false;
            }
            output = decoder->software_frame;
        }
#endif
        bool ok = sc_frame_source_sinks_push(&decoder->frame_source, output);
        // Keep software storage for the next hardware download. The converter
        // checks writability and allocates separately while a sink retains it.
        av_frame_unref(decoder->frame);
        if (!ok) {
            // Error already logged
            return false;
        }
    }

    return true;
}

static bool
sc_decoder_push(struct sc_decoder *decoder, const AVPacket *packet) {
    if (packet->pts == AV_NOPTS_VALUE) {
        return true; // codec configuration is handled by the demuxer
    }

    for (;;) {
        int ret = avcodec_send_packet(decoder->ctx, packet);
        if (ret == AVERROR(EAGAIN)) {
            bool received = false;
            if (!sc_decoder_drain(decoder, &received)) {
                return false;
            }
            if (!received) {
                // FFmpeg forbids EAGAIN on both ends without progress. Do not
                // spin forever or silently skip a reference-dependent packet.
                LOGE("Decoder '%s': send/receive made no progress", decoder->name);
                return false;
            }
            continue; // resubmit the SAME packet, not the next packet
        }
        if (ret < 0) {
            LOGE("Decoder '%s': could not send packet: %d", decoder->name, ret);
            return false;
        }
        bool received = false;
        return sc_decoder_drain(decoder, &received);
    }
}

static bool
sc_decoder_push_session(struct sc_decoder *decoder,
                        const struct sc_stream_session *session) {
    decoder->session = *session;
    return sc_frame_source_sinks_push_session(&decoder->frame_source, session);
}

static bool
sc_decoder_packet_sink_open(struct sc_packet_sink *sink, AVCodecContext *ctx,
                            const struct sc_stream_session *session) {
    struct sc_decoder *decoder = DOWNCAST(sink);
    return sc_decoder_open(decoder, ctx, session);
}

static void
sc_decoder_packet_sink_close(struct sc_packet_sink *sink) {
    struct sc_decoder *decoder = DOWNCAST(sink);
    sc_decoder_close(decoder);
}

static bool
sc_decoder_packet_sink_push(struct sc_packet_sink *sink,
                            const AVPacket *packet) {
    struct sc_decoder *decoder = DOWNCAST(sink);
    return sc_decoder_push(decoder, packet);
}

static bool
sc_decoder_packet_sink_push_session(struct sc_packet_sink *sink,
                                    const struct sc_stream_session *session) {

    struct sc_decoder *decoder = DOWNCAST(sink);
    return sc_decoder_push_session(decoder, session);
}

void
sc_decoder_init(struct sc_decoder *decoder, const char *name) {
    decoder->name = name; // statically allocated
    sc_frame_source_init(&decoder->frame_source);

    static const struct sc_packet_sink_ops ops = {
        .open = sc_decoder_packet_sink_open,
        .close = sc_decoder_packet_sink_close,
        .push = sc_decoder_packet_sink_push,
        .push_session = sc_decoder_packet_sink_push_session,
    };

    decoder->packet_sink.ops = &ops;
}
