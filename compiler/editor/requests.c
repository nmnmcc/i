// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"

static Json *formatting(File *file) {
    Json *edits = array();
    Diagnostic diag;
    report = &diag;
    if (!setjmp(diag.leave)) {
        Text result = format_source(file->path, file->source);
        if (!same(result, file->source)) {
            // Leave complete, unchanged lines outside the edit. This
            // preserves breakpoints, selections and folded definitions.
            Text old = file->source;
            size_t first = 0, a = strlen(old), b = strlen(result);
            int line = 1;
            for (size_t i = 0; i < a && i < b && old[i] == result[i]; i++) {
                if (old[i] == '\n') {
                    first = i + 1;
                    line++;
                }
            }
            size_t stop = a, next = b;
            while (a > first && b > first && old[a - 1] == result[b - 1]) {
                a--;
                b--;
                if (a && b && old[a - 1] == '\n' && result[b - 1] == '\n') {
                    stop = a;
                    next = b;
                }
            }
            Place start = {file->path, line, 1}, end = start;
            Text tail = old + first;
            for (size_t i = first; i < stop; i++)
                if (old[i] == '\n') {
                    tail = old + i + 1;
                    end.line++;
                }
            end.column += units(copy(tail, old + stop - tail));
            add(edits, edit((Span) {start, end}, copy(result + first, next - first)));
        }
    }
    report = NULL;
    return edits;
}

Json *answer(Workspace *w, Json *request) {
    Text method = text(request, "method");
    Json *params = get(request, "params"), *doc = get(params, "textDocument");
    File *file = file_at(w, file_of(text(doc, "uri")));
    if (same(method, "workspace/willRenameFiles")) return move_files(w, get(params, "files"));
    if (same(method, "completionItem/resolve")) return duplicate(params);
    if (same(method, "workspace/symbol")) return symbols(w, text(params, "query"));
    if (doc && !file) {
        w->error = -32602;
        w->message = "Open the i document first.";
        return NULL;
    }
    if (file && same(method, "textDocument/formatting")) return formatting(file);
    if (file) {
        index_file(file);
        if (same(method, "textDocument/documentSymbol")) return outline(file);
        if (same(method, "textDocument/codeAction")) return actions(file, params);
        if (same(method, "textDocument/inlayHint")) return hints(file, get(params, "range"));
        if (same(method, "textDocument/semanticTokens/full")) return colors(file);
        if (same(method, "textDocument/codeLens")) return w->runs ? lenses(file) : array();
        Json *cursor = get(params, "position");
        Place p = {file->path, number(cursor, "line") + 1, number(cursor, "character") + 1};
        Use *use = use_at(file, p);
        if (same(method, "textDocument/completion")) return complete(context_at(file, p));
        if (same(method, "textDocument/signatureHelp")) return signature_help(context_at(file, p));
        if (same(method, "textDocument/references"))
            return references(w, file, use, cJSON_IsTrue(get(get(params, "context"), "includeDeclaration")), false);
        if (same(method, "textDocument/documentHighlight")) return references(w, file, use, true, true);
        if (same(method, "textDocument/prepareRename")) return rename_name(w, file, use, NULL);
        if (same(method, "textDocument/rename")) return rename_name(w, file, use, text(params, "newName"));
        if (same(method, "textDocument/hover")) return hover(use);
        if (same(method, "textDocument/definition")) {
            if (!use || !use->target) return NULL;
            if (use->kind == NAMESPACE && use->target->module)
                return location(span((Place) {use->target->module->file, 1, 1}, 0));
            return location(definition(use));
        }
    }
    w->error = -32601;
    w->message = fmt("Unknown method '%s'.", method);
    return NULL;
}
