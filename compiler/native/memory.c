// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stddef.h>
#include <sys/stat.h>

Diagnostic *report;
Problems *problems;
jmp_buf *recovery;

static void diagnose(Place place, Text rule, Text format, va_list args) {
    va_list copy;
    va_copy(copy, args);
    int size = vsnprintf(NULL, 0, format, copy) + 1;
    va_end(copy);
    if (size <= 0) fatal("Cannot format an error message.");
    char *message = alloc(size);
    vsnprintf(message, size, format, args);
    if (report) {
        report->place = place;
        report->rule = rule;
        report->message = message;
        longjmp(report->leave, 1);
    }
    if (!problems) {
        int section = 0, part = 0;
        sscanf(rule, "%d.%d", &section, &part);
        fprintf(stderr, "%s:%d:%d: I%02d%02d: %s\n", place.file, place.line, place.column, section, part, message);
        exit(1);
    }
    Problem item = {place, rule, message};
    push(*problems, item);
}

void note(Place place, Text rule, Text format, ...) {
    va_list args;
    va_start(args, format);
    diagnose(place, rule, format, args);
    va_end(args);
}

_Noreturn void error(Place place, Text rule, Text format, ...) {
    va_list args;
    va_start(args, format);
    diagnose(place, rule, format, args);
    va_end(args);
    longjmp(*recovery, 1);
}

_Noreturn void fatal(Text format, ...) {
    fputs("i: ", stderr);
    va_list args;
    va_start(args, format);
    vfprintf(stderr, format, args);
    va_end(args);
    fputc('\n', stderr);
    exit(1);
}

// A compilation owns the trees, scopes and generated text. Release them together.
typedef struct Page {
    struct Page *next;
    size_t size, used;
    max_align_t data[];
} Page;

static Page *pages;

void *alloc(size_t size) {
    size_t alignment = _Alignof(max_align_t);
    if (size > SIZE_MAX / 2) fatal("Allocation too large.");
    size = (size + alignment - 1) & ~(alignment - 1);
    if (!pages || pages->size - pages->used < size) {
        size_t n = size > 65536 ? size : 65536;
        Page *p = calloc(1, sizeof(Page) + n);
        if (!p) fatal("Out of memory.");
        p->size = n;
        p->next = pages;
        pages = p;
    }
    void *address = (char *) pages->data + pages->used;
    pages->used += size;
    return address;
}

Mark arena_mark(void) { return (Mark) {pages, pages ? pages->used : 0}; }

void arena_release(Mark start) {
    while (pages != start.page) {
        Page *p = pages;
        pages = p->next;
        free(p);
    }
    if (pages) {
        memset((char *) pages->data + start.used, 0, pages->used - start.used);
        pages->used = start.used;
    }
}

void reset(void) { arena_release((Mark) {0}); }

void *grow(void *old, int n, size_t width) {
    if (n > INT_MAX / 2) fatal("Too many items.");
    void *more = alloc((n ? 2 * n : 4) * width);
    if (n) memcpy(more, old, n * width);
    return more;
}

Text copy(const char *start, size_t n) {
    char *s = alloc(n + 1);
    memcpy(s, start, n);
    return s;
}

Text fmt(Text format, ...) {
    va_list args;
    va_start(args, format);
    int n = vsnprintf(NULL, 0, format, args);
    va_end(args);
    if (n < 0) fatal("Cannot format text.");
    char *s = alloc((size_t) n + 1);
    va_start(args, format);
    vsnprintf(s, (size_t) n + 1, format, args);
    va_end(args);
    return s;
}

void writef(Buffer *b, Text format, ...) {
    va_list args;
    va_start(args, format);
    int n = vsnprintf(NULL, 0, format, args);
    va_end(args);
    if (n < 0) fatal("Cannot format output.");
    size_t size = b->len + (size_t) n + 1;
    if (size > b->cap) {
        b->cap = size * 2;
        char *data = alloc(b->cap);
        if (b->len) memcpy(data, b->data, b->len);
        b->data = data;
    }
    va_start(args, format);
    vsnprintf(b->data + b->len, size - b->len, format, args);
    va_end(args);
    b->len += n;
}

int index_of(Names names, Text name) {
    each (i, names)
        if (same(names.items[i], name)) return i;
    return -1;
}

bool ends(Text s, Text suffix) {
    size_t n = strlen(s), k = strlen(suffix);
    return n >= k && same(s + n - k, suffix);
}

Source *documents;

Source *document(Text file) {
    for (Source *s = documents; s; s = s->next)
        if (same(s->file, file)) return s;
    return NULL;
}

bool exists(Text file) {
    if (document(file)) return true;
    struct stat st;
    return !stat(file, &st) && S_ISREG(st.st_mode);
}

Text read_file(Text file) {
    Source *buffer = document(file);
    if (buffer) return buffer->text;
    FILE *f = fopen(file, "rb");
    if (!f) fatal("%s: %s", file, strerror(errno));
    if (fseek(f, 0, SEEK_END)) fatal("Cannot seek in %s.", file);
    long n = ftell(f);
    if (n < 0) fatal("Cannot determine the size of %s.", file);
    rewind(f);
    char *s = alloc((size_t) n + 1);
    if (fread(s, 1, n, f) != (size_t) n || fclose(f)) fatal("Cannot read %s.", file);
    if (memchr(s, 0, n)) error((Place) {file, 1, 1}, "3.1", "Unexpected zero byte.");
    return s;
}
