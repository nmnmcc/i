// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <stdlib.h>
#include <sys/stat.h>

I i_tool_is_link(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool link = name && !lstat(name, &st) && S_ISLNK(st.st_mode);
    free(name);
    return i_bool(link);
}
