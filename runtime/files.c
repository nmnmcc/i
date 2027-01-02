// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// The library defines the error types. C supplies only the path, category and system message.
static I fail(I callback, I path, int code, Services *s) {
    int category = code == ENOENT                    ? 1
                   : code == EACCES || code == EPERM ? 2
                   : code == EISDIR                  ? 3
                   : code == ENOTDIR                 ? 4
                   : code == EEXIST                  ? 5
                   : code == EBUSY                   ? 6
                                                     : 0;
    return i_apply3(callback, i_int(category), path, i_text(strerror(code)), i_keep_services(s));
}

static void changed(void);

static I done(I callback, I path) {
    i_drop(callback);
    i_drop(path);
    changed();
    return i_unit;
}

typedef struct {
    FILE *file;
    I path;
    bool writing;
    char *temporary, *target;
} Stream;

static void discard_file(Stream *stream) {
    if (stream->temporary) unlink(stream->temporary);
    free(stream->temporary);
    free(stream->target);
    stream->temporary = stream->target = NULL;
}

static void dispose(void *p) {
    I_LOCKED;
    Stream *stream = p;
    if (stream->file) fclose(stream->file);
    discard_file(stream);
    i_drop(stream->path);
    free(stream);
}

I i_p_file_open(I path, I mode, I failure, Services *s) {
    int64_t how = i_to_int(mode);
    i_drop(mode);
    char *name = i_c_string(i_keep(path));
    struct stat st;
    FILE *file = NULL;
    char *temporary = NULL;
    if (name) {
        if (!stat(name, &st) && S_ISDIR(st.st_mode))
            errno = EISDIR;
        else if (how == 3) {
            // Keep the original file readable until the producer returns.
            const char *slash = strrchr(name, '/');
            size_t n = slash ? (size_t) (slash - name) + 1 : 0;
            temporary = malloc(n + 16);
            if (!temporary) abort();
            memcpy(temporary, name, n);
            strcpy(temporary + n, ".i-write-XXXXXX");
            int fd = mkstemp(temporary);
            if (fd >= 0 && !(file = fdopen(fd, "wb"))) {
                int error = errno;
                close(fd);
                unlink(temporary);
                errno = error;
            }
        } else
            file = fopen(name, how == 1 ? "wb" : how == 2 ? "ab" : "rb");
    }
    int code = errno;
    if (!file) {
        free(temporary);
        free(name);
        return fail(failure, path, code == ENOTDIR ? ENOENT : code, s);
    }
    fcntl(fileno(file), F_SETFD, FD_CLOEXEC);
    Stream *stream = malloc(sizeof *stream);
    if (!stream) abort();
    *stream = (Stream) {file, path, how != 0, temporary, temporary ? name : NULL};
    if (!temporary) free(name);
    i_drop(failure);
    return i_host(stream, dispose);
}

static I finish(I handle, I failure, Services *s, I value) {
    int code = errno;
    Stream *stream = ((Host *) handle)->pointer;
    if (!value && !i_leaving.why) {
        I path = i_keep(i_shared(stream->path));
        i_drop(handle);
        return fail(failure, path, code ? code : EIO, s);
    }
    i_drop(handle);
    i_drop(failure);
    return value;
}

I i_p_file_close(I handle, I failure, Services *s) {
    I_LOCKED;
    Stream *stream = ((Host *) handle)->pointer;
    int closed = stream->file ? fclose(stream->file) : 0;
    stream->file = NULL;
    int error = errno;
    if (stream->temporary)
        discard_file(stream);
    else if (!closed && stream->writing)
        changed();
    errno = error;
    return finish(handle, failure, s, closed ? 0 : i_unit);
}

I i_p_file_commit(I handle, I failure, Services *s) {
    I_LOCKED;
    Stream *stream = ((Host *) handle)->pointer;
    int code = fclose(stream->file);
    stream->file = NULL;
    if (!code) code = rename(stream->temporary, stream->target);
    if (!code) {
        free(stream->temporary);
        stream->temporary = NULL;
        discard_file(stream);
    }
    return finish(handle, failure, s, code ? 0 : i_unit);
}

I i_p_file_read(I handle, I failure, Services *s) {
    I_LOCKED;
    Stream *stream = ((Host *) handle)->pointer;
    FILE *file = stream->file;
    if (!file) errno = EBADF;
    return finish(handle, failure, s, file ? i_read_stream(file) : 0);
}

I i_p_file_write(I handle, I data, I failure, Services *s) {
    I_LOCKED;
    Stream *stream = ((Host *) handle)->pointer;
    Bytes *b = (Bytes *) data;
    bool ok = stream->file && fwrite(b->bytes, 1, (size_t) b->length, stream->file) == (size_t) b->length;
    if (!stream->file) errno = EBADF;
    i_drop(data);
    return finish(handle, failure, s, ok ? i_unit : 0);
}

I i_p_file_each(I handle, I lines, I action, I failure, Services *s) {
    I_LOCKED;
    FILE *file = ((Stream *) ((Host *) handle)->pointer)->file;
    bool line = i_equal(lines, i_true), first = true;
    i_drop(lines);
    char *buffer = NULL;
    size_t room = 0;
    I result = i_unit;
    while (file) {
        I item;
        if (line) {
            ssize_t n = getline(&buffer, &room, file);
            if (n < 0) break;
            if (n && buffer[n - 1] == '\n') --n;
            if (n && buffer[n - 1] == '\r') --n;
            int mark = first && n >= 3 && !memcmp(buffer, "\xef\xbb\xbf", 3) ? 3 : 0;
            item = i_decode((uint8_t *) buffer + mark, (size_t) n - mark);
        } else {
            Bytes *b = (Bytes *) i_bytes(65536);
            b->length = (int64_t) fread(b->bytes, 1, 65536, file);
            item = (I) b;
            if (!b->length) {
                i_drop(item);
                break;
            }
        }
        first = false;
        I unit = I_FREELY(i_apply1(i_keep(action), item, i_keep_services(s)));
        if (!unit) {
            result = 0;
            break;
        }
        i_drop(unit);
    }
    if (!file || ferror(file)) result = 0;
    free(buffer);
    i_drop(action);
    return finish(handle, failure, s, result);
}

I i_p_file_stat(I path, I failure, Services *s) {
    char *name = i_c_string(i_keep(path));
    struct stat st;
    bool found = name && !stat(name, &st);
    int code = errno;
    free(name);
    if (!found) return fail(failure, path, code, s);
    i_drop(path);
    i_drop(failure);
    I result = i_set(i_shape(0, NULL, 3, 0, NULL));
    bool directory = S_ISDIR(st.st_mode);
    I_FIELD(result, 0) = i_bool(directory);
    I_FIELD(result, 1) = i_int(directory ? 0 : st.st_size);
#ifdef __APPLE__
    struct timespec at = st.st_mtimespec;
#else
    struct timespec at = st.st_mtim;
#endif
    I_FIELD(result, 2) = i_int(at.tv_sec * 1000 + at.tv_nsec / 1000000);
    return result;
}

I i_p_is_file(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool file = name && !stat(name, &st) && S_ISREG(st.st_mode);
    free(name);
    return i_bool(file);
}

static bool special(const char *name) { return !strcmp(name, ".") || !strcmp(name, ".."); }

I i_p_file_list(I path, I failure, Services *s) {
    char *name = i_c_string(i_keep(path));
    DIR *dir = name ? opendir(name) : NULL;
    int code = errno;
    free(name);
    if (!dir) return fail(failure, path, code, s);
    I values = i_array(0, 8);
    for (;;) {
        errno = 0;
        struct dirent *item = readdir(dir);
        if (!item) break;
        if (!special(item->d_name)) values = i_p_array_push(values, i_text(item->d_name), s);
    }
    code = errno;
    closedir(dir);
    if (code) {
        i_drop(values);
        return fail(failure, path, code, s);
    }
    i_drop(failure);
    i_drop(path);
    return values;
}

I i_p_mkdir(I path, I failure, Services *s) {
    char *name = i_c_string(i_keep(path));
    if (!name || !*name) {
        free(name);
        return fail(failure, path, EINVAL, s);
    }
    for (char *p = name + 1;; p++) {
        if (*p && *p != '/') continue;
        char saved = *p;
        *p = 0;
        struct stat st;
        if (mkdir(name, 0777) && (errno != EEXIST || stat(name, &st) || !S_ISDIR(st.st_mode))) {
            int code = errno;
            free(name);
            return fail(failure, path, code, s);
        }
        if (!saved) break;
        *p = saved;
    }
    free(name);
    return done(failure, path);
}

I i_p_temp_dir(I prefix, I failure, Services *s) {
    char *stem = i_c_string(i_keep(prefix));
    if (!stem || strchr(stem, '/')) {
        free(stem);
        return fail(failure, prefix, EINVAL, s);
    }
    const char *root = getenv("TMPDIR");
    if (!root || !*root) root = "/tmp";
    char *name = NULL;
    if (asprintf(&name, "%s%s%sXXXXXX", root, root[strlen(root) - 1] == '/' ? "" : "/", stem) < 0) abort();
    free(stem);
    I result;
    if (!mkdtemp(name))
        result = fail(failure, prefix, errno, s);
    else {
        done(failure, prefix);
        result = i_text(name);
    }
    free(name);
    return result;
}

I i_p_file_transfer(I from, I to, I move, I failure, Services *s) {
    bool rename_file = i_equal(move, i_true);
    i_drop(move);
    char *source = i_c_string(i_keep(from)), *target = i_c_string(i_keep(to));
    struct stat a, b;
    bool destination = false, ok = false;
    if (source && !stat(source, &a)) {
        bool exists = target && !stat(target, &b);
        destination = true;
        if (!target)
            errno = EINVAL;
        else if (rename_file && S_ISDIR(a.st_mode) && exists)
            errno = EEXIST;
        else if (exists && S_ISDIR(b.st_mode))
            errno = EISDIR;
        else if (rename_file)
            ok = rename(source, target) == 0;
        else if (S_ISDIR(a.st_mode)) {
            destination = false;
            errno = EISDIR;
        } else if (exists && a.st_dev == b.st_dev && a.st_ino == b.st_ino)
            errno = EINVAL;
        else {
            FILE *in = fopen(source, "rb");
            if (!in)
                destination = false;
            else {
                FILE *out = fopen(target, "wb");
                if (out) {
                    unsigned char *chunk = malloc(65536);
                    if (!chunk) abort();
                    ok = true;
                    size_t n;
                    while ((n = fread(chunk, 1, 65536, in))) {
                        if (fwrite(chunk, 1, n, out) != n) {
                            ok = false;
                            break;
                        }
                    }
                    if (ferror(in)) {
                        destination = false;
                        ok = false;
                    }
                    free(chunk);
                    if (fclose(out)) ok = false;
                }
                fclose(in);
            }
        }
    }
    int code = errno;
    free(source);
    free(target);
    i_drop(destination ? from : to);
    I path = destination ? to : from;
    return ok ? done(failure, path) : fail(failure, path, code, s);
}

// Descend using directory descriptors. Never follow a link belonging to the tree.
static int remove_entry(int parent, const char *name) {
    struct stat info;
    if (fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW)) return errno == ENOENT ? 0 : errno;
    if (!S_ISDIR(info.st_mode)) return unlinkat(parent, name, 0) ? errno : 0;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0) return errno;
    DIR *dir = fdopendir(fd);
    if (!dir) {
        int code = errno;
        close(fd);
        return code;
    }
    int code = 0;
    for (;;) {
        errno = 0;
        struct dirent *item = readdir(dir);
        if (!item) {
            code = errno;
            break;
        }
        if (special(item->d_name)) continue;
        code = remove_entry(fd, item->d_name);
        if (code) break;
    }
    closedir(dir);
    if (!code && unlinkat(parent, name, AT_REMOVEDIR)) code = errno;
    return code;
}

static bool protected_directory(const char *name) {
    struct stat st;
    if (lstat(name, &st) || !S_ISDIR(st.st_mode)) return false;
    char absolute[PATH_MAX], here[PATH_MAX];
    if (!realpath(name, absolute) || !getcwd(here, sizeof here)) return true;
    size_t n = strlen(absolute);
    return n == 1 || (!strncmp(absolute, here, n) && (!here[n] || here[n] == '/'));
}

I i_p_file_remove(I path, I recursive, I failure, Services *s) {
    bool all = i_equal(recursive, i_true);
    i_drop(recursive);
    char *name = i_c_string(i_keep(path));
    if (!name || !*name) {
        free(name);
        return fail(failure, path, EINVAL, s);
    }
    size_t n = strlen(name);
    while (n > 1 && name[n - 1] == '/') name[--n] = 0;
    int code = 0;
    if (!all) {
        struct stat info;
        if (!lstat(name, &info) && S_ISDIR(info.st_mode))
            code = EISDIR;
        else if (unlink(name)) {
            code = errno;
            if (code == ENOENT) {
                char *slash = strrchr(name, '/');
                if (slash) *slash = 0;
                if (!slash || slash == name || (!stat(name, &info) && S_ISDIR(info.st_mode))) code = 0;
            }
        }
    } else if (protected_directory(name))
        code = EBUSY;
    else
        code = remove_entry(AT_FDCWD, name);
    free(name);
    return code ? fail(failure, path, code, s) : done(failure, path);
}

// A watch compares sorted directory entries. A write by this process also collects a
// snapshot before returning, including when two operations occur in the same turn.
typedef struct {
    char *path;
    struct timespec time;
    off_t size;
    ino_t id;
} EntryInfo;

typedef struct {
    EntryInfo *items;
    size_t size, capacity;
} Snapshot;

typedef struct Watch {
    struct Watch *next;
    char *name;
    Snapshot before;
    I events;
} Watch;

static Watch *watches;

static void discard(Snapshot old) {
    for (size_t i = 0; i < old.size; i++) free(old.items[i].path);
    free(old.items);
}

static void collect(Snapshot *all, const char *name) {
    struct stat st;
    if (lstat(name, &st)) return;
    if (all->size == all->capacity) {
        all->capacity = all->capacity ? 2 * all->capacity : 16;
        all->items = realloc(all->items, all->capacity * sizeof(EntryInfo));
        if (!all->items) abort();
    }
#ifdef __APPLE__
    struct timespec time = st.st_mtimespec;
#else
    struct timespec time = st.st_mtim;
#endif
    if (S_ISDIR(st.st_mode)) time = (struct timespec) {0};
    all->items[all->size++] = (EntryInfo) {strdup(name), time, st.st_size, st.st_ino};
    if (!S_ISDIR(st.st_mode)) return;
    DIR *dir = opendir(name);
    if (!dir) return;
    struct dirent *item;
    while ((item = readdir(dir))) {
        if (special(item->d_name)) continue;
        char *child = NULL;
        if (asprintf(&child, "%s%s%s", name, name[strlen(name) - 1] == '/' ? "" : "/", item->d_name) < 0) abort();
        collect(all, child);
        free(child);
    }
    closedir(dir);
}

static int order(const void *a, const void *b) { return strcmp(((EntryInfo *) a)->path, ((EntryInfo *) b)->path); }

static Snapshot snapshot(const char *name) {
    Snapshot after = {0};
    collect(&after, name);
    if (after.size > 1) qsort(after.items, after.size, sizeof(EntryInfo), order);
    return after;
}

static void event(Watch *w, int kind, const char *path) {
    w->events = i_p_array_push(w->events, i_pair(i_int(kind), i_text(path)), NULL);
}

static void refresh(Watch *w) {
    Snapshot old = w->before, next = snapshot(w->name);
    size_t i = 0, j = 0;
    while (i < old.size || j < next.size) {
        EntryInfo *a = i < old.size ? old.items + i : NULL, *b = j < next.size ? next.items + j : NULL;
        int cmp = !a ? 1 : !b ? -1 : order(a, b);
        if (cmp < 0)
            event(w, 2, a->path);
        else if (cmp > 0)
            event(w, 0, b->path);
        else if (a->time.tv_sec != b->time.tv_sec || a->time.tv_nsec != b->time.tv_nsec || a->size != b->size ||
                 a->id != b->id)
            event(w, 1, a->path);
        if (cmp <= 0) i++;
        if (cmp >= 0) j++;
    }
    discard(old);
    w->before = next;
}

static void changed(void) {
    I_LOCKED;
    for (Watch *w = watches; w; w = w->next) refresh(w);
}

static void unwatch(void *pointer) {
    I_LOCKED;
    Watch *watch = pointer;
    Watch **link = &watches;
    while (*link != watch) link = &(*link)->next;
    *link = watch->next;
    free(watch->name);
    discard(watch->before);
    i_drop(watch->events);
    free(watch);
}

I i_p_watch(I path, I failure, Services *s) {
    I_LOCKED;
    char *name = i_c_string(i_keep(path));
    struct stat st;
    if (!name || stat(name, &st)) {
        int code = errno;
        free(name);
        return fail(failure, path, code, s);
    }
    i_drop(failure);
    i_drop(path);
    Watch *watch = malloc(sizeof *watch);
    if (!watch) abort();
    *watch = (Watch) {watches, name, snapshot(name), i_array(0, 1)};
    watches = watch;
    return i_host(watch, unwatch);
}

I i_p_changes(I handle, Services *s) {
    I_LOCKED;
    Watch *watch = ((Host *) handle)->pointer;
    while (!((Array *) watch->events)->length) {
        if (!i_delay(20, NULL)) {
            i_drop(handle);
            return 0;
        }
        refresh(watch);
    }
    I events = watch->events;
    watch->events = i_array(0, 1);
    i_drop(handle);
    return events;
}
