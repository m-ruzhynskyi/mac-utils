#include "CStreamGlue.h"
#include "CMoonlight.h"

#include <opus_multistream.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static _Atomic(mus_log_sink) sink;

static void forward(const char* format, ...) {
    mus_log_sink target = atomic_load(&sink);
    if (!target) return;
    char line[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
    if (n > 0) target(line);
}

void mus_install_logger(mus_log_sink target) {
    atomic_store(&sink, target);
    LiSetLoggingCallback(forward);
}

struct mus_opus { OpusMSDecoder* decoder; };

mus_opus* mus_opus_create(int sample_rate, int channels, int streams, int coupled, const unsigned char* mapping) {
    int error = 0;
    OpusMSDecoder* decoder = opus_multistream_decoder_create(sample_rate, channels, streams, coupled, mapping, &error);
    if (!decoder || error != OPUS_OK) return NULL;
    mus_opus* out = malloc(sizeof(*out));
    if (!out) { opus_multistream_decoder_destroy(decoder); return NULL; }
    out->decoder = decoder;
    return out;
}

int mus_opus_decode(mus_opus* d, const unsigned char* data, int length, float* pcm, int max_frames) {
    return opus_multistream_decode_float(d->decoder, data, length, pcm, max_frames, 0);
}

void mus_opus_destroy(mus_opus* d) {
    opus_multistream_decoder_destroy(d->decoder);
    free(d);
}
