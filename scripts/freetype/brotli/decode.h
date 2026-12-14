#pragma once

#include <compression.h>
#include <stdint.h>

// FreeType's WOFF2 loader only uses the one-shot Brotli decoder. Keep this
// adapter private to FreeType and use the system decoder on both architectures.
typedef enum {
    BROTLI_DECODER_RESULT_ERROR = 0,
    BROTLI_DECODER_RESULT_SUCCESS = 1
} BrotliDecoderResult;

static inline BrotliDecoderResult BrotliDecoderDecompress(
    size_t length, const uint8_t *input, size_t *capacity, uint8_t *output)
{
    compression_stream stream = {0};
    if (compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI)
        != COMPRESSION_STATUS_OK)
        return BROTLI_DECODER_RESULT_ERROR;
    stream.src_ptr = input;
    stream.src_size = length;
    stream.dst_ptr = output;
    stream.dst_size = *capacity;
    compression_status status = compression_stream_process(&stream, COMPRESSION_STREAM_FINALIZE);
    *capacity -= stream.dst_size;
    // A completely full buffer may leave the end marker unread. Reject even
    // one extra decoded byte instead of accepting truncated font data.
    if (status == COMPRESSION_STATUS_OK && stream.dst_size == 0) {
        uint8_t extra;
        stream.dst_ptr = &extra;
        stream.dst_size = 1;
        status = compression_stream_process(&stream, COMPRESSION_STREAM_FINALIZE);
        if (stream.dst_size == 0)
            status = COMPRESSION_STATUS_ERROR;
    }
    int valid = status == COMPRESSION_STATUS_END && stream.src_size == 0;
    compression_stream_destroy(&stream);
    return valid ? BROTLI_DECODER_RESULT_SUCCESS : BROTLI_DECODER_RESULT_ERROR;
}
