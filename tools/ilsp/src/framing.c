// SPDX-License-Identifier: GPL-3.0-or-later
#include "tasks.h"
#include <errno.h>
#include <unistd.h>

// Only the protocol task reads the editor's stream. Leave the inherited file
// status flags alone and let other tasks run while waiting for input.
I i_editor_read(Services *s) {
    struct pollfd p = {.fd = STDIN_FILENO, .events = POLLIN};
    for (;;) {
        if (poll(&p, 1, 0) <= 0 && !i_poll(&p, 1, -1)) return 0;
        I value = i_bytes(16384);
        Bytes *b = (Bytes *) value;
        ssize_t n = read(p.fd, b->bytes, (size_t) b->length);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) {
            i_drop(value);
            continue;
        }
        b->length = n > 0 ? n : 0;
        return value;
    }
}
