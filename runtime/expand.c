// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <stdlib.h>

// A place belongs to a syntax value by identity. Holding that value prevents a later
// allocation from reusing its address. A place never changes equality or hashing in i.
typedef struct Place Place;

struct Place {
    Place *next;
    I value;
    int line, column;
};

static Place *locations[1024];

static Place **bucket(I value) { return &locations[(value >> 4) % 1024]; }

I i_located(I value, int line, int column) {
    Place *entry = malloc(sizeof(*entry));
    if (!entry) {
        i_drop(value);
        return i_panic("Out of memory.");
    }
    Place **slot = bucket(value);
    *entry = (Place) {*slot, i_keep(value), line, column};
    *slot = entry;
    return value;
}

// Expansion produces data, not executable object code for the target. A constructor's
// number preserves its identity even if its spelling is private or ambiguous. Do not
// call a user-defined to_source when writing data for the compiler.
static bool text(FILE *file, I string) {
    Bytes *bytes = (Bytes *) i_p_utf8_encode(string, NULL);
    bool ok = fwrite(bytes->bytes, 1, (size_t) bytes->length, file) == (size_t) bytes->length;
    i_drop((I) bytes);
    return ok;
}

static bool write_value(FILE *file, I value) {
    if (i_is(value, I_ARRAY)) {
        fputs("arrays.of(", file);
        for (int64_t i = 0; i < ((Array *) value)->length; i++) {
            if (i) fputc(',', file);
            if (!write_value(file, I_ITEM(value, i))) return false;
        }
        fputc(')', file);
    } else if (i_is(value, I_SET)) {
        const Shape *shape = ((Set *) value)->shape;
        if (shape->constructor) fprintf(file, "#C%d", shape->constructor);
        fputc('(', file);
        for (int i = 0; i < shape->count; i++) {
            if (i) fputc(',', file);
            if (i >= shape->positions) {
                if (!text(file, i_keep(shape->labels[i - shape->positions]))) return false;
                fputc('=', file);
            }
            if (!write_value(file, I_FIELD(value, i))) return false;
        }
        fputc(')', file);
    } else
        return text(file, i_p_show(i_keep(value), NULL));
    return true;
}

// Syntax is already a tree. Send it in preorder, with the number of children
// and two quoted strings per node. Even an unpaired UTF-16 surrogate survives
// the trip. A negative line means that the parent supplies the location.
static bool syntax(I v) { return i_is(v, I_SET) && ((Set *) v)->shape->constructor == I_SYNTAX; }

static bool write_syntax(FILE *file, I v, int depth) {
    if (depth > 1024 || !syntax(v) || ((Set *) v)->shape->count != 3 || !i_is(I_FIELD(v, 0), I_STRING) ||
        !i_is(I_FIELD(v, 1), I_STRING) || !i_is(I_FIELD(v, 2), I_ARRAY))
        return false;
    int line = -1, column = 0;
    for (Place *p = *bucket(v); p; p = p->next)
        if (p->value == v) {
            line = p->line;
            column = p->column;
            break;
        }
    Array *children = (Array *) I_FIELD(v, 2);
    fprintf(file, "%d %d %lld\n", line, column, (long long) children->length);
    for (int i = 0; i < 2; i++) {
        if (!text(file, i_p_show(i_keep(I_FIELD(v, i)), NULL))) return false;
        fputc('\n', file);
    }
    for (int64_t i = 0; i < children->length; i++)
        if (!write_syntax(file, children->items[i], depth + 1)) return false;
    return true;
}

static I write_expansion(I value) {
    if (!value) return 0;
    if (!i_is_data(value)) {
        i_drop(value);
        return i_panic("The result of a compile-time call must be data or syntax.");
    }
    FILE *file = fopen(i_argv[1], "wb");
    if (!file) {
        i_drop(value);
        return i_panic("Cannot open the result of expansion.");
    }
    bool tree = syntax(value);
    fputs(tree ? "syntax\n" : "value = ", file);
    bool ok = tree ? write_syntax(file, value, 0) : write_value(file, value);
    if (i_coverage) {
        fputs("\n// ", file);
        for (Coverage *point = i_coverage; point->file; point++) fputc(point->hit ? '1' : '0', file);
    }
    i_drop(value);
    if (fclose(file) || !ok) return i_panic("Cannot write the result of expansion.");
    return i_unit;
}

void i_compiler_finish(void);

I i_write_expansion(I value) {
    I result = write_expansion(value);
    i_compiler_finish();
    for (int i = 0; i < 1024; i++)
        while (locations[i]) {
            Place *p = locations[i];
            locations[i] = p->next;
            i_drop(p->value);
            free(p);
        }
    return result;
}
