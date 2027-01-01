// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include "foreground.h"
#include <stdlib.h>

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
