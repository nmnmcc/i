// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "float_text.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int i_float_text(double value, char text[32]) {
    if (isnan(value)) return snprintf(text, 32, "math.nan");
    if (isinf(value)) return snprintf(text, 32, "%smath.infinity", value < 0 ? "-" : "");
    for (int precision = 1; precision <= 17; precision++) {
        snprintf(text, 32, "%.*g", precision, value);
        if (strtod(text, NULL) == value) break;
    }
    {
        char *exp = strchr(text, 'e');
        if (exp && atoi(exp + 1) >= 0 && atoi(exp + 1) < 17) {
            snprintf(text, 32, "%.0f", value);
            exp = NULL;
        } else if (exp) {
            int power = atoi(exp + 1);
            snprintf(exp, 32 - (exp - text), "e%d", power);
        }
        if (!strchr(text, '.')) {
            if (!exp)
                strcat(text, ".0");
            else {
                memmove(exp + 2, exp, strlen(exp) + 1);
                memcpy(exp, ".0", 2);
            }
        }
    }
    return (int) strlen(text);
}
