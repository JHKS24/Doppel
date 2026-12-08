#include <stdio.h>
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>

int main(void) {
    const enum AVCodecID ids[] = { AV_CODEC_ID_H264, AV_CODEC_ID_HEVC };
    int available = 0;
    for (unsigned c = 0; c < sizeof(ids) / sizeof(ids[0]); ++c) {
        const AVCodec *codec = avcodec_find_decoder(ids[c]);
        int found = 0;
        for (int i = 0; codec; ++i) {
            const AVCodecHWConfig *config = avcodec_get_hw_config(codec, i);
            if (!config) break;
            if (config->device_type == AV_HWDEVICE_TYPE_VIDEOTOOLBOX
                    && config->pix_fmt == AV_PIX_FMT_VIDEOTOOLBOX
                    && (config->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)) {
                found = 1;
                break;
            }
        }
        printf("%s VideoToolbox decoder: %s\n", avcodec_get_name(ids[c]),
               found ? "available" : "missing");
        available += found;
    }
    const AVCodec *raw = avcodec_find_decoder(AV_CODEC_ID_RAWVIDEO);
    printf("I420 raw video decoder: %s\n", raw ? "available" : "missing");
    return available == 2 && raw ? 0 : 1;
}
