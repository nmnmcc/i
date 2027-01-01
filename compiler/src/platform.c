// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

I i_tool_is_link(I path, Services *s) {
    char *name = i_c_string(path);
    struct stat st;
    bool link = name && !lstat(name, &st) && S_ISLNK(st.st_mode);
    free(name);
    return i_bool(link);
}

I i_tool_absolute(I path, Services *s) {
    char *name = i_c_string(path);
    char *full = name ? realpath(name, NULL) : NULL;
    free(name);
    I value = full ? i_decode((const uint8_t *) full, strlen(full)) : 0;
    free(full);
    return i_optional(value);
}
