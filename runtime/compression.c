// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <limits.h>
#include <zlib.h>

I i_p_gzip(I data, Services *s) {
    Bytes *input = (Bytes *) data;
    z_stream stream = {0};
    if (input->length > UINT_MAX ||
        deflateInit2(&stream, 1, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        i_drop(data);
        return i_panic("Cannot start gzip compression.");
    }
    size_t room = deflateBound(&stream, input->length);
    Bytes *result = (Bytes *) i_bytes(room);
    stream.next_in = input->bytes;
    stream.avail_in = (uInt) input->length;
    stream.next_out = result->bytes;
    stream.avail_out = (uInt) room;
    int status = deflate(&stream, Z_FINISH);
    result->length = (int64_t) stream.total_out;
    deflateEnd(&stream);
    i_drop(data);
    if (status == Z_STREAM_END) return (I) result;
    i_drop((I) result);
    return i_panic("Cannot compress the input.");
}

I i_p_gunzip(I data, I size, Services *s) {
    int64_t limit = i_to_int(size);
    i_drop(size);
    Bytes *input = (Bytes *) data;
    z_stream stream = {0};
    if (limit < 0 || input->length > UINT_MAX || inflateInit2(&stream, MAX_WBITS + 16) != Z_OK) {
        i_drop(data);
        return i_optional(0);
    }
    stream.next_in = input->bytes;
    stream.avail_in = (uInt) input->length;
    int64_t capacity = limit < 8192 ? limit : 8192;
    Bytes *out = (Bytes *) i_bytes(capacity);
    int64_t n = 0;
    bool ok = false;
    for (;;) {
        if (n == capacity && n < limit) {
            capacity = capacity > limit / 2 ? limit : capacity * 2;
            out = i_grow(out, sizeof(Bytes) + (size_t) capacity);
        }
        stream.avail_out = capacity - n > UINT_MAX ? UINT_MAX : (uInt) (capacity - n);
        stream.next_out = out->bytes + n;
        uInt before = stream.avail_out;
        int status = inflate(&stream, Z_NO_FLUSH);
        n += before - stream.avail_out;
        if (status != Z_OK && status != Z_STREAM_END) break;
        if (n == limit || (status == Z_STREAM_END && !stream.avail_in)) {
            ok = true;
            break;
        }
        if (status == Z_STREAM_END && inflateReset(&stream) != Z_OK) break;
    }
    inflateEnd(&stream);
    i_drop(data);
    out->length = n;
    if (!ok) {
        i_drop((I) out);
        return i_optional(0);
    }
    return i_optional((I) out);
}
