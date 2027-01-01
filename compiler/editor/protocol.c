// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <ctype.h>

Text file_of(Text uri) {
    if (strncmp(uri, "file://", 7)) return NULL;
    Text p = uri + 7;
    if (!strncmp(p, "localhost/", 10)) p += 9;
    if (*p != '/') return NULL;
    char *path = alloc(strlen(p) + 1), *out = path;
    while (*p) {
        if (*p != '%') {
            *out++ = *p++;
            continue;
        }
        if (!isxdigit((unsigned char) p[1]) || !isxdigit((unsigned char) p[2])) return NULL;
        char pair[] = {p[1], p[2], 0};
        char c = (char) strtol(pair, NULL, 16);
        if (!c) return NULL;
        *out++ = c;
        p += 3;
    }
    return path;
}

Text uri_of(Text path) {
    Source *s = document(path);
    if (s) return s->uri;
    Buffer b = {0};
    writef(&b, "file://");
    for (const unsigned char *p = (const unsigned char *) path; *p; p++) {
        if (isalnum(*p) || strchr("-_.~/", *p))
            writef(&b, "%c", *p);
        else
            writef(&b, "%%%02X", *p);
    }
    return b.data;
}

Text directory_of(Text path) {
    Text slash = strrchr(path, '/');
    return slash && slash != path ? copy(path, slash - path) : "/";
}

// i and the editor count UTF-16 code units. Never put a cursor inside
// the UTF-8 encoding of a scalar, even for a partial edit.
int units(Text s) {
    int n = 0;
    for (; *s; s++) {
        unsigned char c = *s;
        if ((c & 192) != 128) n += c >= 240 ? 2 : 1;
    }
    return n;
}

Text advance(Text s, int n) {
    while (*s && n > 0) {
        n -= (unsigned char) *s >= 240 ? 2 : 1;
        s++;
        while (((unsigned char) *s & 192) == 128) s++;
    }
    return s;
}

Span span(Place p, int n) { return (Span) {p, {p.file, p.line, p.column + n}}; }

Json *position(Place p) {
    Json *o = object();
    put_num(o, "line", p.line > 0 ? p.line - 1 : 0);
    put_num(o, "character", p.column > 0 ? p.column - 1 : 0);
    return o;
}

Json *range(Span s) {
    Json *o = object();
    put(o, "start", position(s.from));
    put(o, "end", position(s.to));
    return o;
}

Json *location(Span s) {
    Json *o = object();
    put_text(o, "uri", uri_of(s.from.file));
    put(o, "range", range(s));
    return o;
}

Json *edit(Span s, Text value) {
    Json *o = object();
    put(o, "range", range(s));
    put_text(o, "newText", value);
    return o;
}

Json *reply(Json *id, Json *result, int code, Text message) {
    Json *out = object();
    put_text(out, "jsonrpc", "2.0");
    put(out, "id", id ? duplicate(id) : cJSON_CreateNull());
    if (code) {
        Json *error = object();
        put_num(error, "code", code);
        put_text(error, "message", message);
        put(out, "error", error);
    } else
        put(out, "result", result ? result : cJSON_CreateNull());
    return out;
}

Json *initialize(Text version) {
    Json *out = object(), *info = object();
    put_text(info, "name", "i");
    put_text(info, "version", version);
    put(out, "serverInfo", info);
    put(out, "capabilities",
        parse_json(
            "{\"positionEncoding\":\"utf-16\","
            "\"textDocumentSync\":{\"openClose\":true,\"change\":1,\"save\":true},"
            "\"completionProvider\":{\"triggerCharacters\":[\".\",\"#\",\"/\"],\"resolveProvider\":true},"
            "\"signatureHelpProvider\":{\"triggerCharacters\":[\"(\",\",\"]},"
            "\"hoverProvider\":true,\"definitionProvider\":true,\"referencesProvider\":true,"
            "\"documentHighlightProvider\":true,\"documentSymbolProvider\":true,\"workspaceSymbolProvider\":true,"
            "\"renameProvider\":{\"prepareProvider\":true},"
            "\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\",\"source.organizeImports\"]},"
            "\"codeLensProvider\":{\"resolveProvider\":false},\"inlayHintProvider\":true,"
            "\"semanticTokensProvider\":{\"legend\":{"
            "\"tokenTypes\":[\"namespace\",\"type\",\"function\",\"variable\",\"parameter\",\"property\"],"
            "\"tokenModifiers\":[\"declaration\"]},\"full\":true},"
            "\"documentFormattingProvider\":true,"
            "\"workspace\":{\"workspaceFolders\":{\"supported\":true,\"changeNotifications\":true},"
            "\"fileOperations\":{\"willRename\":{\"filters\":["
            "{\"scheme\":\"file\",\"pattern\":{\"glob\":\"**/*.i\",\"matches\":\"file\"}},"
            "{\"scheme\":\"file\",\"pattern\":{\"glob\":\"**/src/**\",\"matches\":\"folder\"}}]}}}}"));
    return out;
}
