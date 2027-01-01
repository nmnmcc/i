// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include "../../runtime/digest.h"
#include <errno.h>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>

// Use a length for each part. Two imports joined in different places must not
// give the same identifier, even when some of the inputs are binary.
static void add(Digest *d, Text text) {
    size_t n = strlen(text);
    digest_update(d, &n, sizeof n);
    digest_update(d, text, n);
}

static Text finish(Digest *d) {
    char *key = alloc(33);
    digest_text(d, key);
    return key;
}

static void contents(Digest *d, Text path) {
    FILE *file = fopen(path, "rb");
    if (!file) fatal("%s: %s", path, strerror(errno));
    unsigned char bytes[32768];
    Digest file_digest;
    digest_start(&file_digest);
    size_t n;
    while ((n = fread(bytes, 1, sizeof bytes, file))) digest_update(&file_digest, bytes, n);
    if (ferror(file) || fclose(file)) fatal("Cannot read %s.", path);
    add(d, finish(&file_digest));
}

// Paths are recorded by the read-only file service, including unsuccessful
// lookups. Include metadata for stat and directory queries, and the actual
// contents for regular files. The result itself is also part of the key.
void expansion_inputs(Module *m, Text directory, Text path, Text value) {
    Digest d;
    digest_start(&d);
    add(&d, value);
    FILE *file = fopen(path, "rb");
    if (file) {
        char *name = NULL;
        size_t capacity = 0;
        while (getdelim(&name, &capacity, 0, file) > 0) {
            Text full = *name == '/' ? name : fmt("%s/%s", directory, name);
            struct stat st;
            watch_input(full, false);
            add(&d, name);
            if (stat(full, &st))
                add(&d, strerror(errno));
            else {
#ifdef __APPLE__
                struct timespec stamp = st.st_mtimespec;
#else
                struct timespec stamp = st.st_mtim;
#endif
                digest_update(&d, &stamp.tv_sec, sizeof stamp.tv_sec);
                digest_update(&d, &stamp.tv_nsec, sizeof stamp.tv_nsec);
                digest_update(&d, &st.st_mode, sizeof st.st_mode);
                if (S_ISREG(st.st_mode) && !access(full, R_OK)) contents(&d, full);
            }
        }
        free(name);
        if (ferror(file) || fclose(file)) fatal("Cannot read compile-time inputs.");
    }
    push(m->expansions, finish(&d));
}

static Text code(Module *m) {
    if (m->code) return m->code;
    Digest d;
    digest_start(&d);
    add(&d, m->path);
    add(&d, m->source);
    if (ends(m->file, ".i")) {
        Text companion = fmt("%sc", copy(m->file, strlen(m->file) - 1));
        if (exists(companion)) contents(&d, companion);
    }
    each (i, m->expansions) add(&d, m->expansions.items[i]);
    each (i, m->imports)
        if (m->imports.items[i].module) add(&d, code(m->imports.items[i].module));
    return m->code = finish(&d);
}

static void identify(Node *x, Text base) {
    if (x->form == CALL && same(part(x, 0)->name, "case")) {
        Node *args = part(x, 1);
        Node *test = part(args, 2)->binding;
        Node *type = expand(test->inferred);
        each (k, type->needs)
            if (atom(type->needs.items[k], "#Foreign")) return;
        part(args, 1)->name = fmt("\"%s%s\"", base, code(test->module));
        return;
    }
    each (i, x->parts) identify(part(x, i), base);
}

// A compiler or wrapper can be replaced without changing CC or PATH. Use
// the identity and change time of the file selected by execvp.
static void compiler_id(Digest *d) {
    Text cc = c_compiler(), path = getenv("PATH");
    add(d, cc);
    if (strchr(cc, '/')) path = NULL;
    for (;;) {
        size_t n = path ? strcspn(path, ":") : 0;
        Text file = n ? fmt("%s/%s", copy(path, n), cc) : cc;
        struct stat st;
        if (!stat(file, &st) && S_ISREG(st.st_mode) && !access(file, X_OK)) {
#ifdef __APPLE__
            struct timespec changed = st.st_ctimespec;
#else
            struct timespec changed = st.st_ctim;
#endif
            add(d, file);
            digest_update(d, &st.st_dev, sizeof st.st_dev);
            digest_update(d, &st.st_ino, sizeof st.st_ino);
            digest_update(d, &st.st_size, sizeof st.st_size);
            digest_update(d, &changed.tv_sec, sizeof changed.tv_sec);
            digest_update(d, &changed.tv_nsec, sizeof changed.tv_nsec);
            return;
        }
        if (!path || !path[n]) return;
        path += n + 1;
    }
}

static Text toolchain(Program *p, Text root) {
    if (p->toolchain) return p->toolchain;
    Digest d;
    digest_start(&d);
    Text files[] = {"i",        "libi.a",      "libexpand.a", "libmpdec.a", "libpcre2-16.a", "libnghttp2.a",
                    "libssl.a", "libcrypto.a", NULL};
    for (int n = 0; files[n]; n++) contents(&d, fmt("%s/bin/%s", root, files[n]));
    contents(&d, fmt("%s/runtime/i.h", root));
    contents(&d, fmt("%s/runtime/native.h", root));
    compiler_id(&d);
    Text environment[] = {"PATH", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "NIX_CFLAGS_COMPILE", "NIX_LDFLAGS", NULL};
    for (int n = 0; environment[n]; n++) {
        Text value = getenv(environment[n]);
        add(&d, value ? value : "");
    }
    return p->toolchain = finish(&d);
}

static bool folder(Text path) {
    if (mkdir(path, 0700) && errno != EEXIST) return false;
    struct stat st;
    return !lstat(path, &st) && S_ISDIR(st.st_mode) && st.st_uid == geteuid() && !(st.st_mode & 022);
}

void prepare_cache(Program *p, Text root) {
    if (p->cache) return;
    Text dir = getenv("I_CACHE");
    if (!dir || !*dir) {
        Text home = getenv("HOME");
        if (!home || *home != '/') return;
#ifdef __APPLE__
        Text base = fmt("%s/Library/Caches", home);
#else
        Text base = getenv("XDG_CACHE_HOME");
        if (!base || *base != '/') base = fmt("%s/.cache", home);
#endif
        if (!folder(base)) return;
        dir = fmt("%s/i", base);
    }
    if (*dir != '/' || !folder(dir)) return;
    if (!folder(fmt("%s/expansions", dir)) || !folder(fmt("%s/programs", dir))) return;
    p->cache = dir;
    toolchain(p, root);
}

// Code and syntax arguments have separate keys. A macro that reads files
// runs again against those files, even when its executable hasn't changed.
Text program_key(Program *p, Text source, bool release) {
    if (!p->cache || p->companions.len || p->libraries.len || p->coverage) return NULL;
    Digest d;
    digest_start(&d);
    add(&d, p->toolchain);
    add(&d, release ? "release" : "debug");
    contents(&d, source);
    return fmt("%s/programs/%s", p->cache, finish(&d));
}

Text expansion_key(Text program, Text inputs) {
    if (!program) return NULL;
    Digest d;
    digest_start(&d);
    add(&d, strrchr(program, '/') + 1);
    if (inputs) add(&d, inputs);
    return fmt("%s/../expansions/%s", copy(program, strrchr(program, '/') - program), finish(&d));
}

typedef struct {
    Text name;
    time_t modified;
    off_t size;
} Entry;

static int by_time(const void *a, const void *b) {
    time_t x = ((const Entry *) a)->modified, y = ((const Entry *) b)->modified;
    return (x > y) - (x < y);
}

// Executables can be several megabytes each. Keep recent ones and let the
// compiler recreate an older one when needed.
void cache_executable(Text executable, Text path) {
    if (!path || !reuse(executable, path)) return;
    Text dir = copy(path, strrchr(path, '/') - path);
    DIR *directory = opendir(dir);
    if (!directory) return;
    VECTOR(Entry) files = {0};
    off_t total = 0;
    struct dirent *item;
    while ((item = readdir(directory))) {
        if (strlen(item->d_name) != 32 || strspn(item->d_name, "0123456789ABCDEF") != 32) continue;
        Text name = fmt("%s/%s", dir, item->d_name);
        struct stat st;
        if (!lstat(name, &st) && S_ISREG(st.st_mode) && st.st_uid == geteuid()) {
            push(files, ((Entry) {name, st.st_mtime, st.st_size}));
            total += st.st_size;
        }
    }
    closedir(directory);
    const off_t budget = 256 * 1024 * 1024;
    if (total <= budget) return;
    qsort(files.items, files.len, sizeof(Entry), by_time);
    each (i, files) {
        if (total <= budget * 3 / 4) break;
        if (!unlink(files.items[i].name)) total -= files.items[i].size;
    }
}

// Publish a complete entry atomically. A full or read-only cache cannot
// prevent a build, nor can a cache on a different volume.
bool reuse(Text from, Text to) {
    if (!from || !to) return false;
    struct stat st;
    if (lstat(from, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 022)) return false;
    if (!link(from, to)) return true;
    if (errno != EXDEV) return false;
    Text temp = fmt("%s.XXXXXX", to);
    int fd = mkstemp((char *) temp);
    if (fd < 0) return false;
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
    if (ok && !rename(temp, to)) return true;
    unlink(temp);
    return false;
}

void test_codes(Program *p, Text root, bool release) {
    Digest d;
    digest_start(&d);
    add(&d, release ? "release" : "debug");
    add(&d, toolchain(p, root));
    // The prelude and the host are implicit imports of every program.
    add(&d, code(p->foundation));
    add(&d, code(p->prelude));
    add(&d, code(p->host));
    add(&d, code(p->runner->imports.items[1].module));
    identify(p->runner->body, finish(&d));
}
