// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef I_CACHE_FILES_H
#define I_CACHE_FILES_H

#include <errno.h>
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
#endif
