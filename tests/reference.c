// SPDX-License-Identifier: GPL-3.0-or-later
// Reference output for the front end written in i.
#include "syntax.h"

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

static void syntax(Syntax *s) {
    printf("%s %d %d %d %d ", s->kind, s->place.line, s->place.column, s->children.len, !!s->insert);
    if (same(s->kind, "String")) {
        if (s->literal.text) {
            Units units = unescape(s->literal);
            each (i, units) printf("%d,", units.items[i]);
        } else {
            for (Text p = s->text; *p; p++) printf("%d,", (unsigned char) *p);
        }
    } else
        fputs(s->text, stdout);
    putchar('\n');
    each (i, s->children) syntax(s->children.items[i]);
}

static void inspect(Text mode, Text file) {
    report = alloc(sizeof *report);
    if (setjmp(report->leave)) {
        Place at = report->place;
        printf("%s %d %d %s\n", report->rule, at.line, at.column, report->message);
        return;
    }
    Text source = read_file(file);
    if (same(mode, "quote")) {
        Module m = {.file = file};
        parse(&m, source);
        syntax(syntax_statements(m.body));
        return;
    }
    if (same(mode, "syntax")) {
        syntax(syntax_statements(parse_statements(source)));
        return;
    }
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

static void references(Node *x) {
    if (!x) return;
    Node *b = x->binding;
    if (!b && x->module && (x->form == DEFINE || x->form == VAR)) b = x;
    if (b) {
        printf("%s %d %d %s %s %d %d %s %d %d\n", b == x ? "define" : "use", at(x).line, at(x).column, text(x->name),
               b->module->path, at(b).line, at(b).column, b->name, b->global, b->constructor);
    }
    if (x->row) printf("row %d %d\n", at(x).line, at(x).column);
    if (x->form != FROZEN)
        each (i, x->parts) references(part(x, i));
    each (i, x->needs) references(x->needs.items[i]);
    each (i, x->arguments) references(x->arguments.items[i]);
    references(x->annotation);
    references(x->guard);
    references(x->fallback);
}

// Compare the decisions consumed by the back end, including specialized copies.
static void decisions(Node *x) {
    if (!x) return;
    if (x->point) printf("point %d %d %d\n", x->point, at(x).line, at(x).column);
    if (x->inferred || x->numeric || x->exhaustive)
        printf("checked %d %d %s %d %s\n", at(x).line, at(x).column, kinds[x->numeric], x->exhaustive,
               x->inferred ? describe(x->inferred) : "-");
    if (x->form != FROZEN)
        each (i, x->parts) decisions(part(x, i));
    each (i, x->needs) decisions(x->needs.items[i]);
    decisions(x->guard);
    decisions(x->fallback);
}

static void graph(Text mode, Text path) {
    Program *p = alloc(sizeof *p);
    p->library = fmt("%s/pkgs", installation());
    p->coverage = same(mode, "details") || same(mode, "coverage");
    if (same(mode, "emit") || same(mode, "coverage")) {
        if (analyze(p, path, false, false)) {
            emit(p, stdout);
            return;
        }
    } else if (same(mode, "types") || same(mode, "details") || same(mode, "core")) {
        if (analyze(p, path, false, false) && same(mode, "core")) {
            core(p, stdout);
            return;
        }
    } else {
        problems = &p->errors;
        GUARD(
            {
                load(p, path, same(mode, "all") || same(mode, "runner"));
                if (same(mode, "resolve")) {
                    resolve(p);
                    each (i, p->order) {
                        Module *m = p->order.items[i];
                        if (m->resolved) validate_module(m);
                    }
                }
                if (same(mode, "runner") && !p->errors.len) tests(p);
            },
            (void) 0);
        problems = NULL;
    }
    printf("project %s %s\n", p->project ? p->project->name : "-", p->main ? p->main->path : "-");
    each (i, p->points) {
        Place at = p->points.items[i].at;
        printf("line %s %d\n", at.file, at.line);
    }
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
        if (same(mode, "details") && !p->errors.len) decisions(m->body);
        if (same(mode, "resolve") && !p->errors.len) {
            each (j, m->libraries) printf("library %s\n", m->libraries.items[j]);
            references(m->body);
        }
    }
    if ((same(mode, "types") || same(mode, "details")) && !p->errors.len) types(p, stdout);
    if (p->errors.len > 1) qsort(p->errors.items, p->errors.len, sizeof(Problem), by_source);
    each (i, p->errors) {
        Problem e = p->errors.items[i];
        printf("error %s %s %d %d %s\n", e.place.file, e.rule, e.place.line, e.place.column, e.message);
    }
}

int main(int argc, char **argv) {
    for (int i = 2; i < argc; i++) {
        if (same(argv[1], "load") || same(argv[1], "all") || same(argv[1], "runner") || same(argv[1], "resolve") ||
            same(argv[1], "types") || same(argv[1], "details") || same(argv[1], "core") || same(argv[1], "emit") ||
            same(argv[1], "coverage"))
            graph(argv[1], argv[i]);
        else
            inspect(argv[1], argv[i]);
        report = NULL;
        documents = NULL;
        reset();
    }
    return ferror(stdout) != 0;
}
