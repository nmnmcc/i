// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// One reader or writer at a time, including when a task has given up the
// processor to wait for a pipe. Leave inherited file status flags alone.
typedef struct {
    bool busy;
    Waiters blocked;
} Stream;

static Stream input, output, errors;

static bool acquire(Stream *s) {
    while (s->busy) {
        if (!i_wait(&s->blocked, 0)) {
            if (!s->busy) i_notify(&s->blocked, false);
            return false;
        }
    }
    s->busy = true;
    return true;
}

static void release(Stream *s) {
    s->busy = false;
    i_notify(&s->blocked, false);
}

static bool ready(int fd, short events) {
    struct pollfd pollfd = {.fd = fd, .events = events};
    return !i_current || poll(&pollfd, 1, 0) > 0 || i_poll(&pollfd, 1, -1);
}

static I write_text(Stream *stream, int fd, I text) {
    I_LOCKED;
    if (!i_is(text, I_STRING)) {
        i_drop(text);
        return i_panic("Expected a string.");
    }
    if (!acquire(stream)) {
        i_drop(text);
        return 0;
    }
    Bytes *b = (Bytes *) i_p_utf8_encode(text, NULL);
    size_t sent = 0, length = (size_t) b->length;
    while (sent < length && ready(fd, POLLOUT)) {
        // A pipe that is ready for writing accepts a write of PIPE_BUF bytes.
        size_t left = length - sent;
        ssize_t n = write(fd, b->bytes + sent, left > PIPE_BUF ? PIPE_BUF : left);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) break;
        sent += (size_t) n;
    }
    release(stream);
    i_drop((I) b);
    if (sent == length) return i_unit;
    return i_leaving.why ? 0 : i_panic("Cannot write to the console.");
}

I i_p_write(I text, Services *s) { return write_text(&output, STDOUT_FILENO, text); }

I i_p_write_error(I text, Services *s) { return write_text(&errors, STDERR_FILENO, text); }

// Do not consume a partial line on cancellation. The next task can read
// everything that has arrived, even when it asks for another kind of read.
static uint8_t *buffer;
static size_t first, used, capacity;
static bool eof;

static I read_text(bool line) {
    size_t scanned = first, end = 0;
    for (;;) {
        if (line && scanned < used) {
            uint8_t *lf = memchr(buffer + scanned, '\n', used - scanned);
            if (lf) {
                end = (size_t) (lf - buffer) + 1;
                break;
            }
            scanned = used;
        }
        if (eof) {
            end = used;
            break;
        }
        if (!ready(STDIN_FILENO, POLLIN)) return 0;
        if (first) {
            memmove(buffer, buffer + first, used - first);
            used -= first;
            scanned -= first;
            first = 0;
        }
        if (used == capacity) {
            capacity = capacity ? capacity * 2 : 8192;
            buffer = realloc(buffer, capacity);
            if (!buffer) abort();
        }
        ssize_t n = read(STDIN_FILENO, buffer + used, capacity - used);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            return i_panic("Cannot read the standard input.");
        }
        used += (size_t) n;
        if (!n) eof = true;
    }
    if (first == end) return line ? i_array(0, 0) : i_text("");
    size_t length = end - first;
    if (line && buffer[end - 1] == '\n') {
        length--;
        if (length && buffer[end - 2] == '\r') length--;
    }
    I text = i_decode(buffer + first, length);
    first = end;
    if (first == used && (eof || capacity > 65536)) {
        free(buffer);
        buffer = NULL;
        first = used = capacity = 0;
    }
    if (!line) return text;
    I result = i_array(1, 1);
    I_ITEM(result, 0) = text;
    return result;
}

static I ask(bool line) {
    I_LOCKED;
    if (!acquire(&input)) return 0;
    I result = read_text(line);
    release(&input);
    return result;
}

I i_p_read_line(Services *s) { return ask(true); }

I i_p_read_to_end(Services *s) { return ask(false); }
