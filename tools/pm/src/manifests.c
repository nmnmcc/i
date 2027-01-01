// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include "tomlc17.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>

// The manifest reader also reads i.lock. Use the library's map constructor
// so that the shape of a map remains private to its implementation.
static I value(toml_datum_t item, I table, Services *s) {
    switch (item.type) {
    case TOML_STRING:
        return i_decode((const uint8_t *) item.u.str.ptr, item.u.str.len);
    case TOML_BOOLEAN:
        return i_bool(item.u.boolean);
    case TOML_INT64:
        return i_int(item.u.int64);
    case TOML_FP64:
        return i_float(item.u.fp64);
    case TOML_TABLE:
    case TOML_ARRAY: {
        bool record = item.type == TOML_TABLE;
        int count = record ? item.u.tab.size : item.u.arr.size;
        I items = i_array(0, count);
        for (int n = 0; n < count; n++) {
            I v = value(record ? item.u.tab.value[n] : item.u.arr.elem[n], table, s);
            if (!v) {
                i_drop(items);
                return 0;
            }
            if (record) {
                I entry = i_set(i_shape(0, NULL, 2, 0, NULL));
                I_FIELD(entry, 0) = i_decode((const uint8_t *) item.u.tab.key[n], item.u.tab.len[n]);
                I_FIELD(entry, 1) = v;
                v = entry;
            }
            I_ITEM(items, n) = v;
            ((Array *) items)->length++;
        }
        return record ? i_apply1(i_keep(table), items, i_keep_services(s)) : items;
    }
    default:
        return 0; // Dates and times are outside the vocabulary of a package file.
    }
}

I pm_document(I text, I table, I failed, Services *s) {
    char *input = i_c_string(text);
    size_t length = input ? strlen(input) : 0;
    I result = 0;
    I message = 0;
    if (!input || length > INT_MAX)
        message = i_text("Invalid package file.");
    else {
        toml_result_t parsed = toml_parse(input, (int) length);
        if (!parsed.ok)
            message = i_text(parsed.errmsg);
        else {
            result = value(parsed.toptab, table, s);
            if (!result && i_leaving.why == I_STAYS) message = i_text("A package file cannot contain a date or time.");
        }
        toml_free(parsed);
    }
    free(input);
    i_drop(table);
    if (message) return i_apply1(failed, message, i_keep_services(s));
    i_drop(failed);
    return result;
}
