// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <dirent.h>
#include <sys/stat.h>

// An i file outside a package's src directory is a stand-alone program,
// even if one of its parents happens to contain an i.toml.
Text project_of(Text path) {
    for (Text dir = directory_of(path); !same(dir, "/"); dir = directory_of(dir)) {
        if (!ends(dir, "/src")) continue;
        Text root = directory_of(dir);
        if (exists(fmt("%s/i.toml", root))) return root;
    }
    return path;
}

Text line_at(File *f, int line) {
    if (line <= 0) return "";
    if (!f->lines.len) {
        for (Text p = f->source;;) {
            size_t n = strcspn(p, "\n");
            push(f->lines, copy(p, n - (n && p[n - 1] == '\r')));
            if (!p[n]) break;
            p += n + 1;
        }
    }
    return line > f->lines.len ? "" : f->lines.items[line - 1];
}

File *module_file(View *view, Module *m) {
    each (i, view->files)
        if (view->files.items[i]->module == m) return view->files.items[i];
    return NULL;
}

File *file_at(Workspace *w, Text path) {
    if (!path) return NULL;
    File *imported = NULL;
    each (i, w->views) {
        View *view = w->views.items[i];
        each (j, view->files) {
            File *f = view->files.items[j];
            if (!same(path, f->path)) continue;
            if (same(project_of(path), view->root)) return f;
            imported = f;
        }
    }
    return imported;
}

static void include(View *view, Module *m) {
    if (!m->file || !m->source) return;
    File *f = alloc(sizeof(File));
    f->view = view;
    f->module = m;
    f->source = m->source;
    f->path = m->file;
    Package *owner = package_of(&view->program, m->path);
    f->readonly = owner && (owner->cached || (same(owner->name, "std") && owner != view->program.project));
    push(view->files, f);
}

View *open_project(Workspace *w, Text root) {
    each (i, w->views)
        if (same(root, w->views.items[i]->root)) return w->views.items[i];
    View *view = alloc(sizeof(View));
    push(w->views, view);
    view->root = root;
    Program *p = &view->program;
    p->library = fmt("%s/pkgs", installation());
    p->expansion_seconds = 10;
    analyze(p, root, true, false);
    each (i, p->modules) include(view, p->modules.items[i]);
    return view;
}

// Find unopened projects only for workspace queries. A source search
// reads declarations. A reference search checks just the projects that
// import the module, so it does not expand unrelated programs.
static void projects(Text dir, Names *roots) {
    DIR *d = opendir(dir);
    if (!d) return;
    if (exists(fmt("%s/i.toml", dir)) && index_of(*roots, dir) < 0) push(*roots, dir);
    struct dirent *item;
    while ((item = readdir(d))) {
        Text name = item->d_name;
        if (name[0] == '.' || same(name, "node_modules") || same(name, "bin") || same(name, "obj")) continue;
        if (item->d_type != DT_DIR && item->d_type != DT_UNKNOWN) continue;
        Text child = fmt("%s/%s", dir, name);
        struct stat st;
        if (!lstat(child, &st) && S_ISDIR(st.st_mode)) projects(child, roots);
    }
    closedir(d);
}

void load_clients(Workspace *w, Text module) {
    if (module && (!*module || *module == '%' || !strncmp(module, "std/", 4))) return;
    Names roots = {0};
    each (i, w->folders) projects(w->folders.items[i], &roots);
    each (i, roots) {
        Text root = roots.items[i];
        bool loaded = false;
        each (j, w->views)
            if (same(w->views.items[j]->root, root)) loaded = true;
        if (loaded) continue;
        Text src = fmt("%s/src", root);
        struct stat st;
        if (stat(src, &st) || !S_ISDIR(st.st_mode)) continue;
        Names files = {0};
        list_files(src, &files, false);
        if (!files.len) continue;
        if (module) {
            each (j, files) {
                Module m = {.file = files.items[j]};
                read_exports(&m);
                bool client = false;
                each (k, m.imports)
                    if (same(m.imports.items[k].path, module)) client = true;
                if (client) {
                    open_project(w, root);
                    break;
                }
            }
            continue;
        }
        View *v = alloc(sizeof(View));
        v->root = root;
        push(w->views, v);
        each (j, files) {
            Module *m = alloc(sizeof(Module));
            m->file = files.items[j];
            Text path = m->file + strlen(src) + 1;
            m->path = copy(path, strlen(path) - 2);
            read_exports(m);
            each (k, m->scope.bindings) {
                Node *n = m->scope.bindings.items[k];
                if (n->name) push(m->mentions, ((Mention) {at(n), n, n->name, true}));
            }
            include(v, m);
        }
    }
}

static Json *diagnostic(File *file, Problem issue) {
    static const struct {
        Text rule, heading;
    } sections[] = {

#include "sections.h"
    };
    Place p = issue.place;
    Text line = line_at(file, p.line);
    Text start = advance(line, p.column - 1);
    int n = (int) strspn(start, "#_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789");
    if (!n && *start) n = (unsigned char) *start >= 240 ? 2 : 1;
    Json *d = object();
    int section = 0, part = 0;
    sscanf(issue.rule, "%d.%d", &section, &part);
    put_text(d, "code", fmt("I%02d%02d", section, part));
    put_text(d, "source", "i");
    put_num(d, "severity", 1);
    put_text(d, "message", issue.message);
    put(d, "range", range(span(p, n)));
    for (size_t i = 0; i < sizeof sections / sizeof *sections; i++)
        if (same(issue.rule, sections[i].rule)) {
            Json *link = object();
            put_text(link, "href", fmt("https://github.com/nmnmcc/i/blob/main/SPEC.md#%s", sections[i].heading));
            put(d, "codeDescription", link);
        }
    return d;
}

static void publish(File *file, Source *doc, int fd) {
    Json *params = object(), *issues = array(), *notice = object();
    put_text(params, "uri", doc->uri);
    if (doc->version >= 0) put_num(params, "version", doc->version);
    Problems problems = file->view->program.errors;
    each (i, problems) {
        Problem issue = problems.items[i];
        if (!same(issue.place.file, file->path)) {
            if (issue.place.file && !ends(issue.place.file, "/i.toml")) continue;
            issue.place = (Place) {file->path, 1, 1};
        }
        add(issues, diagnostic(file, issue));
    }
    put(params, "diagnostics", issues);
    put_text(notice, "jsonrpc", "2.0");
    put_text(notice, "method", "textDocument/publishDiagnostics");
    put(notice, "params", params);
    send_packet(fd, 'N', json(notice));
}

void load_workspace(Workspace *w, Json *options, int fd) {
    Json *folders = get(options, "workspaceFolders"), *folder;
    cJSON_ArrayForEach(folder, folders) {
        Text path = file_of(text(folder, "uri"));
        if (path) push(w->folders, path);
    }
    Text root = file_of(text(options, "rootUri"));
    if (!folders && root) push(w->folders, root);
    w->runs = cJSON_IsTrue(get(get(options, "initializationOptions"), "runs"));
    Names reads = {0};
    observed = &reads;
    for (Source *d = documents; d; d = d->next) {
        if (!ends(d->file, ".i")) continue;
        View *view = open_project(w, project_of(d->file));
        if (!file_at(w, d->file)) {
            // A broken manifest can prevent analysis. Formatting and
            // lexical completion are still useful on the open document.
            Module *m = alloc(sizeof(Module));
            m->file = d->file;
            m->source = d->text;
            m->path = "";
            include(view, m);
        }
    }
    observed = NULL;
    Json *patterns = array();
    each (i, reads) {
        Text path = reads.items[i];
        if (document(path)) continue;
        Text slash = strrchr(path, '/');
        char *name = (char *) fmt("%s", slash ? slash + 1 : path);
        for (char *p = name; *p; p++)
            if (strchr("*?{}[]!,", *p)) *p = '?';
        add(patterns, cJSON_CreateString(fmt("**/%s", name)));
        add(patterns, cJSON_CreateString(fmt("**/%s/*", name)));
    }
    if (patterns->child) send_packet(fd, 'W', json(patterns));
    for (Source *d = documents; d; d = d->next) {
        File *file = file_at(w, d->file);
        if (file) publish(file, d, fd);
    }
}
