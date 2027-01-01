// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef I_SYNTAX_H
#define I_SYNTAX_H

#include "compiler.h"

// The same tree is produced by a template, a syntax argument and #Compiler.parse.
// Quoted string tokens stay quoted so a template can carry every UTF-16 code unit.
typedef struct Syntax Syntax;

struct Syntax {
    Text kind, text;
    Token literal;
    Node *insert;
    VECTOR(Syntax *) children;
    Place place;
};

typedef struct {
    bool hygienic;
    Nodes names;
    Module *module;
    Node *owner;
    Text (*qualify)(void *, Text, Place);
    void *context;
} Writing;

Syntax *syntax_expression(Writing writing, Node *x);
Syntax *syntax_statements(Node *block);
Syntax *syntax_type(Module *m, Node *x);
Node *read_syntax(Text data, Token t, int serial, bool definitions);
Syntax *read_argument(Text *cursor);
Node *quote_syntax(Program *p, Token t, Syntax *syntax);
#endif
