// SPDX-License-Identifier: GPL-3.0-or-later
// Reference output for the front end written in i.
#include "compiler.h"

static void inspect(Text mode, Text file) {
    report = alloc(sizeof *report);
    if (setjmp(report->leave)) {
        Place at = report->place;
        printf("%s %d %d %s\n", report->rule, at.line, at.column, report->message);
        return;
    }
    Text source = read_file(file);
    Tokens ts = same(mode, "layout")    ? written(file, source)
                : same(mode, "partial") ? partial_tokens(file, source)
                                        : scan(file, source);
    if (same(mode, "count")) {
        printf("%d\n", ts.len);
        return;
    }
    static Text kinds[] = {"symbol", "name", "ignored", "type", "int", "float", "string", "end", "comment"};
    each (i, ts) {
        Token t = ts.items[i];
        printf("%s %d %d %d %s\n", kinds[t.kind], t.at.line, t.at.column, t.close, t.text);
    }
}

int main(int argc, char **argv) {
    for (int i = 2; i < argc; i++) {
        inspect(argv[1], argv[i]);
        report = NULL;
        reset();
    }
    return ferror(stdout) != 0;
}
