#ifndef SC_RELAY_VIDEOTOOLBOX_H
#define SC_RELAY_VIDEOTOOLBOX_H

#include <stdbool.h>
#include <libavcodec/avcodec.h>

void sc_relay_videotoolbox_configure(AVCodecContext *ctx);

int sc_relay_video_copy_i420(AVFrame *dst, const AVFrame *src);
int sc_relay_videotoolbox_download(AVFrame *dst, const AVFrame *src);

bool sc_relay_zero_copy_enabled(void);
void sc_relay_zero_copy_refuse(const char *reason);
void sc_relay_zero_copy_drawn(void);

#endif
