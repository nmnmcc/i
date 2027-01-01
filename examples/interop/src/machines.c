// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

I sample_processors(Services *s) {
    long count = sysconf(_SC_NPROCESSORS_ONLN);
    return count < 1 ? i_panic("Cannot count processors.") : i_int(count);
}

I sample_directory(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat info;
    bool found = name && stat(name, &info) == 0 && S_ISDIR(info.st_mode);
    free(name);
    return i_bool(found);
}
