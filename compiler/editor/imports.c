// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <sys/stat.h>

Text last_name(Text path) {
    Text slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// Only direct dependencies are candidates. Reading the exports of an
// unimported module must not run its compile-time programs.
Modules available(File *file) {
    if (file->available.len) return file->available;
    Program *p = &file->view->program;
    Package *own = p->project;
    each (i, p->packages) {
        Package *pkg = p->packages.items[i];
        if (pkg != own && !same(pkg->name, "std") && (!own || index_of(own->dependencies, pkg->name) < 0)) continue;
        Text src = fmt("%s/src", pkg->root);
        struct stat statbuf;
        if (stat(src, &statbuf) || !S_ISDIR(statbuf.st_mode)) continue;
        Names files = {0};
        list_files(src, &files, false);
        each (j, files) {
            Text path = files.items[j], part = path + strlen(src);
            if (ends(path, "_test.i") || same(part, "/main.i") || same(path, file->path)) continue;
            Text module = fmt("%s%s", pkg->name, copy(part, strlen(part) - 2));
            Module *m = NULL;
            each (k, p->modules)
                if (same(p->modules.items[k]->path, module)) m = p->modules.items[k];
            if (!m) {
                m = alloc(sizeof(Module));
                m->path = module;
                m->file = path;
            }
            push(file->available, m);
        }
    }
    return file->available;
}

void read_exports(Module *m) {
    if (m->body || m->damaged || !m->file) return;
    Diagnostic trial, *saved = report;
    report = &trial;
    if (!setjmp(trial.leave)) {
        m->source = read_file(m->file);
        parse(m, m->source);
        each (i, m->body->parts) {
            Node *s = part(m->body, i), *target = s;
            if (s->form == BIND) {
                target = part(s, 0);
                target->value = part(s, 1);
            } else if (s->form != DEFINE)
                continue;
            target->module = m;
            push(m->scope.bindings, target);
        }
    } else
        m->damaged = true;
    report = saved;
}

Module *imported(File *f, Text alias, bool *automatic) {
    *automatic = false;
    Text path = NULL;
    for (int pass = 0; pass < 2 && !path; pass++) {
        Module *from = pass ? f->view->program.prelude : f->module;
        if (!from || (pass && !strncmp(f->module->path, "std/", 4))) continue;
        each (i, from->imports) {
            Import *im = &from->imports.items[i];
            if (!same(im->alias, alias)) continue;
            if (im->module && im->module->body) return im->module;
            path = im->path;
            break;
        }
    }
    Modules modules = available(f);
    each (i, modules) {
        Module *m = modules.items[i];
        if (path ? !same(path, m->path) : !same(last_name(m->path), alias)) continue;
        *automatic = !path;
        read_exports(m);
        return m;
    }
    return NULL;
}

static int compare(const void *a, const void *b) { return strcmp(*(Text *) a, *(Text *) b); }

static Text show_names(Names names) {
    if (!names.len) return "";
    qsort(names.items, names.len, sizeof(Text), compare);
    Buffer b = {0};
    writef(&b, "(");
    each (i, names) writef(&b, "%s%s", i ? ", " : "", names.items[i]);
    writef(&b, ") = ");
    return b.data;
}

static Span group(File *f) {
    Token first = token_at(f, 0), last = token_at(f, first.close);
    Span result = {first.at, span(last.at, 1).to};
    return result;
}

// Preserve comments and unrelated imports. Inserting at the start of
// a line is possible even while the rest of the file is incomplete.
Json *import_edit(File *f, Text path, Text name) {
    Imports imports = f->module->imports;
    Text entry = name ? fmt("(%s) = %s", name, path) : path;
    if (!imports.len) {
        Place p = {f->path, 1, 1};
        if (strstr(line_at(f, 1), "SPDX-License-Identifier")) {
            while (!strncmp(line_at(f, p.line), "//", 2)) p.line++;
            while (p.line < f->lines.len && !*line_at(f, p.line)) p.line++;
        }
        return edit(span(p, 0), fmt("(\n\t%s,\n)\n\n", entry));
    }
    Span header = group(f);
    Place before = header.to;
    before.column--;
    each (i, imports) {
        Import *im = &imports.items[i];
        if (same(im->path, path)) {
            if (!name || index_of(im->names, name) >= 0) return NULL;
            if (!im->names.len) return edit(span(im->path_place, 0), fmt("(%s) = ", name));
            Names all = {0};
            each (j, im->names) push(all, im->names.items[j]);
            push(all, name);
            Place first = im->sites.items[0].at;
            first.column--;
            return edit((Span) {first, im->path_place}, show_names(all));
        }
        if (strcmp(im->path, path) > 0 && compare_places(im->origin.at, before) < 0) before = im->origin.at;
    }
    if (header.from.line == header.to.line) {
        if (before.column == header.to.column - 1) return edit(span(before, 0), fmt(", %s", entry));
        return edit(span(before, 0), fmt("%s, ", entry));
    }
    before.column = 1;
    return edit(span(before, 0), fmt("\t%s,\n", entry));
}

static Json *action(File *f, Text title, Text kind, Json *change) {
    Json *result = object(), *edits = array(), *changes = object(), *workspace = object();
    put_text(result, "title", title);
    put_text(result, "kind", kind);
    add(edits, change);
    put(changes, uri_of(f->path), edits);
    put(workspace, "changes", changes);
    put(result, "edit", workspace);
    return result;
}

static Json *remove_unused(File *f) {
    Imports imports = f->module->imports;
    if (!imports.len || f->module->damaged) return NULL;
    Span header = group(f);
    Buffer b = {0};
    bool changed = false;
    each (i, imports) {
        Import *im = &imports.items[i];
        if (!im->used && !im->mentions.len) {
            changed = true;
            continue;
        }
        Names kept = {0};
        each (j, im->names) {
            Text name = im->names.items[j];
            if (index_of(im->mentions, name) >= 0)
                push(kept, name);
            else
                changed = true;
        }
        if (im->explicit_alias && !im->used) changed = true;
        Text alias = im->explicit_alias && im->used ? fmt("%s = ", im->alias) : "";
        writef(&b, "\t%s%s%s,\n", alias, show_names(kept), im->path);
    }
    if (!changed) return NULL;
    // Never discard an import comment as part of an automatic fix.
    for (int line = header.from.line; line <= header.to.line; line++)
        if (strstr(line_at(f, line), "//")) return NULL;
    if (b.len) return edit(header, fmt("(\n%s)", b.data));
    if (header.to.line < f->lines.len && !*advance(line_at(f, header.to.line), header.to.column - 1)) {
        header.to.line++;
        header.to.column = 1;
        while (header.to.line < f->lines.len && !*line_at(f, header.to.line)) header.to.line++;
    }
    return edit(header, "");
}

Json *actions(File *f, Json *params) {
    Json *out = array(), *start = get(get(params, "range"), "start");
    Place at = {f->path, number(start, "line") + 1, number(start, "character") + 1};
    Context c = context_at(f, at);
    Json *only = get(get(params, "context"), "only");
    Text kind = string(cJSON_GetArrayItem(only, 0));
    bool fixes = !*kind || same(kind, "quickfix");
    Json *remove = remove_unused(f);
    if (remove && (!*kind || same(kind, "source.organizeImports") || same(kind, "source")))
        add(out, action(f, "Organize imports", "source.organizeImports", remove));
    if (!fixes) return out;
    if (remove && at.line <= group(f).to.line)
        add(out, action(f, "Remove the unused import", "quickfix", duplicate(remove)));
    Use *use = use_at(f, at);
    if (use && use->declaration && use->target && !use->target->used && use->target->owner &&
        use->target->form == VAR) {
        Text name = fmt("_%s", use->name);
        add(out,
            action(f, fmt("Write '%s', which says that it is not used", name), "quickfix", edit(use->where, name)));
    }
    if (!use && !c.prose && c.word.to.column > c.word.from.column) {
        Text start = advance(line_at(f, at.line), c.word.from.column - 1);
        Text word = copy(start, c.word.to.column - c.word.from.column);
        bool module = start[strlen(word)] == '.';
        Modules all = available(f);
        each (i, all) {
            Module *m = all.items[i];
            if (module && !same(word, last_name(m->path))) continue;
            if (!module) {
                read_exports(m);
                if (index_of(m->exports, word) < 0) continue;
            }
            Json *change = import_edit(f, m->path, module ? NULL : word);
            Text title = module ? fmt("Import '%s'", m->path) : fmt("Import '%s' from '%s'", word, m->path);
            if (change) add(out, action(f, title, "quickfix", change));
        }
    }
    return out;
}
