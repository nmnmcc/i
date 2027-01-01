// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

// The compiler reports the inputs it discovers, even on an unsuccessful build.
// Closing the pipe starts the watch. Only the test process can still be running.
static FILE *inputs;
Names *observed;

void watch_input(Text path, bool package) {
    if (observed && !package && index_of(*observed, path) < 0) push(*observed, copy(path, strlen(path)));
    if (inputs) {
        fputc(package ? '+' : '-', inputs);
        fwrite(path, strlen(path) + 1, 1, inputs);
        fflush(inputs);
    }
}

void watch_ready(void) {
    if (inputs) fclose(inputs);
    inputs = NULL;
}

typedef struct {
    Text path;
    ino_t inode;
    off_t size;
    struct timespec modified;
} Stamp;

typedef VECTOR(Stamp) Files;

typedef struct {
    Names packages, reads;
    Files before;
} Watch;

static void record(Files *files, Text path) {
    Stamp s = {.path = path};
    struct stat st;
    if (!stat(path, &st)) {
        s.inode = st.st_ino;
        s.size = st.st_size;
#ifdef __APPLE__
        s.modified = st.st_mtimespec;
#else
        s.modified = st.st_mtim;
#endif
    }
    push(*files, s);
}

static void sources(Files *files, Text path) {
    DIR *dir = opendir(path);
    if (!dir) return;
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        Text name = entry->d_name;
        if (*name == '.') continue;
        Text child = fmt("%s/%s", path, name);
        struct stat st;
        if (lstat(child, &st)) continue;
        if (S_ISDIR(st.st_mode))
            sources(files, child);
        else if (ends(name, ".i") || ends(name, ".c") || ends(name, ".h"))
            record(files, child);
    }
    closedir(dir);
}

static void package_files(Files *files, Text root) {
    record(files, fmt("%s/i.toml", root));
    record(files, fmt("%s/i.lock", root));
    sources(files, fmt("%s/src", root));
}

static int compare(const void *x, const void *y) { return strcmp(((Stamp *) x)->path, ((Stamp *) y)->path); }

// Compare two sorted lists. A replacement by rename can have the same
// modification time and length, so compare the file numbers as well.
static Names changed(Watch *watch) {
    Files now = {0}, old = watch->before;
    each (i, watch->packages) package_files(&now, watch->packages.items[i]);
    each (i, watch->reads) record(&now, watch->reads.items[i]);
    if (now.len > 1) qsort(now.items, now.len, sizeof(Stamp), compare);
    Names paths = {0};
    int i = 0, j = 0;
    while (i < old.len || j < now.len) {
        Stamp *a = i < old.len ? &old.items[i] : NULL, *b = j < now.len ? &now.items[j] : NULL;
        int order = !b ? -1 : !a ? 1 : compare(a, b);
        if (order <= 0) ++i;
        if (order >= 0) ++j;
        if (!order && a->inode == b->inode && a->size == b->size && a->modified.tv_sec == b->modified.tv_sec &&
            a->modified.tv_nsec == b->modified.tv_nsec)
            continue;
        Text path = order <= 0 ? a->path : b->path;
        if (!paths.len || !same(paths.items[paths.len - 1], path)) push(paths, path);
    }
    return paths;
}

static volatile sig_atomic_t stop;

static void interrupt(int number) { stop = number; }

static bool finished(pid_t child) {
    pid_t result = waitpid(child, NULL, WNOHANG);
    return result > 0 || (result < 0 && errno == ECHILD);
}

static void cancel(pid_t child) {
    kill(child, stop ? stop : SIGTERM);
    for (int i = 0; i < 50; i++) {
        if (finished(child)) return;
        usleep(20000);
    }
    kill(-child, SIGKILL);
    while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {
    }
}

static void observe(pid_t child, int fd) {
    Watch watch = {0};
    FILE *pipe = fdopen(fd, "r");
    if (!pipe) fatal("Cannot open the input list.");
    char *line = NULL;
    size_t size = 0;
    ssize_t count;
    char cwd[PATH_MAX];
    if (!getcwd(cwd, sizeof cwd)) fatal("Cannot find the working directory.");
    size_t prefix = strlen(cwd);
    while (!stop && (count = getdelim(&line, &size, 0, pipe)) > 0) {
        Text name = line + 1;
        if (count < 2 || line[count - 1]) continue;
        if (!strncmp(name, cwd, prefix) && name[prefix] == '/') name += prefix + 1;
        while (!strncmp(name, "./", 2)) name += 2;
        Names *paths = *line == '+' ? &watch.packages : &watch.reads;
        if (index_of(*paths, name) >= 0) continue;
        Text path = copy(name, strlen(name));
        push(*paths, path);
        if (*line == '+')
            package_files(&watch.before, path);
        else
            record(&watch.before, path);
    }
    free(line);
    fclose(pipe);
    if (watch.before.len > 1) qsort(watch.before.items, watch.before.len, sizeof(Stamp), compare);
    bool running = true;
    while (!stop) {
        if (running && finished(child)) {
            running = false;
            fprintf(stderr, "Waiting for a change.\n");
        }
        Mark start = arena_mark();
        if (changed(&watch).len) {
            usleep(50000);
            Names names = changed(&watch);
            if (names.len) {
                fprintf(stderr, "\nChanged: ");
                each (i, names) {
                    Text name = names.items[i];
                    fprintf(stderr, "%s%s", i ? ", " : "", !strncmp(name, "./", 2) ? name + 2 : name);
                }
                fputc('\n', stderr);
                break;
            }
        }
        arena_release(start);
        usleep(100000);
    }
    if (running) cancel(child);
}

// Return to the normal compiler driver in a fresh child on each change.
// The parent owns no syntax trees, result cache or test resources.
void watch_tests(void) {
    struct sigaction action = {.sa_handler = interrupt};
    sigemptyset(&action.sa_mask);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);
    while (!stop) {
        Mark start = arena_mark();
        int channel[2];
        if (pipe(channel)) fatal("Cannot open the input list.");
        pid_t child = fork();
        if (child < 0) fatal("Cannot start the tests.");
        if (!child) {
            setpgid(0, 0);
            signal(SIGINT, SIG_DFL);
            signal(SIGTERM, SIG_DFL);
            close(channel[0]);
            fcntl(channel[1], F_SETFD, FD_CLOEXEC);
            inputs = fdopen(channel[1], "w");
            if (!inputs) fatal("Cannot record test inputs.");
            return;
        }
        close(channel[1]);
        observe(child, channel[0]);
        arena_release(start);
    }
    exit(128 + stop);
}
