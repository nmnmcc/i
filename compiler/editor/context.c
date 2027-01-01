// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"

Token token_at(File *file, int n) {
    if (n < 0 || n >= file->tokens.len) return (Token) {.kind = END, .text = ""};
    return file->tokens.items[n];
}

static void read_tokens(File *file) {
    if (file->tokens.len) return;
    Diagnostic error, *old = report;
    report = &error;
    if (!setjmp(error.leave)) file->tokens = partial_tokens(file->path, file->source);
    report = old;
}

static bool identifier(char c) {
    return c && strchr("_#ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", c);
}

static bool prose(Text line, Text cursor) {
    bool quoted = false;
    for (Text p = line; p < cursor; p++) {
        if (*p == '/' && p[1] == '/' && !quoted) return true;
        if (*p == '"')
            quoted = !quoted;
        else if (*p == '\\' && quoted && p + 1 < cursor)
            p++;
    }
    return quoted;
}

bool in_scope(File *f, Place p, Node *target) {
    if (!target->owner) return true;
    if (compare_places(at(target), p) > 0 && (!target->value || target->value->form != FUNCTION)) return false;
    Place start = at(target->owner);
    each (i, f->tokens) {
        Token t = token_at(f, i);
        if (compare_places(t.at, start) < 0 || !same(t.text, "{") || !t.close) continue;
        Token last = token_at(f, t.close);
        if (compare_places(at(target), last.at) > 0) continue;
        return compare_places(p, last.at) <= 0;
    }
    return true;
}

Node *visible(File *file, Place p, Text name) {
    index_file(file);
    for (int i = file->uses.len - 1; i >= 0; --i) {
        Use *use = &file->uses.items[i];
        if (!use->declaration || !use->target || use->kind == PROPERTY || !same(use->name, name)) continue;
        if (in_scope(file, p, use->target)) return use->target;
    }
    return local_name(file->module, name);
}

static int callee(File *file, int open) {
    int n = open - 1;
    if (same(token_at(file, n).text, "]")) {
        for (int k = n - 1; k >= 0; k--)
            if (token_at(file, k).close == n) {
                n = k - 1;
                break;
            }
    }
    Kind kind = token_at(file, n).kind;
    return kind == NAME || kind == TYPE ? n : -1;
}

static Node *function_at(Context *c) {
    File *f = c->file;
    Token name = token_at(f, c->callee), open = token_at(f, c->open);
    each (i, f->calls) {
        Node *call = f->calls.items[i], *fn = part(call, 0);
        if (!compare_places(at(call), open.at) && fn->inferred) return fn->inferred;
    }
    Use *use = use_at(f, name.at);
    Node *target = use ? use->target : visible(f, c->cursor, name.text);
    if (target && target->constructor) return constructor_type(target);
    return type_of_name(target);
}

static void arguments(Context *c) {
    File *f = c->file;
    Node *keys = c->args = type_of(KEYS, NULL);
    int start = c->callee;
    if (same(token_at(f, start - 1).text, ".")) start -= 2;
    if (same(token_at(f, start - 1).text, "|>")) push(keys->parts, named("?"));
    int next = c->open + 1;
    for (int i = next; i <= c->before; i++) {
        Token t = token_at(f, i);
        if (t.close > i) {
            i = t.close;
            continue;
        }
        if (!same(t.text, ",")) continue;
        Text label = same(token_at(f, next + 1).text, "=") ? token_at(f, next).text : NULL;
        push(keys->parts, field(named("?"), label, SINGLE));
        next = i + 1;
    }
    c->argument = keys->parts.len;
    Text label = next + 1 <= c->before && same(token_at(f, next + 1).text, "=") ? token_at(f, next).text : NULL;
    push(keys->parts, field(named("?"), label, SINGLE));
}

Context context_at(File *f, Place p) {
    Context c = {.file = f, .cursor = p, .before = -1, .open = -1, .callee = -1};
    Text line = line_at(f, p.line);
    Text cursor = advance(line, p.column - 1), start = cursor, end = cursor;
    while (start > line && identifier(start[-1])) --start;
    while (identifier(*end)) ++end;
    c.prefix = copy(start, cursor - start);
    c.word = span((Place) {f->path, p.line, p.column - (int) (cursor - start)}, (int) (end - start));
    c.prose = prose(line, cursor);
    if (c.prose) return c;
    read_tokens(f);
    each (i, f->tokens) {
        Token t = token_at(f, i);
        if (compare_places(t.at, c.word.from) >= 0) break;
        c.before = i;
        if (same(t.text, "(") && t.close > i && compare_places(token_at(f, t.close).at, p) >= 0) {
            int name = callee(f, i);
            if (name >= 0) {
                c.open = i;
                c.callee = name;
            }
        }
    }
    Text prev = token_at(f, c.before).text;
    c.type = same(prev, ":") || same(prev, "->") || same(prev, "|") || same(prev, "[") ||
             (same(prev, "=") && token_at(f, c.before - 1).kind == TYPE);
    if (c.open >= 0) {
        c.fn = function_at(&c);
        arguments(&c);
    }
    return c;
}

static void signatures(Context *c, Json *list, Node *fn, int *active) {
    fn = expand(fn);
    if (!fn) return;
    if (fn->form == BOTH || fn->form == CHOICE) {
        each (i, fn->parts) signatures(c, list, part(fn, i), active);
        return;
    }
    if (fn->form != ARROW) return;
    Node *input = part(fn, 0);
    Text name = token_at(c->file, c->callee).text;
    Text label = fmt("%s%s", name, strchr(describe(fn), '('));
    Json *signature = object(), *parameters = array();
    put_text(signature, "label", label);
    int *dest = destinations(input, (Names) {0}, c->args);
    int current = dest[c->argument], previous = units(name) + 1;
    each (i, input->parts) {
        Node *item = part(input, i);
        Node *single = type_of(KEYS, NULL);
        push(single->parts, item);
        int length = units(describe(single)) - 2;
        Json *parameter = object(), *bounds = array();
        add(bounds, cJSON_CreateNumber(previous));
        add(bounds, cJSON_CreateNumber(previous + length));
        put(parameter, "label", bounds);
        add(parameters, parameter);
        previous += length + 2;
        if (current < 0 && item->rest == OTHERS) current = i;
    }
    if (current >= 0 && *active < 0) *active = cJSON_GetArraySize(list);
    put(signature, "parameters", parameters);
    put_num(signature, "activeParameter", current < 0 ? input->parts.len : current);
    add(list, signature);
}

Json *signature_help(Context c) {
    if (!c.fn) return NULL;
    Json *result = object(), *list = array();
    int index = -1;
    signatures(&c, list, c.fn, &index);
    if (!list->child) return NULL;
    put(result, "signatures", list);
    put_num(result, "activeSignature", index < 0 ? 0 : index);
    return result;
}
