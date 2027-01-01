// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

// The terminal signals the foreground group, which includes the program.
// Forward a signal addressed to the compiler by PID. Keep forwarding
// through cleanup so that a second interrupt reaches the program too.
static volatile sig_atomic_t current_program;

typedef struct {
    struct sigaction interrupt, terminate;
} Foreground;

static void forward_signal(int number, siginfo_t *info, void *context) {
    int saved = errno;
    if (current_program && info->si_pid > 0) kill(current_program, number);
    errno = saved;
}

static bool foreground_start(Foreground *state, const char *const *args, const char *directory) {
    sigset_t set, previous;
    sigemptyset(&set);
    sigaddset(&set, SIGINT);
    sigaddset(&set, SIGTERM);
    if (sigprocmask(SIG_BLOCK, &set, &previous)) return false;
    pid_t program = fork();
    if (!program) {
        signal(SIGINT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        sigprocmask(SIG_SETMASK, &previous, NULL);
        if (directory && *directory && chdir(directory)) {
            perror(directory);
            _exit(127);
        }
        execv(args[0], (char *const *) args);
        perror(args[0]);
        _exit(127);
    }
    if (program > 0) {
        current_program = program;
        struct sigaction handler = {.sa_sigaction = forward_signal, .sa_flags = SA_SIGINFO};
        handler.sa_mask = set;
        sigaction(SIGINT, &handler, &state->interrupt);
        sigaction(SIGTERM, &handler, &state->terminate);
    }
    sigprocmask(SIG_SETMASK, &previous, NULL);
    return program > 0;
}

static int foreground_wait(Foreground *state) {
    int status;
    pid_t ended;
    do ended = waitpid(current_program, &status, 0);
    while (ended < 0 && errno == EINTR);
    current_program = 0;
    sigaction(SIGINT, &state->interrupt, NULL);
    sigaction(SIGTERM, &state->terminate, NULL);
    if (ended < 0) return -1;
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
}

// The child owns a copy of the argument vector. The compiler can release
// its own copy before it waits for a long-running command.
I i_tool_foreground(I path, I directory, I arguments, Services *s) {
    int64_t n = ((Array *) arguments)->length;
    char **args = calloc((size_t) n + 2, sizeof *args);
    char *dir = i_c_string(directory);
    if (!args) {
        i_drop(path);
        i_drop(arguments);
        free(dir);
        return i_panic("Out of memory.");
    }
    args[0] = i_c_string(path);
    bool valid = args[0] && dir;
    for (int64_t i = 0; i < n && valid; i++) {
        args[i + 1] = i_c_string(i_keep(I_ITEM(arguments, i)));
        valid = args[i + 1] != NULL;
    }
    i_drop(arguments);
    Foreground state;
    bool started = valid && foreground_start(&state, (const char *const *) args, dir);
    for (int64_t i = 0; i <= n; i++) free(args[i]);
    free(args);
    free(dir);
    return i_int(started ? foreground_wait(&state) : -1);
}
