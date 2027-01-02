// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <math.h>
#include <stdio.h>

I i_p_to_float(I value, Services *s) {
    double x = (double) i_to_int(value);
    i_drop(value);
    return i_float(x);
}

I i_p_truncate(I value, Services *s) {
    double x = i_to_float(value);
    i_drop(value);
    if (!(x >= -0x1p63 && x < 0x1p63)) {
        char text[32];
        i_float_text(x, text);
        return i_panic("core.to_int: %s is not in the range of Int.", text);
    }
    return i_int((int64_t) x);
}

#include <stdlib.h>
#include <string.h>

I i_p_arguments(Services *s) {
    I result = i_array(i_argc - 1, i_argc - 1);
    for (int i = 1; i < i_argc; i++) I_ITEM(result, i - 1) = i_text(i_argv[i]);
    return result;
}

I i_p_environment(I name, Services *s) {
    I_LOCKED; // a calculation with a time zone changes the environment
    Bytes *b = (Bytes *) i_p_utf8_encode(name, NULL);
    char *key = malloc((size_t) b->length + 1);
    if (!key) {
        i_drop((I) b);
        return i_panic("Cannot allocate environment name.");
    }
    memcpy(key, b->bytes, b->length);
    key[b->length] = 0;
    const char *value = memchr(key, 0, b->length) ? NULL : getenv(key);
    I result = i_array(value ? 1 : 0, 1);
    if (value) I_ITEM(result, 0) = i_text(value);
    free(key);
    i_drop((I) b);
    return result;
}

// The other processors can run i code meanwhile, but nothing of the runtime.
I i_p_exit(I status, Services *s) {
    i_lock();
    exit((int) i_to_int(status));
}

// Read as bytes so that a multibyte character can cross a buffer boundary.
I i_read_stream(FILE *stream) {
    Bytes *data = (Bytes *) i_bytes(8192);
    size_t used = 0;
    for (;;) {
        size_t room = i_room(&data->object) - sizeof(Bytes);
        if (used == room) {
            data = i_grow(data, sizeof(Bytes) + 2 * room);
            room = i_room(&data->object) - sizeof(Bytes);
        }
        size_t n = fread(data->bytes + used, 1, room - used, stream);
        if (!n) break;
        used += n;
    }
    if (ferror(stream)) {
        i_drop((I) data);
        return 0;
    }
    data->length = (int64_t) used;
    return (I) data;
}
