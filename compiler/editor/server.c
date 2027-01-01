// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

// The protocol process owns the open documents. An analysis process
// inherits a snapshot of them. A change can stop that entire process
// group, including a compile-time program that never returns.
typedef struct Watch {
    struct Watch *next;
    char name[];
} Watch;

typedef struct Request {
    Text data, id;
    bool cancelled;
    struct Request *next;
} Request;

typedef struct {
    Text version, options;
    char *temporary;
    Request *first, *last;
    pid_t child;
    int fd;
    bool ready, busy, initialized, shutdown, watches;
    unsigned registration;
    Watch *patterns;
} Server;

static volatile sig_atomic_t stopping;

static void stop(int sig) { stopping = sig; }

static bool transfer(int fd, void *data, size_t n, bool writing) {
    char *p = data;
    while (n && !stopping) {
        ssize_t size = writing ? write(fd, p, n) : read(fd, p, n);
        if (size < 0 && errno == EINTR) continue;
        if (size <= 0) return false;
        p += size;
        n -= size;
    }
    return !n;
}

static void output(Text data) {
    printf("Content-Length: %zu\r\n\r\n%s", strlen(data), data);
    if (fflush(stdout)) stopping = SIGPIPE;
}

static Text input(void) {
    size_t size = 0;
    for (;;) {
        char line[8192];
        int n = 0;
        for (;;) {
            char c;
            if (n + 1 >= (int) sizeof line || !transfer(0, &c, 1, false)) return NULL;
            if (c == '\n') break;
            if (c != '\r') line[n++] = c;
        }
        line[n] = 0;
        if (!n) break;
        if (!strncasecmp(line, "Content-Length:", 15)) {
            char *end;
            unsigned long length = strtoul(line + 15, &end, 10);
            if (*end || !length || length > INT32_MAX) return NULL;
            size = length;
        }
    }
    if (!size) return NULL;
    char *data = alloc(size + 1);
    return transfer(0, data, size, false) ? data : NULL;
}

// Local messages carry one byte of kind and a native length. Only the
// protocol process writes to the editor's standard output.
static bool packet(int fd, char kind, Text data) {
    size_t size = strlen(data);
    return transfer(fd, &kind, 1, true) && transfer(fd, &size, sizeof size, true) &&
           transfer(fd, (char *) data, size, true);
}

void send_packet(int fd, char kind, Text data) {
    if (!packet(fd, kind, data)) _exit(1);
}

static Text receive_packet(int fd, char *kind) {
    size_t size;
    if (!transfer(fd, kind, 1, false) || !transfer(fd, &size, sizeof size, false) || size > INT32_MAX) return NULL;
    char *data = alloc(size + 1);
    return transfer(fd, data, size, false) ? data : NULL;
}

static void worker(int fd, Text options) {
    signal(SIGTERM, SIG_DFL);
    signal(SIGINT, SIG_DFL);
    signal(SIGHUP, SIG_DFL);
    setpgid(0, 0);
    int empty = open("/dev/null", O_RDWR);
    if (empty < 0 || dup2(empty, 0) < 0 || dup2(empty, 1) < 0) _exit(1);
    close(empty);
    Workspace workspace = {0};
    load_workspace(&workspace, parse_json(options), fd);
    send_packet(fd, '+', "");
    for (;;) {
        Mark mark = arena_mark();
        char kind;
        Text data = receive_packet(fd, &kind);
        if (!data) _exit(0);
        Json *request = parse_json(data);
        // Each answer starts with the same checked graph. A speculative
        // rename or completion can allocate and revisit its types freely.
        pid_t process = fork();
        if (!process) {
            Json *result = answer(&workspace, request);
            send_packet(fd, 'R', json(reply(get(request, "id"), result, workspace.error, workspace.message)));
            _exit(0);
        }
        int status = 0;
        if (process > 0)
            while (waitpid(process, &status, 0) < 0 && errno == EINTR) {
            }
        if (process < 0 || status)
            send_packet(fd, 'R', json(reply(get(request, "id"), NULL, -32603, "Cannot answer the request.")));
        arena_release(mark);
    }
}

static int remove_entry(Text path, const struct stat *stat, int kind, struct FTW *info) { return remove(path); }

static void finish(Server *s) {
    if (!s->child) return;
    close(s->fd);
    kill(-s->child, SIGKILL);
    while (waitpid(s->child, NULL, 0) < 0 && errno == EINTR) {
    }
    // Cancellation can interrupt an expansion between creation of its
    // files and normal cleanup. Only walk our own private directory.
    nftw(s->temporary, remove_entry, 16, FTW_DEPTH | FTW_PHYS);
    free(s->temporary);
    s->temporary = NULL;
    s->child = 0;
    s->fd = -1;
    s->busy = s->ready = false;
}

static void start(Server *s) {
    Text tmp = getenv("TMPDIR");
    s->temporary = mkdtemp(strdup(fmt("%s/.i-editor.XXXXXX", tmp && *tmp ? tmp : "/tmp")));
    if (!s->temporary) fatal("Cannot make a temporary directory for analysis.");
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets)) fatal("Cannot open the editor channel.");
    int fd = sockets[1];
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    pid_t child = fork();
    if (child < 0) fatal("Cannot start the analyzer.");
    if (!child) {
        close(sockets[0]);
        setenv("TMPDIR", s->temporary, 1);
        worker(fd, s->options);
        _exit(0);
    }
    setpgid(child, child);
    close(fd);
    s->fd = sockets[0];
    s->child = child;
}

static void remove_first(Server *s) {
    Request *r = s->first;
    s->first = r->next;
    if (!s->first) s->last = NULL;
    free((void *) r->data);
    free((void *) r->id);
    free(r);
    s->busy = false;
}

static void dispatch(Server *s) {
    if (s->busy || s->shutdown) return;
    while (s->first && s->first->cancelled) remove_first(s);
    if (!s->first) return;
    if (!s->child) start(s);
    if (!s->ready) return;
    if (!packet(s->fd, 'Q', s->first->data)) {
        finish(s);
        output(json(reply(parse_json(s->first->id), NULL, -32603, "Analysis stopped.")));
        remove_first(s);
        if (s->first) start(s);
    } else
        s->busy = true;
}

static void register_files(Server *s, Json *patterns) {
    if (!s->watches) return;
    Json *request = object(), *params = object(), *list = array(), *item = object(), *options = object(),
         *watchers = array();
    put_text(request, "jsonrpc", "2.0");
    put_text(request, "method", "client/registerCapability");
    Text id = fmt("i-watch-%u", ++s->registration);
    put_text(request, "id", id);
    put_text(item, "id", id);
    put_text(item, "method", "workspace/didChangeWatchedFiles");
    Json *pattern;
    cJSON_ArrayForEach(pattern, patterns) {
        Text name = string(pattern);
        Watch *entry = s->patterns;
        while (entry && !same(name, entry->name)) entry = entry->next;
        if (entry) continue;
        entry = malloc(sizeof(Watch) + strlen(name) + 1);
        strcpy(entry->name, name);
        entry->next = s->patterns;
        s->patterns = entry;
        Json *watch = object();
        put_text(watch, "globPattern", name);
        add(watchers, watch);
    }
    if (!watchers->child) return;
    put(options, "watchers", watchers);
    put(item, "registerOptions", options);
    add(list, item);
    put(params, "registrations", list);
    put(request, "params", params);
    output(json(request));
}

static void delivered(Server *s) {
    char kind;
    Text message = receive_packet(s->fd, &kind);
    if (!message) {
        finish(s);
        while (s->first) {
            if (!s->first->cancelled) output(json(reply(parse_json(s->first->id), NULL, -32603, "Analysis stopped.")));
            remove_first(s);
        }
        return;
    }
    if (kind == '+') s->ready = true;
    if (kind == 'N') output(message);
    if (kind == 'W') register_files(s, parse_json(message));
    if (kind == 'R' && s->first) {
        if (!s->first->cancelled) output(message);
        remove_first(s);
    }
}

static void forget(Source **slot) {
    Source *s = *slot;
    *slot = s->next;
    free((void *) s->uri);
    free((void *) s->file);
    free((void *) s->text);
    free(s);
}

static void change_document(Text method, Json *params) {
    Json *doc = get(params, "textDocument");
    Text uri = text(doc, "uri"), file = file_of(uri);
    if (!file) return;
    Source **slot = &documents;
    while (*slot && !same((*slot)->file, file)) slot = &(*slot)->next;
    if (same(method, "textDocument/didClose")) {
        if (*slot) forget(slot);
        Json *notification = object(), *p = object();
        put_text(notification, "jsonrpc", "2.0");
        put_text(notification, "method", "textDocument/publishDiagnostics");
        put_text(p, "uri", uri);
        put(p, "diagnostics", array());
        put(notification, "params", p);
        output(json(notification));
        return;
    }
    Json *content = get(doc, "text"), *change;
    cJSON_ArrayForEach(change, get(params, "contentChanges")) content = get(change, "text");
    if (!cJSON_IsString(content)) return;
    if (!*slot) {
        Source *s = calloc(1, sizeof(Source));
        s->uri = strdup(uri);
        s->file = strdup(file);
        *slot = s;
    }
    Source *s = *slot;
    free((void *) s->text);
    s->text = strdup(string(content));
    s->version = get(doc, "version") ? number(doc, "version") : -1;
}

static void change_folders(Server *s, Json *event) {
    Json *options = parse_json(s->options), *folders = array(), *item, *removed;
    cJSON_ArrayForEach(item, get(options, "workspaceFolders")) {
        bool keep = true;
        cJSON_ArrayForEach(removed, get(event, "removed")) if (same(text(item, "uri"), text(removed, "uri"))) keep =
            false;
        if (keep) add(folders, duplicate(item));
    }
    cJSON_ArrayForEach(item, get(event, "added")) add(folders, duplicate(item));
    cJSON_DeleteItemFromObjectCaseSensitive(options, "workspaceFolders");
    put(options, "workspaceFolders", folders);
    free((void *) s->options);
    s->options = strdup(json(options));
}

static void handle(Server *s, Text data) {
    Json *request = parse_json(data);
    if (!request) {
        output(json(reply(NULL, NULL, -32700, "Invalid JSON.")));
        return;
    }
    Text method = text(request, "method");
    Json *id = get(request, "id"), *p = get(request, "params");
    if (!*method) return;
    if (same(method, "exit")) {
        stopping = 1;
        return;
    }
    if (same(method, "initialize") && !s->initialized) {
        s->options = strdup(cJSON_IsObject(p) ? json(p) : "{}");
        s->initialized = true;
        Json *capabilities = get(get(p, "capabilities"), "workspace");
        s->watches = cJSON_IsTrue(get(get(capabilities, "didChangeWatchedFiles"), "dynamicRegistration"));
        output(json(reply(id, initialize(s->version), 0, NULL)));
    } else if (!s->initialized || s->shutdown || same(method, "initialize")) {
        if (id) output(json(reply(id, NULL, s->initialized ? -32600 : -32002, "Unexpected request.")));
    } else if (same(method, "initialized")) {
        register_files(s, parse_json("[\"**/*.i\",\"**/*.c\",\"**/*.h\",\"**/i.toml\",\"**/i.lock\"]"));
    } else if (same(method, "shutdown")) {
        finish(s);
        s->shutdown = true;
        output(json(reply(id, NULL, 0, NULL)));
    } else if (same(method, "$/cancelRequest")) {
        Json *cancel = get(p, "id");
        for (Request *r = s->first; r && cancel; r = r->next)
            if (!r->cancelled && same(r->id, json(cancel))) {
                r->cancelled = true;
                output(json(reply(cancel, NULL, -32800, "Request cancelled.")));
                break;
            }
    } else if (same(method, "textDocument/didOpen") || same(method, "textDocument/didChange") ||
               same(method, "textDocument/didClose") || same(method, "textDocument/didSave") ||
               same(method, "workspace/didChangeWatchedFiles") || same(method, "workspace/didChangeWorkspaceFolders")) {
        finish(s);
        if (same(method, "workspace/didChangeWorkspaceFolders"))
            change_folders(s, get(p, "event"));
        else if (get(p, "textDocument"))
            change_document(method, p);
        if (documents) start(s);
    } else if (id) {
        Request *r = calloc(1, sizeof *r);
        r->data = strdup(data);
        r->id = strdup(json(id));
        if (s->last)
            s->last->next = r;
        else
            s->first = r;
        s->last = r;
    }
}

static void release(void *value) { (void) value; }

int main(int argc, char **argv) {
    Server server = {.version = argc > 1 ? argv[1] : "", .fd = -1};
    cJSON_Hooks hooks = {alloc, release};
    cJSON_InitHooks(&hooks);
    signal(SIGPIPE, SIG_IGN);
    struct sigaction action = {.sa_handler = stop};
    sigaction(SIGTERM, &action, NULL);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGHUP, &action, NULL);
    while (!stopping) {
        struct pollfd events[] = {{0, POLLIN, 0}, {server.fd, POLLIN, 0}};
        if (poll(events, 2, -1) < 0) {
            if (errno == EINTR) continue;
            break;
        }
        Mark mark = arena_mark();
        if (events[0].revents) {
            Text data = input();
            if (!data) break;
            handle(&server, data);
        } else if (events[1].revents)
            delivered(&server);
        dispatch(&server);
        arena_release(mark);
    }
    finish(&server);
    while (server.first) remove_first(&server);
    while (documents) forget(&documents);
    while (server.patterns) {
        Watch *entry = server.patterns;
        server.patterns = entry->next;
        free(entry);
    }
    free((void *) server.options);
    reset();
    return server.shutdown ? 0 : 1;
}
