// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include "digest.h"
#include <time.h>

static I update(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    Digest *digest = ((Host *) I_CAPTURED(self, 0))->pointer;
    if (digest) {
        Bytes *bytes = (Bytes *) I_FIELD(args, 0);
        digest_update(digest, bytes->bytes, bytes->length);
    }
    i_drop(self);
    i_drop(args);
    i_drop_services(s);
    return digest ? i_unit : i_panic("Cannot add data to a finished digest.");
}

I i_p_digest(I parts, Services *s) {
    static const Code code = {NULL, update, -1, 1, "digest"};
    Digest d;
    digest_start(&d);
    I ref = i_host(&d, NULL), fn = i_function(&code);
    I_CAPTURED(fn, 0) = i_keep(ref);
    I result = i_apply1(parts, fn, i_keep_services(s));
    ((Host *) ref)->pointer = NULL;
    i_drop(ref);
    char text[33];
    digest_text(&d, text);
    if (!result) return 0;
    i_drop(result);
    return i_text(text);
}

static int64_t nanos(void) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time)) abort();
    return time.tv_sec * INT64_C(1000000000) + time.tv_nsec;
}

static int64_t elapsed(I f, int64_t calls, Services *s) {
    int64_t start = nanos();
    for (int64_t i = 0; i < calls; i++) {
        I value = i_apply0(i_keep(f), i_keep_services(s));
        if (!value) return -1;
        i_drop(value);
    }
    return nanos() - start;
}

// Calibrate to about 100 ms per sample. The counter measures the requested
// sizes of i objects, including those allocated from a reused block.
I i_p_measure(I f, Services *s) {
    int64_t calls = 1;
    double times[10];
    for (;;) {
        int64_t time = elapsed(f, calls, s);
        if (time < 0) {
            i_drop(f);
            return 0;
        }
        if (time >= 100000000 || calls >= 1000000000) break;
        int64_t next = (int64_t) (calls * 120000000.0 / (time ? time : 1));
        calls = next > 100 * calls ? 100 * calls : next > calls ? next : calls + 1;
    }
    uint64_t bytes = i_here()->processor->allocated;
    int64_t start = nanos();
    int n = 0;
    while (n < 10 && (n < 3 || nanos() - start < INT64_C(5000000000))) {
        int64_t time = elapsed(f, calls, s);
        if (time < 0) {
            i_drop(f);
            return 0;
        }
        double average = (double) time / calls;
        int pos = n++;
        while (pos && times[pos - 1] > average) {
            times[pos] = times[pos - 1];
            pos--;
        }
        times[pos] = average;
    }
    double allocated = (double) (i_here()->processor->allocated - bytes) / (calls * n);
    i_drop(f);
    I result = i_array(4, 4);
    I_ITEM(result, 0) = i_float((times[(n - 1) / 2] + times[n / 2]) / 2);
    I_ITEM(result, 1) = i_float(times[0]);
    I_ITEM(result, 2) = i_float(times[n - 1]);
    I_ITEM(result, 3) = i_float(allocated);
    return result;
}

Coverage *i_coverage;

I i_p_covered_files(Services *s) {
    I files = i_array(0, 0);
    for (Coverage *p = i_coverage; p && p->file; p++) {
        bool found = false;
        for (int64_t i = 0; i < ((Array *) files)->length; i++)
            if (I_ITEM(files, i) == p->file) {
                found = true;
                break;
            }
        if (!found) files = i_push(files, i_keep(p->file));
    }
    return files;
}

I i_p_covered_lines(I file, I reached, Services *s) {
    I lines = i_array(0, 0);
    for (Coverage *p = i_coverage; p && p->file; p++)
        if (p->hit == (reached == i_true) && i_equal(file, p->file)) lines = i_push(lines, i_int(p->line));
    i_drop(file);
    i_drop(reached);
    return lines;
}
