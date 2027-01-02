// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    uint8_t *data;
    size_t start, end, capacity;
} Buffer;

typedef struct {
    pid_t pid;
    int input, output, errors, status;
    bool grouped, exited, ended, collect;
    Buffer out, err;
} Process;

static void shut(int *fd) {
    if (*fd >= 0) close(*fd);
    *fd = -1;
}

static void reap(Process *p, bool wait) {
    if (p->exited) return;
    int status;
    pid_t pid;
    do pid = waitpid(p->pid, &status, wait ? 0 : WNOHANG);
    while (pid < 0 && errno == EINTR);
    if (!pid) return;
    p->exited = true;
    p->status = pid < 0 ? 1 : WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    shut(&p->input);
}

static void send_signal(Process *p, int signal) {
    if (p->ended) return;
    if (p->grouped)
        kill(-p->pid, signal);
    else if (!p->exited)
        kill(p->pid, signal);
}

static void dispose(void *pointer) {
    I_LOCKED;
    Process *p = pointer;
    if (!p->exited) {
        send_signal(p, SIGKILL);
        reap(p, true);
    }
    shut(&p->input);
    shut(&p->output);
    shut(&p->errors);
    free(p->out.data);
    free(p->err.data);
    free(p);
}

// A relative path with a slash is relative to the child's directory. Only
// absolute entries of PATH take part in looking up a bare program name.
static char *find(const char *program) {
    if (strchr(program, '/')) return strdup(program);
    const char *path = getenv("PATH");
    while (path && *path) {
        size_t n = strcspn(path, ":");
        if (*path == '/') {
            char *file = malloc(n + strlen(program) + 2);
            if (!file) abort();
            memcpy(file, path, n);
            file[n] = '/';
            strcpy(file + n + 1, program);
            struct stat st;
            if (!stat(file, &st) && S_ISREG(st.st_mode) && !access(file, X_OK)) return file;
            free(file);
        }
        path += n + (path[n] == ':');
    }
    return NULL;
}

// The fourth pipe closes on successful exec. Otherwise the parent gets the
// actual error from chdir, redirection, or exec before returning a handle.
static int launch(Process *p, char *path, char **args, char **vars, char *dir) {
    int pipes[4][2] = {{-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}};
    int code = 0;
    for (int j = p->grouped ? 0 : 3; j < 4; j++) {
        if (i_pipe(pipes[j])) {
            code = errno;
            goto done;
        }
    }
    p->pid = fork();
    if (p->pid < 0) {
        code = errno;
        goto done;
    }
    if (!p->pid) {
        signal(SIGINT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        sigset_t ours; // the processor that has started the program does not take them
        sigemptyset(&ours);
        sigaddset(&ours, SIGINT);
        sigaddset(&ours, SIGTERM);
        sigprocmask(SIG_UNBLOCK, &ours, NULL);
        if (p->grouped) {
            if (setsid() < 0) goto failed;
            for (int j = 0; j < 3; j++)
                if (dup2(pipes[j][j != 0], j) < 0) goto failed;
        }
        if (*dir && chdir(dir)) goto failed;
        for (size_t j = 0; vars[j]; j += 2)
            if (setenv(vars[j], vars[j + 1], 1)) goto failed;
        execv(path, args);
    failed:
        code = errno;
        while (write(pipes[3][1], &code, sizeof code) < 0 && errno == EINTR) {
        }
        _exit(127);
    }
    shut(&pipes[3][1]);
    ssize_t count;
    do count = read(pipes[3][0], &code, sizeof code);
    while (count < 0 && errno == EINTR);
    if (count < 0) {
        code = errno;
        kill(p->pid, SIGKILL);
    }
    if (!code && p->grouped) {
        int *ends[] = {&p->input, &p->output, &p->errors};
        for (int j = 0; j < 3; j++) {
            int fd = pipes[j][j == 0];
            if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0) {
                code = errno;
                send_signal(p, SIGKILL);
                break;
            }
            *ends[j] = fd;
            pipes[j][j == 0] = -1;
        }
    }
    if (code) reap(p, true);
done:
    for (int j = 0; j < 4; j++)
        for (int k = 0; k < 2; k++) shut(&pipes[j][k]);
    return code;
}

I i_p_spawn(I program, I arguments, I directory, I variables, I console, Services *s) {
    int64_t argc = ((Array *) arguments)->length, nvars = ((Array *) variables)->length;
    char **args = calloc(argc + 2, sizeof *args), **vars = calloc(nvars * 2 + 1, sizeof *vars);
    if (!args || !vars) abort();
    char *dir = i_c_string(directory);
    args[0] = i_c_string(program);
    bool valid = dir && args[0];
    for (int64_t j = 0; j < argc; j++) {
        args[j + 1] = i_c_string(i_keep(I_ITEM(arguments, j)));
        if (!args[j + 1]) valid = false;
    }
    for (int64_t j = 0; j < 2 * nvars; j++) {
        vars[j] = i_c_string(i_keep(I_FIELD(I_ITEM(variables, j / 2), j % 2)));
        if (!vars[j]) valid = false;
    }
    i_drop(arguments);
    i_drop(variables);
    char *path = valid ? find(args[0]) : NULL;
    I result;
    if (!valid)
        result = i_text("A command cannot contain a null character.");
    else if (!path) {
        size_t length = strlen(args[0]) + 64;
        char *message = malloc(length);
        if (!message) abort();
        snprintf(message, length, "'%s' is not in a directory of PATH.", args[0]);
        result = i_text(message);
        free(message);
    } else {
        Process *p = calloc(1, sizeof *p);
        if (!p) abort();
        p->grouped = console != i_true;
        p->input = p->output = p->errors = -1;
        int code = launch(p, path, args, vars, dir);
        if (!code)
            result = i_host(p, dispose);
        else {
            p->exited = true;
            dispose(p);
            result = i_text(strerror(code));
        }
    }
    i_drop(console);
    for (int64_t j = 0; j <= argc; j++) free(args[j]);
    for (int64_t j = 0; j < 2 * nvars; j++) free(vars[j]);
    free(args);
    free(vars);
    free(dir);
    free(path);
    return result;
}

// Drain both pipes while feeding input. A child can fill either pipe before
// it reads its first byte. Only the interactive stderr stream has a size limit.
static void drain(int *fd, Buffer *b, size_t limit) {
    if (*fd < 0) return;
    uint8_t block[16384];
    for (int j = 0; j < 8; j++) {
        ssize_t n = read(*fd, block, sizeof block);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
        if (n <= 0) {
            shut(fd);
            return;
        }
        if (limit && b->end + n > b->start + limit) b->start = b->end + n - limit;
        if (b->end + n > b->capacity && b->start) {
            memmove(b->data, b->data + b->start, b->end - b->start);
            b->end -= b->start;
            b->start = 0;
        }
        if (b->end + n > b->capacity) {
            b->capacity = 2 * (b->end + n);
            b->data = realloc(b->data, b->capacity);
            if (!b->data) abort();
        }
        memcpy(b->data + b->end, block, n);
        b->end += n;
    }
}

static void pump(Process *p) {
    drain(&p->output, &p->out, 0);
    drain(&p->errors, &p->err, p->collect ? 0 : 65536);
    reap(p, false);
}

static bool more(Process *p, bool writing) {
    struct pollfd fds[3];
    nfds_t n = 0;
    if (writing && p->input >= 0) fds[n++] = (struct pollfd) {p->input, POLLOUT, 0};
    if (p->output >= 0) fds[n++] = (struct pollfd) {p->output, POLLIN, 0};
    if (p->errors >= 0) fds[n++] = (struct pollfd) {p->errors, POLLIN, 0};
    return i_poll(fds, n, n ? 20 : 2);
}

static I text(Buffer *buffer) {
    if (buffer->start == buffer->end) return i_text("");
    return i_decode(buffer->data + buffer->start, buffer->end - buffer->start);
}

static void stop(Process *p, bool immediately) {
    if (p->ended) return;
    i_current->shield++;
    if (!immediately) {
        send_signal(p, SIGTERM);
        struct timespec begin, now;
        clock_gettime(CLOCK_MONOTONIC, &begin);
        for (;;) {
            pump(p);
            if (p->exited && (!p->grouped || kill(-p->pid, 0) < 0)) break;
            clock_gettime(CLOCK_MONOTONIC, &now);
            if ((now.tv_sec - begin.tv_sec) * 1000 + (now.tv_nsec - begin.tv_nsec) / 1000000 >= 5000) break;
            i_delay(10, NULL);
        }
    }
    send_signal(p, SIGKILL);
    while (!p->exited) {
        pump(p);
        if (!p->exited) i_delay(1, NULL);
    }
    pump(p);
    shut(&p->output);
    shut(&p->errors);
    p->ended = true;
    i_current->shield--;
}

static bool feed(Process *p, Bytes *input) {
    for (int64_t i = 0; i < input->length;) {
        pump(p);
        if (p->input < 0) return false;
        ssize_t n = write(p->input, input->bytes + i, (size_t) (input->length - i));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (!more(p, true)) return false;
        } else if (n <= 0) {
            shut(&p->input);
            return false;
        } else
            i += n;
    }
    return p->input >= 0;
}

I i_p_finish_process(I handle, I data, Services *s) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    p->collect = true;
    feed(p, (Bytes *) data);
    i_drop(data);
    shut(&p->input);
    while (!i_leaving.why) {
        pump(p);
        if (p->exited && p->output < 0 && p->errors < 0) break;
        if (!more(p, false)) break;
    }
    I result = 0;
    if (i_leaving.why)
        stop(p, false);
    else {
        p->ended = true;
        result = i_set(i_shape(0, NULL, 3, 0, NULL));
        I_FIELD(result, 0) = i_int(p->status);
        I_FIELD(result, 1) = text(&p->out);
        I_FIELD(result, 2) = text(&p->err);
    }
    i_drop(handle);
    return result;
}

I i_p_close_input(I handle, Services *s) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    shut(&p->input);
    i_drop(handle);
    return i_unit;
}

I i_p_write_input(I handle, I data, Services *s) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    bool ok = feed(p, (Bytes *) data);
    i_drop(data);
    i_drop(handle);
    return i_leaving.why ? 0 : i_bool(ok);
}

static I read_output(I handle, bool line) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    Buffer *b = &p->out;
    I value = 0;
    for (;;) {
        pump(p);
        size_t n = b->end - b->start;
        if (n) {
            uint8_t *data = b->data + b->start;
            if (!line) {
                Bytes *out = (Bytes *) i_bytes(n);
                memcpy(out->bytes, data, n);
                value = (I) out;
                b->start = b->end;
                break;
            }
            uint8_t *lf = memchr(data, '\n', n);
            if (lf || p->output < 0) {
                size_t length = lf ? (size_t) (lf - data) : n;
                b->start += length + (lf != NULL);
                if (length && data[length - 1] == '\r') length--;
                value = i_decode(data, length);
                break;
            }
        }
        if (p->output < 0 || !more(p, false)) break;
    }
    i_drop(handle);
    return i_leaving.why ? 0 : i_optional(value);
}

I i_p_read_output(I handle, Services *s) { return read_output(handle, false); }

I i_p_read_output_line(I handle, Services *s) { return read_output(handle, true); }

I i_p_error_output(I handle, Services *s) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    pump(p);
    I result = text(&p->err);
    i_drop(handle);
    return result;
}

I i_p_wait_process(I handle, Services *s) {
    I_LOCKED;
    Process *p = ((Host *) handle)->pointer;
    for (;;) {
        pump(p);
        if (p->exited || !more(p, false)) break;
    }
    if (i_leaving.why && !p->grouped) stop(p, false);
    I result = i_leaving.why ? 0 : i_int(p->status);
    i_drop(handle);
    return result;
}

I i_p_kill_process(I handle, Services *s) {
    I_LOCKED;
    stop(((Host *) handle)->pointer, true);
    i_drop(handle);
    return i_unit;
}

I i_p_end_process(I handle, Services *s) {
    I_LOCKED;
    stop(((Host *) handle)->pointer, false);
    i_drop(handle);
    return i_unit;
}
