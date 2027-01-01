// SPDX-License-Identifier: GPL-3.0-or-later
// Reference output for the front end written in i.
#include "compiler.h"

static Text kinds[] = {"symbol", "name", "ignored", "type", "int", "float", "string", "end", "comment"};

static Text text(Text s) { return s ? s : ""; }

static void tree(Node *x) {
    if (!x) {
        puts("hole");
        return;
    }
    static Text forms[] = {"literal", "var",    "keys",   "call",    "get",   "function", "branch",
                           "block",   "bind",   "define", "provide", "op",    "named",    "choice",
                           "both",    "except", "arrow",  "macro",   "quote", "insert"};
    static Text rests[] = {"single", "positions", "labels", "others"};
    printf("%s %s %d %d %s %s %s %s %s %d %d %d %d%d%d", forms[x->form], kinds[x->token.kind], at(x).line, at(x).column,
           x->token.text, text(x->name), text(x->label), text(x->parameter), rests[x->rest], x->parts.len, x->needs.len,
           x->arguments.len, !!x->annotation, !!x->guard, !!x->fallback);
    each (i, x->parameters) printf(" %s", x->parameters.items[i]);
    putchar('\n');
    each (i, x->parts) tree(part(x, i));
    each (i, x->needs) tree(x->needs.items[i]);
    each (i, x->arguments) tree(x->arguments.items[i]);
    if (x->annotation) tree(x->annotation);
    if (x->guard) tree(x->guard);
    if (x->fallback) tree(x->fallback);
}

static void module(Text file, Text source) {
    Module m = {.file = file};
    documents = alloc(sizeof *documents);
    documents->file = file;
    parse(&m, source);
    each (i, m.imports) {
        Import im = m.imports.items[i];
        printf("import %d %d %d %d %s %s", im.origin.at.line, im.origin.at.column, im.path_place.line,
               im.path_place.column, im.path, im.explicit_alias ? im.alias : "");
        each (j, im.sites) {
            Token t = im.sites.items[j];
            printf(" %d %d %s", t.at.line, t.at.column, t.text);
        }
        putchar('\n');
    }
    each (i, m.exports) {
        Text name = m.exports.items[i];
        Place site = m.exported.items[i].at;
        printf("export %d %d %s %d\n", site.line, site.column, name, index_of(m.open, name) >= 0);
    }
    tree(m.body);
}

static void inspect(Text mode, Text file) {
    report = alloc(sizeof *report);
    if (setjmp(report->leave)) {
        Place at = report->place;
        printf("%s %d %d %s\n", report->rule, at.line, at.column, report->message);
        return;
    }
    Text source = read_file(file);
    if (same(mode, "parse")) {
        module(file, source);
        return;
    }
    if (same(mode, "statements")) {
        tree(parse_statements(source));
        return;
    }
    Tokens ts = same(mode, "layout")    ? written(file, source)
                : same(mode, "partial") ? partial_tokens(file, source)
                                        : scan(file, source);
    if (same(mode, "count")) {
        printf("%d\n", ts.len);
        return;
    }
    each (i, ts) {
        Token t = ts.items[i];
        printf("%s %d %d %d %s\n", kinds[t.kind], t.at.line, t.at.column, t.close, t.text);
    }
}

static int by_source(const void *a, const void *b) {
    const Problem *x = a, *y = b;
    int order = strcmp(x->place.file, y->place.file);
    if (order) return order;
    if (x->place.line != y->place.line) return x->place.line - y->place.line;
    return x->place.column - y->place.column;
}

static void graph(Text mode, Text path) {
    Program *p = alloc(sizeof *p);
    p->library = fmt("%s/pkgs", installation());
    problems = &p->errors;
    GUARD(
        {
            load(p, path, !same(mode, "load"));
            if (same(mode, "runner") && !p->errors.len) tests(p);
        },
        (void) 0);
    problems = NULL;
    printf("project %s %s\n", p->project ? p->project->name : "-", p->main ? p->main->path : "-");
    each (i, p->tests) printf("test %s\n", p->tests.items[i]->path);
    each (i, p->order) {
        Module *m = p->order.items[i];
        printf("module %s %s %d %d %d", m->path, m->file, m->damaged, m->body->parts.len, m->exports.len);
        each (n, m->imports) {
            Import im = m->imports.items[n];
            printf(" %s", im.module ? im.module->path : im.path);
        }
        putchar('\n');
        if (m == p->runner) tree(m->body);
    }
    if (p->errors.len > 1) qsort(p->errors.items, p->errors.len, sizeof(Problem), by_source);
    each (i, p->errors) {
        Problem e = p->errors.items[i];
        printf("error %s %s %d %d %s\n", e.place.file, e.rule, e.place.line, e.place.column, e.message);
    }
}

int main(int argc, char **argv) {
    for (int i = 2; i < argc; i++) {
        if (same(argv[1], "load") || same(argv[1], "all") || same(argv[1], "runner"))
            graph(argv[1], argv[i]);
        else
            inspect(argv[1], argv[i]);
        report = NULL;
        documents = NULL;
        reset();
    }
    return ferror(stdout) != 0;
}
