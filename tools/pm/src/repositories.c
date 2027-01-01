// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

// Every file is new and is still in the private staging directory.
I pm_protect(I path, Services *s) {
    char *name = i_c_string(path);
    int fd = name ? open(name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) : -1;
    free(name);
    if (fd < 0) return i_false;
    bool ok = fchmod(fd, 0444) == 0;
    close(fd);
    return i_bool(ok);
}
