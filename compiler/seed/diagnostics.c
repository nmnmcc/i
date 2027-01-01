// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// A reference to a definition with an error cannot tell us the type of
// anything. Keep it for navigation but do not check its callers against it.
bool invalid_reference(Node *statement) {
    if (statement->invalid) return true;
    each (i, statement->references) {
        Node *target = statement->references.items[i];
        if (target->statement && target->statement->invalid) return true;
    }
    return false;
}

static void prune(Program *p) {
    bool again;
    do {
        again = false;
        each (i, p->order) {
            Module *m = p->order.items[i];
            each (j, m->body->parts) {
                Node *s = part(m->body, j);
                if (!s->invalid && invalid_reference(s)) {
                    s->invalid = true;
                    again = true;
                }
            }
        }
    } while (again);
    each (i, p->order) {
        Module *m = p->order.items[i];
        int n = 0;
        each (j, m->body->parts) {
            Node *s = part(m->body, j);
            if (!s->invalid) part(m->body, n++) = s;
        }
        m->body->parts.len = n;
    }
}

static void analyze_program(Program *p, Text input, bool all, bool testing) {
    load(p, input, all);
    if (p->coverage) coverage_points(p);
    if (testing && !p->errors.len) tests(p);
    resolve(p);
    if (p->errors.len) prune(p);
    check(p);
}

static int order(const void *x, const void *y) {
    const Problem *a = x, *b = y;
    int diff = strcmp(a->place.file ? a->place.file : "", b->place.file ? b->place.file : "");
    if (diff) return diff;
    diff = a->place.line - b->place.line;
    if (diff) return diff;
    return a->place.column - b->place.column;
}

bool analyze(Program *p, Text input, bool all, bool testing) {
    problems = &p->errors;
    GUARD(analyze_program(p, input, all, testing), (void) 0);
    problems = NULL;
    if (p->errors.len > 1) qsort(p->errors.items, p->errors.len, sizeof(Problem), order);
    return !p->errors.len;
}

static void excerpt(Program *p, Place place) {
    Text line = NULL;
    each (i, p->modules) {
        Module *m = p->modules.items[i];
        if (same(m->file, place.file)) {
            line = m->source;
            break;
        }
    }
    if (!line || !place.line || !place.column) return;
    for (int i = 1; i < place.line; i++) {
        line = strchr(line, '\n');
        if (!line) return;
        line++;
    }
    size_t n = strcspn(line, "\r\n");
    if (!n || n > 300) return;
    fprintf(stderr, "    %.*s\n    ", (int) n, line);
    int column = 1;
    for (size_t i = 0; i < n && column < place.column; i++) {
        unsigned char c = line[i];
        if ((c & 0xc0) == 0x80) continue;
        fputc(c == '\t' ? '\t' : ' ', stderr);
        column += c >= 0xf0 ? 2 : 1;
    }
    fputs("^\n", stderr);
}

void print_errors(Program *p) {
    int limit = 10;
    each (i, p->errors) {
        if (i == limit) {
            int more = p->errors.len - limit;
            fprintf(stderr, "error: %d more %s not shown.\n", more, more == 1 ? "error is" : "errors are");
            break;
        }
        Problem problem = p->errors.items[i];
        Place place = problem.place;
        int section = 0, part = 0;
        sscanf(problem.rule, "%d.%d", &section, &part);
        if (place.file) fprintf(stderr, "%s:%d:%d: ", place.file, place.line, place.column);
        fprintf(stderr, "I%02d%02d: %s\n", section, part, problem.message);
        excerpt(p, place);
    }
}
