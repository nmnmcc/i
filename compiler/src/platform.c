// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

// Make supplies the host configuration for both generations. An installed
// compiler can also build the project separately with the defaults.
#if __has_include("../../bin/compiler/config.h")
#include "../../bin/compiler/config.h"
#endif
#ifndef I_VERSION
#define I_VERSION "development"
#endif
#ifndef I_DEFAULT_CC
#define I_DEFAULT_CC ""
#endif
#ifndef I_STATIC_LIBDIR
#define I_STATIC_LIBDIR ""
#endif

I i_tool_is_link(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool link = name && !lstat(name, &st) && S_ISLNK(st.st_mode);
    free(name);
    return i_bool(link);
}

I i_tool_absolute(I path, Services *s) {
    char *name = i_c_string(path);
    char *full = name ? realpath(name, NULL) : NULL;
    free(name);
    I value = full ? i_decode((const uint8_t *) full, strlen(full)) : 0;
    free(full);
    return i_optional(value);
}

I i_tool_executable(Services *s) {
    char path[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size)) return i_optional(0);
#else
    ssize_t n = readlink("/proc/self/exe", path, sizeof path - 1);
    if (n < 0) return i_optional(0);
    path[n] = 0;
#endif
    return i_tool_absolute(i_text(path), s);
}

I i_tool_settings(Services *s) {
    I result = i_set(i_shape(0, "", 5, 0, NULL));
#ifdef __APPLE__
    I_FIELD(result, 0) = i_text("darwin");
#elif defined(__GLIBC__)
    I_FIELD(result, 0) = i_text("glibc");
#else
    I_FIELD(result, 0) = i_text("musl");
#endif
    I_FIELD(result, 1) = i_text(I_VERSION);
    I_FIELD(result, 2) = i_text(I_DEFAULT_CC);
#ifdef I_STATIC_LIBC
    I_FIELD(result, 3) = i_true;
#else
    I_FIELD(result, 3) = i_false;
#endif
    I_FIELD(result, 4) = i_text(I_STATIC_LIBDIR);
    return result;
}

I i_tool_temporary(I path, Services *s) {
    char *name = i_c_string(path);
    char *pattern = NULL;
    if (name && asprintf(&pattern, "%s/.i.XXXXXX", name) < 0) pattern = NULL;
    free(name);
    I value = pattern && mkdtemp(pattern) ? i_text(pattern) : 0;
    free(pattern);
    return i_optional(value);
}

I i_tool_finish(Services *s) {
    const char *leaks = getenv("I_COMPILER_LEAKS");
    if (leaks)
        setenv("I_LEAKS", leaks, 1);
    else
        unsetenv("I_LEAKS");
    return i_unit;
}

// An embedded zero ends the read. The decoder diagnoses it, including
// one that is the last byte of the input.
I i_tool_input(Services *s) {
    char *data = NULL;
    size_t capacity = 0;
    ssize_t count = getdelim(&data, &capacity, 0, stdin);
    if (ferror(stdin) || (count < 0 && !feof(stdin))) {
        free(data);
        return i_optional(0);
    }
    I result = i_bytes(count > 0 ? count : 0);
    if (count > 0) memcpy(((Bytes *) result)->bytes, data, (size_t) count);
    free(data);
    return i_optional(result);
}

I i_tool_permissions(I source, I target, Services *s) {
    char *from = i_c_string(source), *to = i_c_string(target);
    struct stat st;
    bool ok = from && to && !lstat(from, &st) && S_ISREG(st.st_mode) && !chmod(to, st.st_mode & 0777);
    free(from);
    free(to);
    return i_bool(ok);
}
