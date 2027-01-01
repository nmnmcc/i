// SPDX-License-Identifier: GPL-3.0-or-later
// File and standard input handling for the source tools.
#include "compiler.h"
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

static Text standard_input(void) {
    Buffer text = {0};
    char bytes[8192];
    size_t n;
    while ((n = fread(bytes, 1, sizeof bytes, stdin))) {
        if (memchr(bytes, 0, n)) error((Place) {"<stdin>", 1, 1}, "3.1", "Unexpected zero byte.");
        writef(&text, "%.*s", (int) n, bytes);
    }
    if (ferror(stdin)) fatal("Cannot read standard input.");
    return text.data ? text.data : "";
}

// Write beside the original, so a failed write never truncates a source.
static bool replace(Text file, Text text) {
    struct stat st;
    if (lstat(file, &st) || !S_ISREG(st.st_mode)) return false;
    char *temp = strdup(fmt("%s.XXXXXX", file));
    if (!temp) fatal("Out of memory.");
    int fd = mkstemp(temp);
    bool ok = false;
    if (fd >= 0) {
        FILE *out = fdopen(fd, "wb");
        if (out) {
            ok = fputs(text, out) >= 0 && !fchmod(fd, st.st_mode & 0777);
            if (fclose(out)) ok = false;
        } else
            close(fd);
        if (!ok || rename(temp, file)) {
            unlink(temp);
            ok = false;
        }
    }
    free(temp);
    return ok;
}

static int format_file(Text file, bool check) {
    bool pipe = same(file, "-");
    if (pipe) file = "<stdin>";
    Diagnostic *d = alloc(sizeof *d);
    report = d;
    if (setjmp(d->leave)) {
        int section = 0, part = 0;
        sscanf(d->rule, "%d.%d", &section, &part);
        fprintf(stderr, "%s:%d:%d: I%02d%02d: %s\n", file, d->place.line, d->place.column, section, part, d->message);
        return 2;
    }
    if (!pipe && !exists(file)) {
        fprintf(stderr, "i: Cannot find '%s'.\n", file);
        return 2;
    }
    Text source = pipe ? standard_input() : read_file(file);
    Text result = format_source(file, source);
    if (pipe && !check) return fputs(result, stdout) < 0 ? 2 : 0;
    if (same(source, result)) return 0;
    if (!check && !replace(file, result)) {
        fprintf(stderr, "i: Cannot replace '%s'.\n", file);
        return 2;
    }
    if (!pipe) puts(file);
    return check;
}

int format_files(int argc, char **argv) {
    Names paths = {0};
    bool check = false;
    for (int i = 0; i < argc; i++) {
        Text arg = argv[i];
        if (same(arg, "--check"))
            check = true;
        else if (same(arg, "--help") || same(arg, "-h")) {
            puts("Usage: i fmt [--check] [file | directory | -]...");
            return 0;
        } else if (*arg == '-' && arg[1])
            fatal("Unknown option '%s'.", arg);
        else
            push(paths, arg);
    }
    if (!paths.len) push(paths, ".");
    int status = 0;
    each (i, paths) {
        Text path = paths.items[i];
        struct stat st;
        Names files = {0};
        if (!stat(path, &st) && S_ISDIR(st.st_mode))
            list_files(path, &files, true);
        else
            push(files, path);
        each (j, files) {
            Mark start = arena_mark();
            int code = format_file(files.items[j], check);
            report = NULL;
            arena_release(start);
            if (code > status) status = code;
        }
    }
    return status;
}
