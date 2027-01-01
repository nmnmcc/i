// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <stdlib.h>
#include <sys/stat.h>

I file_test_protect(I path, Services *s) {
    char *name = i_c_string(path);
    bool ok = name && chmod(name, 0400) == 0;
    free(name);
    return ok ? i_unit : i_panic("Cannot make a file read-only.");
}
