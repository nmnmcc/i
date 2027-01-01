// SPDX-License-Identifier: GPL-3.0-or-later
// Only the program that performs an expansion links the compiler service [7.1].
#include "native.h"
#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

// The service runs as part of the evaluator, on its existing scheduler.
// Keep its globals and initial service slots private to this translation unit.
#define main i_service_main
#define i_labels i_service_labels
#define i_label_count i_service_label_count
#define i_shapes i_service_shapes
#define i_shape_count i_service_shape_count
#include "service.c"
#undef i_shape_count
#undef i_shapes
#undef i_label_count
#undef i_labels
#undef main

static I parse_fragment, read_arguments, inputs;
static int64_t next_input;

I i_compiler_offer(I parse, I read, Services *s) {
    parse_fragment = parse;
    read_arguments = read;
    return i_unit;
}

static bool ready(void) {
    if (parse_fragment) return true;
    I status = start();
    if (!status) return false;
    i_drop(status);
    if (!parse_fragment) i_panic("Cannot initialize the compiler service.");
    return parse_fragment != 0;
}

void i_compiler_finish(void) {
    if (inputs) i_drop(inputs);
    if (read_arguments) i_drop(read_arguments);
    if (parse_fragment) i_drop(parse_fragment);
    i_clear(globals, sizeof globals / sizeof *globals);
}

// The outer call evaluates each closed syntax argument once, in order.
I i_compiler_input(void) {
    if (!ready()) return 0;
    if (!inputs) inputs = i_apply1(i_keep(read_arguments), i_text(i_argv[3]), (Services *) &initial);
    if (!inputs) return 0;
    if (next_input >= ((Array *) inputs)->length) return i_panic("Missing syntax argument.");
    return i_keep(I_ITEM(inputs, next_input++));
}

// Pattern matching compares shape addresses. Build the only record that
// crosses this boundary with the evaluator's canonical shape.
I i_compiler_syntax(I kind, I text, I children, Services *s) {
    I value = i_set(i_shape(I_SYNTAX, "#Syntax", 3, 0, NULL));
    I_FIELD(value, 0) = kind;
    I_FIELD(value, 1) = text;
    I_FIELD(value, 2) = children;
    return value;
}

static int coordinate(I v, int least) {
    int64_t n = i_to_int(v);
    i_drop(v);
    return n >= least && n <= INT_MAX / 2 ? (int) n : least;
}

I i_compiler_at(I value, I line, I column, Services *services) {
    I result = i_set(((Set *) value)->shape);
    for (int i = 0; i < 3; i++) I_FIELD(result, i) = i_keep(I_FIELD(value, i));
    i_drop(value);
    return i_located(result, coordinate(line, 0), coordinate(column, 1));
}

I i_compiler_parse(I text, I line, I column, Services *services) {
    int l = coordinate(line, 0), c = coordinate(column, 1);
    if (!ready()) {
        i_drop(text);
        return 0;
    }
    return i_apply3(i_keep(parse_fragment), text, i_int(l), i_int(c), (Services *) &initial);
}

// The compiler passes a private file to its evaluator for recording reads.
// A zero byte separates paths, so a newline in a name has no special meaning.
// In a package fetched from a repository, the compiler may only read the
// package itself [7.1]. Check each prefix, even for questions about missing
// files. The package manager never installs symbolic links in the cache.
static bool within_package(char *path) {
    if (*path == '/') {
        char root[PATH_MAX];
        if (!getcwd(root, sizeof root)) return false;
        size_t n = strlen(root);
        if (strncmp(path, root, n) || (path[n] && path[n] != '/')) return false;
        path += n;
        path += strspn(path, "/");
    }
    int depth = 0;
    for (char *p = path; *p;) {
        p += strspn(p, "/");
        if (!*p) break;
        char *end = p + strcspn(p, "/");
        char saved = *end;
        *end = 0;
        if (!strcmp(p, "..")) {
            if (--depth < 0) return false;
        } else if (strcmp(p, ".")) {
            struct stat st;
            if (!lstat(path, &st) && S_ISLNK(st.st_mode)) return false;
            ++depth;
        }
        *end = saved;
        p = end;
    }
    return true;
}

I i_compiler_note(I path, Services *services) {
    if (i_argc < 3) {
        i_drop(path);
        return i_unit;
    }
    char *name = i_c_string(path);
    if (!name) return i_panic("Invalid file name.");
    if (i_argc > 4 && !within_package(name)) {
        free(name);
        return i_panic("A compile-time call in a package from a repository cannot read outside its package.");
    }
    FILE *out = fopen(i_argv[2], "ab");
    bool ok = out && fwrite(name, strlen(name) + 1, 1, out) == 1;
    free(name);
    if (out && fclose(out)) ok = false;
    return ok ? i_unit : i_panic("Cannot record compile-time inputs.");
}
