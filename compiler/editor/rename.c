// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"

static bool refers(Use *use, Use *target) {
    if (!use->target || !target->target) return false;
    if (use->target == target->target) return true;
    // The same dependency can be checked separately in several
    // projects. Its definition is at the same source location in each.
    Span a = definition(use), b = definition(target);
    return same(a.from.file, b.from.file) && !compare_places(a.from, b.from);
}

static Files referring_files(Workspace *w, File *file, Use *target) {
    Files result = {0};
    if (target->kind == NAMESPACE || (target->target && target->target->owner && !target->target->global)) {
        push(result, file);
        return result;
    }
    File *source = file_at(w, definition(target).from.file);
    if (source && !source->readonly) load_clients(w, source->module->path);
    Names seen = {0};
    each (i, w->views) {
        View *v = w->views.items[i];
        each (j, v->files) {
            File *f = v->files.items[j];
            if (index_of(seen, f->path) >= 0 || !strstr(f->source, target->name)) continue;
            push(seen, f->path);
            index_file(f);
            each (k, f->uses)
                if (refers(&f->uses.items[k], target)) {
                    push(result, f);
                    break;
                }
        }
    }
    return result;
}

Json *references(Workspace *w, File *file, Use *target, bool include, bool highlight) {
    Json *out = array();
    if (!target || !target->target) return out;
    Files files = {0};
    if (highlight)
        push(files, file);
    else
        files = referring_files(w, file, target);
    each (i, files) {
        File *f = files.items[i];
        each (j, f->uses) {
            Use *use = &f->uses.items[j];
            if ((!include && use->declaration) || !refers(use, target)) continue;
            if (highlight) {
                Json *entry = object();
                put(entry, "range", range(use->where));
                put_num(entry, "kind", use->declaration ? 3 : 2);
                add(out, entry);
            } else
                add(out, location(use->where));
        }
    }
    return out;
}

static Json *refuse(Workspace *w, Text reason) {
    w->error = -32602;
    w->message = reason;
    return NULL;
}

static bool valid(Text name, Text old) {
    if ((*old == '#') != (*name == '#')) return false;
    if (*old == '#') {
        name++;
        old++;
    }
    bool upper = *old >= 'A' && *old <= 'Z';
    if (upper)
        return *name >= 'A' && *name <= 'Z' &&
               !name[strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")];
    return *name >= 'a' && *name <= 'z' && !name[strspn(name, "abcdefghijklmnopqrstuvwxyz_0123456789")];
}

static void change(Json *edits, Span place, Text value) {
    Text uri = uri_of(place.from.file);
    Json *list = get(edits, uri);
    if (!list) {
        list = array();
        put(edits, uri, list);
    }
    add(list, edit(place, value));
}

// Renaming an identifier never changes the line breaks. Translate
// references and definitions independently, even in a second project.
static Place translated(Place p, Json *edits) {
    if (!p.file) return p;
    int column = p.column;
    Json *item;
    cJSON_ArrayForEach(item, get(edits, uri_of(p.file))) {
        Json *range = get(item, "range"), *from = get(range, "start"), *to = get(range, "end");
        if (number(from, "line") != p.line - 1 || number(to, "character") >= column) continue;
        p.column += units(text(item, "newText")) - number(to, "character") + number(from, "character");
    }
    return p;
}

static bool changed_meaning(File *before, File *after, Json *edits, Use *chosen, Text name) {
    index_file(before);
    index_file(after);
    each (i, before->uses) {
        Use *use = &before->uses.items[i];
        if (!use->target || use->declaration || use->kind == NAMESPACE) continue;
        if (!same(use->name, name) && !same(use->name, chosen->name)) continue;
        Use *fresh = use_at(after, translated(use->where.from, edits));
        if (!fresh || !fresh->target) return true;
        Place expected = translated(definition(use).from, edits);
        Place actual = definition(fresh).from;
        if (!same(expected.file, actual.file) || compare_places(expected, actual)) return true;
    }
    return false;
}

// Check the proposed program in this request's private copy of the
// workspace. This also detects changes to named arguments and exports.
static Text check_edits(Workspace *w, Json *edits, Use *chosen, Text name) {
    Json *entry;
    cJSON_ArrayForEach(entry, edits) {
        Text file = file_of(entry->string);
        Text original = read_file(file), cursor = original;
        int line = 1;
        Text start = cursor;
        Buffer next = {0};
        Json *item;
        cJSON_ArrayForEach(item, entry) {
            Json *span = get(item, "range"), *from = get(span, "start"), *to = get(span, "end");
            while (line <= number(from, "line")) {
                Text end = strchr(start, '\n');
                if (!end) return "A source location is no longer available.";
                start = end + 1;
                line++;
            }
            Text at = advance(start, number(from, "character"));
            if (at < cursor) return "Two changes would overlap.";
            writef(&next, "%.*s%s", (int) (at - cursor), cursor, text(item, "newText"));
            cursor = advance(start, number(to, "character"));
        }
        writef(&next, "%s", cursor);
        Source *overlay = alloc(sizeof(Source));
        *overlay = (Source) {file, next.data, entry->string, -1, documents};
        documents = overlay;
    }
    each (i, w->views) {
        View *v = w->views.items[i];
        bool affected = false;
        each (j, v->files)
            if (get(edits, uri_of(v->files.items[j]->path))) affected = true;
        if (!affected) continue;
        Mark mark = arena_mark();
        Workspace trial = {0};
        View *now = open_project(&trial, v->root);
        if (now->program.errors.len && !v->program.errors.len)
            return fmt("With the name '%s', the program would have an error. %s", name,
                       now->program.errors.items[0].message);
        each (j, v->files) {
            File *f = v->files.items[j];
            if (!get(edits, uri_of(f->path))) continue;
            File *after = file_at(&trial, f->path);
            if (!after || changed_meaning(f, after, edits, chosen, name))
                return fmt("A reference would change its meaning because '%s' is already defined.", name);
        }
        arena_release(mark);
    }
    return NULL;
}

Json *rename_name(Workspace *w, File *file, Use *use, Text name) {
    if (!use || !use->target) return name ? refuse(w, "Choose a name with a definition.") : NULL;
    Span site = definition(use);
    File *source = file_at(w, site.from.file);
    if (!source || source->readonly || (source->module && source->module == source->view->program.foundation))
        return refuse(w, "The definition comes from a git repository or the installed toolchain.");
    if (use->kind == NAMESPACE && !same(source->path, file->path))
        return refuse(w, "Add an explicit import before renaming this module.");
    if (!name) {
        Json *result = object();
        put(result, "range", range(use->where));
        put_text(result, "placeholder", use->name);
        return result;
    }
    if (!valid(name, use->name)) return refuse(w, fmt("'%s' is not a valid replacement for '%s'.", name, use->name));
    Json *result = object(), *edits = object();
    put(result, "changes", edits);
    if (same(name, use->name)) return result;
    Files files = referring_files(w, file, use);
    each (i, files) {
        File *f = files.items[i];
        if (f->readonly) return refuse(w, "A reference comes from a git repository.");
        each (j, f->uses) {
            Use *other = &f->uses.items[j];
            if (other->declaration && same(other->name, name) && other->target && same(f->path, source->path) &&
                other->target->owner == use->target->owner && other->kind != PROPERTY && use->kind != PROPERTY)
                return refuse(w, fmt("'%s' would be defined more than once.", name));
            if (!refers(other, use)) continue;
            bool implicit = false;
            if (other->declaration && other->kind == NAMESPACE)
                each (k, f->module->imports) {
                    Import *im = &f->module->imports.items[k];
                    if (same(im->alias, use->name) && !im->explicit_alias) {
                        change(edits, span(im->path_place, 0), fmt("%s = ", name));
                        implicit = true;
                    }
                }
            if (!implicit) change(edits, other->where, name);
        }
    }
    Text reason = check_edits(w, edits, use, name);
    return reason ? refuse(w, reason) : result;
}

static bool below(Text path, Text prefix) {
    if (!path || !prefix) return false;
    size_t n = strlen(prefix);
    return !strncmp(path, prefix, n) && (!path[n] || path[n] == '/');
}

Json *move_files(Workspace *w, Json *files) {
    each (i, w->views) {
        View *v = w->views.items[i];
        each (j, v->files) {
            File *f = v->files.items[j];
            if (f->readonly) continue;
            Json *move;
            cJSON_ArrayForEach(move, files) if (below(f->path, file_of(text(move, "oldUri"))))
                load_clients(w, f->module->path);
        }
    }
    Json *edits = object(), *result = object();
    Names seen = {0};
    each (i, w->views) {
        View *v = w->views.items[i];
        each (j, v->files) {
            File *f = v->files.items[j];
            if (f->readonly || index_of(seen, f->path) >= 0) continue;
            push(seen, f->path);
            each (k, f->module->imports) {
                Import *im = &f->module->imports.items[k];
                Package *pkg = package_of(&v->program, im->path);
                if (!pkg || pkg->cached || !im->module || !im->module->file) continue;
                Text root = fmt("%s/src", pkg->root), path = im->module->file;
                Json *move;
                cJSON_ArrayForEach(move, files) {
                    Text from = file_of(text(move, "oldUri")), to = file_of(text(move, "newUri"));
                    if (!below(path, from) || !below(to, root)) continue;
                    Text next = fmt("%s%s", to, path + strlen(from));
                    if (!ends(next, ".i")) continue;
                    Text rest = next + strlen(root);
                    Text module = fmt("%s%s", pkg->name, copy(rest, strlen(rest) - 2));
                    change(edits, span(im->path_place, units(im->path)), module);
                    Text last = strrchr(module, '/');
                    if (last && !im->explicit_alias && !same(last + 1, im->alias)) {
                        index_file(f);
                        each (l, f->uses) {
                            Use *use = &f->uses.items[l];
                            if (!use->declaration && use->kind == NAMESPACE && same(use->name, im->alias))
                                change(edits, use->where, last + 1);
                        }
                    }
                }
            }
        }
    }
    put(result, "changes", edits);
    return result;
}
