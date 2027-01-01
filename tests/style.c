// SPDX-License-Identifier: GPL-3.0-or-later
// Check the documentation and imports of the modules that readers see.
#include "compiler.h"

static Module *read_module(Text file) {
    Module *module = alloc(sizeof *module);
    module->file = file;
    module->source = read_file(file);
    parse(module, module->source);
    return module;
}

static bool documented(Module *m, Node *n, Text name) {
    if (!n) return false;
    Text text = comment_above(m, at(n).line);
    if (!strncmp(text, "A ", 2))
        text += 2;
    else if (!strncmp(text, "An ", 3))
        text += 3;
    else if (!strncmp(text, "The ", 4))
        text += 4;
    size_t size = strlen(name);
    return !strncmp(text, name, size) && strchr(" ,:.\n", text[size]);
}

static bool included(Import *a, Import *b) {
    if (!same(a->path, b->path)) return false;
    each (i, a->names)
        if (index_of(b->names, a->names.items[i]) < 0) return false;
    return true;
}

static int check_module(Module *m, Module *prelude) {
    int errors = 0;
    if (!*module_comment(m)) {
        printf("%s:1: Missing module comment.\n", m->file);
        errors++;
    }
    each (i, m->exports) {
        Text name = m->exports.items[i];
        if (same(name, "main")) continue;
        Node *n = definition_of(m, name);
        if (documented(m, n, name)) continue;
        Node *group = union_of(m, name);
        if (group && documented(m, group, group->name)) continue;
        bool imported = false;
        each (j, m->imports)
            if (index_of(m->imports.items[j].names, name) >= 0) imported = true;
        if (imported) continue;
        printf("%s:%d: Missing comment for %s.\n", m->file, n ? at(n).line : 0, name);
        errors++;
    }
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        bool repeated = false;
        if (im->explicit_alias)
            repeated = same(strrchr(im->path, '/') + 1, im->alias);
        else if (strncmp(m->file, "pkgs/std/", 9))
            each (j, prelude->imports)
                if (included(im, &prelude->imports.items[j])) repeated = true;
        if (repeated) {
            printf("%s:%d: Redundant import of %s.\n", m->file, im->origin.at.line, im->path);
            errors++;
        }
    }
    return errors;
}

int main(void) {
    Module *prelude = read_module("pkgs/std/src/prelude.i");
    Text directories[] = {"pkgs", "examples", "tools", NULL};
    int errors = 0, count = 0;
    for (int i = 0; directories[i]; i++) {
        Names files = {0};
        list_files(directories[i], &files, true);
        each (j, files) {
            Text file = files.items[j];
            if (ends(file, "_test.i")) continue;
            Mark start = arena_mark();
            errors += check_module(read_module(file), prelude);
            count++;
            arena_release(start);
        }
    }
    printf("Checked documentation and imports of %d modules, %d errors\n", count, errors);
    reset();
    return errors != 0;
}
