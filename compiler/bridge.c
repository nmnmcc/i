// SPDX-License-Identifier: GPL-3.0-or-later
// Only the program that performs an expansion links the compiler service [7.1].
#include "native.h"
#include "syntax.h"
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>

static I syntax(Text kind, I text, I children) {
    I result = i_set(i_shape(I_SYNTAX, "#Syntax", 3, 0, NULL));
    I_FIELD(result, 0) = i_text(kind);
    I_FIELD(result, 1) = text;
    I_FIELD(result, 2) = children;
    return result;
}

static I convert(Syntax *s, int line, int column) {
    I children = i_array(s->children.len, s->children.len);
    each (i, s->children) I_ITEM(children, i) = convert(s->children.items[i], line, column);
    I text;
    if (s->literal.text) {
        Units u = unescape(s->literal);
        text = i_string(u.len);
        if (u.len) memcpy(((String *) text)->units, u.items, sizeof(uint16_t) * u.len);
    } else
        text = i_text(s->text);
    I value = syntax(s->kind, text, children);
    int n = s->place.line;
    if (!n) return value;
    return i_located(value, line ? line + n - 1 : 0, s->place.column + (n == 1 ? column - 1 : 0));
}

// The outer call evaluates arguments once from left to right. Each syntax
// argument is a tree in the same preorder stream as a syntax result.
I i_compiler_input(void) {
    static Text cursor;
    if (!cursor) cursor = read_file(i_argv[3]);
    Mark start = arena_mark();
    I result = convert(read_argument(&cursor), 0, 0);
    arena_release(start);
    return result;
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

static I parse_source(Text source, int line, int column) {
    Mark start = arena_mark();
    report = alloc(sizeof(Diagnostic));
    I result;
    if (setjmp(report->leave)) {
        int section = 0, part = 0;
        sscanf(report->rule, "%d.%d", &section, &part);
        Text message = fmt("I%02d%02d: %s", section, part, report->message);
        Syntax problem = {.kind = "Error", .text = message, .place = report->place};
        Syntax list = {.kind = "List", .text = ""};
        push(list.children, &problem);
        result = convert(&list, line, column);
    } else
        result = convert(syntax_statements(parse_statements(source)), line, column);
    report = NULL;
    arena_release(start);
    return result;
}

I i_compiler_parse(I text, I line, I column, Services *services) {
    char *source = i_c_string(text);
    int l = coordinate(line, 0), c = coordinate(column, 1);
    if (!source) return i_panic("Invalid source text.");
    I result = parse_source(source, l, c);
    free(source);
    return result;
}

I i_compiler_compile(I language, I options, I text, Services *services) {
    char *name = i_c_string(language), *flags = i_c_string(options), *body = i_c_string(text);
    I result;
    if (!body || !name || (!same(name, "c") && !same(name, "C")) || (!same(flags, "") && !same(flags, "pure")))
        result = syntax("Error", i_text("Expected a C region with no options or 'pure'."), i_array(0, 0));
    else
        result = parse_source(fmt("--- c%s%s\n%s", *flags ? " " : "", flags, body), 1, 1);
    free(name);
    free(flags);
    free(body);
    return result;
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
