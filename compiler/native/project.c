// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include "tomlc17.h"
#include <dirent.h>
#include <errno.h>
#include <sys/stat.h>

static bool directory(Text path) {
    struct stat st;
    return !stat(path, &st) && S_ISDIR(st.st_mode);
}

static Package *package(Program *p, Text name, Text root) {
    Package *pkg = alloc(sizeof(Package));
    pkg->name = name;
    pkg->root = root;
    push(p->packages, pkg);
    return pkg;
}

// The empty module path denotes a single-file program [3.13].
Package *package_of(Program *p, Text path) {
    size_t len = strcspn(path, "/");
    each (i, p->packages) {
        Package *pkg = p->packages.items[i];
        if (strlen(pkg->name) == len && !strncmp(path, pkg->name, len)) return pkg;
    }
    return NULL;
}

static Text string(toml_datum_t value) {
    if (value.type != TOML_STRING || !value.u.str.len || (size_t) value.u.str.len != strlen(value.u.s))
        fatal("Invalid string in the package graph.");
    return copy(value.u.s, value.u.str.len);
}

static void dependencies(Program *p, Text root, Place at) {
    Text output;
    if (package_graph(root, &output)) error(at, "3.13", "%s", *output ? output : "Could not load the package graph.");
    toml_result_t tree = toml_parse(output, strlen(output));
    if (!tree.ok) fatal("Cannot read the package graph: %s", tree.errmsg);
    toml_datum_t items = toml_get(tree.toptab, "package");
    if (items.type != TOML_ARRAY) fatal("Expected the package graph.");
    for (int i = 0; i < items.u.arr.size; i++) {
        toml_datum_t item = items.u.arr.elem[i];
        Package *pkg = package(p, string(toml_get(item, "name")), string(toml_get(item, "path")));
        toml_datum_t cached = toml_get(item, "cached");
        if (cached.type != TOML_BOOLEAN) fatal("Expected the package origin.");
        pkg->cached = cached.u.boolean;
        toml_datum_t direct = toml_get(item, "dependencies");
        if (direct.type != TOML_ARRAY) fatal("Expected a list of dependencies.");
        for (int j = 0; j < direct.u.arr.size; j++) push(pkg->dependencies, string(direct.u.arr.elem[j]));
    }
    toml_free(tree);
}

// Packages without dependencies can be built before the package manager itself.
static Package *project(Program *p, Text root) {
    watch_input(root, true);
    Place at = {fmt("%s/i.toml", root), 1, 1};
    Text text = read_file(at.file);
    toml_result_t tree = toml_parse(text, strlen(text));
    if (!tree.ok) error(at, "3.13", "%s", tree.errmsg);
    toml_datum_t field = toml_get(tree.toptab, "name");
    if (field.type != TOML_STRING || field.u.s[0] < 'a' || field.u.s[0] > 'z' ||
        strspn(field.u.s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") !=
            (size_t) field.u.str.len) {
        toml_free(tree);
        error(at, "3.13", "Expected a package name that starts with a lowercase letter.");
    }
    Text name = string(field);
    bool graph = toml_get(tree.toptab, "dependencies").type != TOML_UNKNOWN ||
                 toml_get(tree.toptab, "overrides").type != TOML_UNKNOWN;
    toml_free(tree);
    if (!graph) return package(p, name, root);
    dependencies(p, root, at);
    Package *pkg = package_of(p, name);
    if (!pkg) error(at, "3.13", "Missing package '%s'.", name);
    return pkg;
}

static Text locate(Program *p, Text path, Import *im) {
    Text slash = strchr(im->path, '/');
    Package *target = package_of(p, im->path), *source = package_of(p, path);
    if (!target) error(im->origin.at, "3.13", "Unknown package '%s'.", copy(im->path, slash - im->path));
    if (source != target && !same(target->name, "std") && (!source || index_of(source->dependencies, target->name) < 0))
        error(im->origin.at, "3.13", "'%s' is not a direct dependency of '%s'.", target->name,
              source ? source->name : path);
    Text file = fmt("%s/src%s.i", target->root, slash);
    if (!exists(file)) error(im->origin.at, "3.13", "Missing module '%s'.", im->path);
    return file;
}

// On a syntax error, leave a gap up to the next definition at the left
// margin. Relexing only a damaged module preserves every surviving source
// position, including across an unmatched bracket.
static bool starts_definition(Text line) {
    return (*line >= 'a' && *line <= 'z') || (*line >= 'A' && *line <= 'Z') || *line == '_' || *line == '#' ||
           *line == '@' || *line == '(';
}

static Text omit(Text source, int line) {
    Text start = source, last = source;
    for (int i = 1; i < line; i++) {
        Text end = strchr(last, '\n');
        if (!end) break;
        last = end + 1;
        if (starts_definition(last)) start = last;
    }
    Text after = last;
    while (*after) {
        after += strcspn(after, "\n");
        if (*after) after++;
        if (starts_definition(after)) break;
    }
    char *text = (char *) copy(source, strlen(source));
    bool any = false;
    for (Text c = start; c < after; c++) {
        if (*c == '\n' || *c == '\r' || *c == ' ') continue;
        text[c - source] = ' ';
        any = true;
    }
    return any ? text : NULL;
}

static void parse_module(Module *m, Text source, int attempts) {
    GUARD(parse(m, source), {
        m->damaged = true;
        m->imports = (Imports) {0};
        m->exports = m->open = (Names) {0};
        m->exported = (Tokens) {0};
        Problem problem = problems->items[problems->len - 1];
        Place place = problem.place;
        Text rest = attempts < 16 && problem.rule[0] == '3' ? omit(source, place.line) : NULL;
        if (rest)
            parse_module(m, rest, attempts + 1);
        else
            m->body = node(BLOCK, (Token) {.at = place}, NULL);
    });
}

static Module *missing(Text path) {
    Module *m = alloc(sizeof(Module));
    m->path = path;
    m->loaded = m->resolved = m->declared = m->damaged = true;
    return m;
}

static Module *module(Program *p, Text path, Text file) {
    each (i, p->modules) {
        Module *m = p->modules.items[i];
        if (!same(m->path, path)) continue;
        if (!m->loaded) error((Place) {file, 1, 1}, "3.13", "Cyclic import of '%s'.", path);
        return m;
    }
    Module *m = alloc(sizeof(Module));
    m->path = path;
    m->file = file;
    push(p->modules, m);
    m->source = read_file(file);
    parse_module(m, m->source, 0);
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        if (ends(im->path, "_test") && !ends(path, "_test"))
            error(im->origin.at, "5.7", "A test module can only be imported by a test module.");
        if (same(path, "std/prelude") && (!p->project || !same(p->project->name, "std"))) continue;
        GUARD(im->module = module(p, im->path, locate(p, m->path, im)), im->module = missing(im->path));
    }
    m->loaded = true;
    // A late import of the prelude still precedes the module that uses it.
    // No standard module can depend on the program or the test runner.
    push(p->order, m);
    if (!strncmp(path, "std/", 4)) {
        int i = p->order.len - 1;
        while (i > 0) {
            Module *before = p->order.items[i - 1];
            if (before == p->foundation || (!strncmp(before->path, "std/", 4) && before != p->runner)) break;
            p->order.items[i--] = before;
        }
        p->order.items[i] = m;
    }
    return m;
}

Module *prelude_module(Program *p, Import *im) {
    if (!im->module) im->module = module(p, im->path, locate(p, p->prelude->path, im));
    return im->module;
}

static int compare(const void *a, const void *b) { return strcmp(*(Text *) a, *(Text *) b); }

static void collect(Text dir, Names *files, bool formatting) {
    DIR *d = opendir(dir);
    if (!d) {
        if (documents && errno == ENOENT) return;
        fatal("%s: %s", dir, strerror(errno));
    }
    struct dirent *entry;
    while ((entry = readdir(d))) {
        if (entry->d_name[0] == '.') continue;
        Text path = fmt("%s/%s", dir, entry->d_name);
        struct stat st;
        if (lstat(path, &st)) fatal("%s: %s", path, strerror(errno));
        if (S_ISDIR(st.st_mode)) {
            Text name = entry->d_name;
            if (formatting && (same(name, "bin") || same(name, "obj") || same(name, "node_modules"))) continue;
            collect(path, files, formatting);
        } else if (S_ISREG(st.st_mode) && ends(path, ".i"))
            push(*files, path);
    }
    closedir(d);
}

void list_files(Text dir, Names *files, bool formatting) {
    collect(dir, files, formatting);
    size_t length = strlen(dir);
    for (Source *s = documents; s; s = s->next) {
        if (!strncmp(s->file, dir, length) && s->file[length] == '/' && ends(s->file, ".i") &&
            index_of(*files, s->file) < 0)
            push(*files, s->file);
    }
    if (files->len > 1) qsort(files->items, files->len, sizeof(Text), compare);
}

void load(Program *p, Text input, bool tests) {
    if (directory(input))
        p->project = project(p, input);
    else if (ends(input, "/i.toml"))
        p->project = project(p, copy(input, strlen(input) - 7));
    else if (same(input, "i.toml"))
        p->project = project(p, ".");
    // When checking the standard library, use the sources in the checkout.
    Package *standard = package_of(p, "std");
    if (!p->project) watch_input(input, false);
    each (i, p->packages) {
        Package *pkg = p->packages.items[i];
        if (!pkg->cached && pkg != p->project && pkg != standard) watch_input(pkg->root, true);
    }
    if (!standard) standard = package(p, "std", fmt("%s/std", p->library));
    Text std = standard->root;
    p->foundation = module(p, "%", fmt("%s/../compiler/foundation.i", p->library));
    p->host = module(p, "std/host", fmt("%s/src/host.i", std));
    p->prelude = module(p, "std/prelude", fmt("%s/src/prelude.i", std));
    if (p->project) {
        Text root = p->project->root, pkg = p->project->name;
        Text src = fmt("%s/src", root);
        Text entry = fmt("%s/main.i", src);
        if (exists(entry)) p->main = module(p, fmt("%s/main", pkg), entry);
        if (tests || !p->main) {
            Names files = {0};
            list_files(src, &files, false);
            if (!files.len) error((Place) {fmt("%s/i.toml", root), 1, 1}, "3.13", "%s has no .i files.", src);
            each (i, files) {
                Text file = files.items[i];
                bool test = ends(file, "_test.i");
                if (test && !tests) continue;
                Text path = file + strlen(src);
                Module *m = module(p, fmt("%s%s", pkg, copy(path, strlen(path) - 2)), file);
                if (test) push(p->tests, m);
            }
        }
    } else {
        p->main = module(p, "", input);
        if (tests && ends(input, "_test.i")) push(p->tests, p->main);
    }
    if (p->tests.len) p->testing = module(p, "std/testing", fmt("%s/src/testing.i", std));
}

// Testing has the same calling convention as a program. Make the small entry module that
// calls the library with the exports in source order [5.7]. Its imports are already loaded.
void tests(Program *p) {
    Module *m = alloc(sizeof(Module));
    m->path = "std/$runner";
    m->file = "<test runner>";
    Buffer source = {0};
    writef(&source, "(std/collections/arrays, std/testing,");
    each (i, p->tests) writef(&source, " t%d = test/module,", i);
    writef(&source, ")\nmain = () { testing.main(arrays.of(\n");
    each (i, p->tests) {
        Module *module = p->tests.items[i];
        Text path = *module->path ? module->path : "test";
        if (path[strspn(path, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_/")])
            error(at(module->body), "3.13", "Invalid test module name '%s'.", path);
        each (k, module->exports) {
            Text name = module->exports.items[k];
            Text full = fmt("%s/%s", path, name);
            writef(&source, "testing.case(\"%s\", \"\", t%d.%s),\n", full, i, name);
        }
    }
    writef(&source, ")) }\n");
    parse(m, source.data);
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        if (i >= 2)
            im->module = p->tests.items[i - 2];
        else
            im->module = module(p, im->path, locate(p, m->path, im));
    }
    push(p->order, m);
    p->runner = m;
}
