// SPDX-License-Identifier: GPL-3.0-or-later
#include "digest.h"
#include "native.h"
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

// The compiler can execute a file from this directory. Reject links and
// entries that another user can change, including a writable parent cache.
static bool cache_folder(const char *path) {
    if (!path || (mkdir(path, 0700) && errno != EEXIST)) return false;
    struct stat st;
    return !lstat(path, &st) && S_ISDIR(st.st_mode) && st.st_uid == geteuid() && !(st.st_mode & 022);
}

static bool cache_entry(const char *path, struct stat *st) {
    return path && !lstat(path, st) && S_ISREG(st->st_mode) && st->st_uid == geteuid() && !(st->st_mode & 022);
}

// Publish only complete files. Across file systems, copy into a private
// file next to the destination before installing the new directory entry.
static bool cache_link(const char *from, const char *to) {
    struct stat st;
    if (!to || !cache_entry(from, &st)) return false;
    if (!link(from, to)) return true;
    if (errno != EXDEV) return false;
    char *temp = NULL;
    if (asprintf(&temp, "%s.XXXXXX", to) < 0) return false;
    int fd = mkstemp(temp);
    if (fd < 0) {
        free(temp);
        return false;
    }
    FILE *in = fopen(from, "rb"), *out = fdopen(fd, "wb");
    bool ok = in && out && !fchmod(fd, st.st_mode & 0700);
    char buf[16384];
    while (ok) {
        size_t n = fread(buf, 1, sizeof buf, in);
        if (!n) {
            ok = !ferror(in);
            break;
        }
        ok = fwrite(buf, 1, n, out) == n;
    }
    if (in) fclose(in);
    if (!out)
        close(fd);
    else if (fclose(out))
        ok = false;
    if (ok) ok = !link(temp, to);
    unlink(temp);
    free(temp);
    return ok;
}

static I finish_digest(Digest *d) {
    char text[33];
    digest_text(d, text);
    return i_text(text);
}

// Length prefixes make the boundaries of the fields part of the key.
I i_cache_digest(I items, Services *s) {
    Digest d;
    digest_start(&d);
    for (int64_t i = 0; i < ((Array *) items)->length; i++) {
        Bytes *bytes = (Bytes *) i_p_utf8_encode(i_keep(I_ITEM(items, i)), NULL);
        size_t n = (size_t) bytes->length;
        digest_update(&d, &n, sizeof n);
        digest_update(&d, bytes->bytes, n);
        i_drop((I) bytes);
    }
    i_drop(items);
    return finish_digest(&d);
}

// An archive can be much larger than a program. Hash one block at a time.
I i_cache_contents(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    FILE *file = name && !stat(name, &st) && S_ISREG(st.st_mode) ? fopen(name, "rb") : NULL;
    free(name);
    if (!file) return i_text("");
    Digest d;
    digest_start(&d);
    unsigned char bytes[32768];
    size_t n;
    while ((n = fread(bytes, 1, sizeof bytes, file))) digest_update(&d, bytes, n);
    bool ok = !ferror(file);
    if (fclose(file)) ok = false;
    I result = finish_digest(&d);
    if (ok) return result;
    i_drop(result);
    return i_text("");
}

I i_cache_stamp(I path, I executable, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool ok = name && !stat(name, &st);
    if (ok && executable == i_true) ok = S_ISREG(st.st_mode) && !access(name, X_OK);
    free(name);
    i_drop(executable);
    if (!ok) return i_text("");
#ifdef __APPLE__
    struct timespec modified = st.st_mtimespec, changed = st.st_ctimespec;
#else
    struct timespec modified = st.st_mtim, changed = st.st_ctim;
#endif
    char stamp[192];
    snprintf(stamp, sizeof stamp, "%ju/%ju/%ju/%ju/%jd.%ld/%jd.%ld", (uintmax_t) st.st_dev, (uintmax_t) st.st_ino,
             (uintmax_t) st.st_size, (uintmax_t) st.st_mode, (intmax_t) modified.tv_sec, modified.tv_nsec,
             (intmax_t) changed.tv_sec, changed.tv_nsec);
    return i_text(stamp);
}

I i_cache_folder(I path, Services *s) {
    char *name = i_c_string(path);
    bool ok = cache_folder(name);
    free(name);
    return i_bool(ok);
}

I i_cache_entry(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool ok = cache_entry(name, &st);
    free(name);
    if (!ok) return i_optional(0);
    I entry = i_set(i_shape(0, "", 2, 0, NULL));
    I_FIELD(entry, 0) = i_int(st.st_size);
    I_FIELD(entry, 1) = i_int(st.st_mtime);
    return i_optional(entry);
}

I i_cache_link(I source, I target, Services *s) {
    char *from = i_c_string(source), *to = i_c_string(target);
    bool ok = cache_link(from, to);
    free(from);
    free(to);
    return i_bool(ok);
}
