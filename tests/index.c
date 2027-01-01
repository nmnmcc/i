// SPDX-License-Identifier: GPL-3.0-or-later
// Check each written name against the sorted list the editor uses.
#include "editor.h"

static int files, names, errors;

static void check_names(File *file) {
    Module *m = file->module;
    index_file(file);
    Tokens tokens = scan(m->file, m->source);
    int use = 0;
    Tokens layout = written(file->path, file->source);
    int current = 0;
    files++;
    each (i, tokens) {
        Token token = tokens.items[i];
        Place p = token.at;
        if (token.external < 0 ||
            (token.kind == SYMBOL && same(token.text, ";") && !strncmp(line_at(file, p.line), "---", 3)))
            continue;
        while (use < file->uses.len && compare_places(file->uses.items[use].where.from, p) < 0) {
            Use *extra = &file->uses.items[use++];
            Place at = extra->where.from;
            // A user-defined region supplies the positions of its embedded
            // i code. Its text is opaque to the i lexer.
            while (current < layout.len && layout.items[current].at.line < at.line) current++;
            if (current < layout.len && layout.items[current].at.line == at.line && layout.items[current].kind == RAW)
                continue;
            printf("%s:%d:%d: extra %s\n", m->path, at.line, at.column, extra->name);
            errors++;
        }
        if (token.kind != NAME && token.kind != TYPE && (token.kind != IGNORED || same(token.text, "_"))) continue;
        bool path = false;
        each (j, m->imports) {
            Import im = m->imports.items[j];
            int n = p.column - im.path_place.column;
            if (p.line == im.path_place.line && n >= 0 && n < (int) strlen(im.path)) path = true;
        }
        Use *u = use < file->uses.len ? &file->uses.items[use] : NULL;
        names++;
        if (u && !compare_places(u->where.from, p)) {
            use++;
            if (same(u->name, token.text) && (u->target || *token.text != '#')) continue;
            printf("%s:%d:%d: %s as %s\n", m->path, p.line, p.column, token.text, u->target ? u->name : "?");
        } else if (!path)
            printf("%s:%d:%d: missing %s\n", m->path, p.line, p.column, token.text);
        else
            continue;
        errors++;
    }
}

int main(int argc, char **argv) {
    documents = &(Source) {.file = ""};
    for (int i = 1; i < argc; i++) {
        View view = {.root = argv[i]};
        Program *p = &view.program;
        p->library = fmt("%s/pkgs", installation());
        if (!analyze(p, view.root, true, false)) {
            print_errors(p);
            return 1;
        }
        each (j, p->modules) {
            Module *m = p->modules.items[j];
            if (p->project ? package_of(p, m->path) != p->project : m != p->main) continue;
            File f = {.view = &view, .module = m, .path = m->file, .source = m->source};
            check_names(&f);
        }
        reset();
    }
    printf("Checked %d names in %d files, %d errors\n", names, files, errors);
    return files < 100 || errors != 0;
}
