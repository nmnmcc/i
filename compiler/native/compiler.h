// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef I_COMPILER_H
#define I_COMPILER_H

#include <stdbool.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef const char *Text;

typedef struct {
    Text file;
    int line, column;
} Place;

typedef struct {
    jmp_buf leave;
    Place place;
    Text rule, message;
} Diagnostic;

extern Diagnostic *report;
#define FORMAT(a, b) __attribute__((format(printf, a, b)))
_Noreturn void error(Place at, Text rule, Text format, ...) FORMAT(3, 4);
_Noreturn void fatal(Text format, ...) FORMAT(1, 2);
void *alloc(size_t size);

typedef struct {
    void *page;
    size_t used;
} Mark;

Mark arena_mark(void);
void arena_release(Mark start);
void reset(void);
Text copy(const char *start, size_t n);
Text fmt(Text format, ...) FORMAT(1, 2);

static inline bool same(Text a, Text b) { return a == b || (a && b && !strcmp(a, b)); }

bool ends(Text s, Text suffix);

// Unsaved editor documents shadow disk files in an analysis process.
typedef struct Source {
    Text file, text, uri;
    int version;
    struct Source *next;
} Source;

extern Source *documents;
Source *document(Text file);
Text read_file(Text file);
bool exists(Text file);
int command(const char *const *args, Text directory, Text *output);

typedef struct {
    char *data;
    size_t len, cap;
} Buffer;

void writef(Buffer *buffer, Text format, ...) FORMAT(2, 3);
void *grow(void *old, int n, size_t width);
#define VECTOR(type)                                                                                                   \
    struct {                                                                                                           \
        type *items;                                                                                                   \
        int len, cap;                                                                                                  \
    }
#define push(v, item)                                                                                                  \
    do {                                                                                                               \
        if ((v).len == (v).cap) {                                                                                      \
            (v).items = grow((v).items, (v).cap, sizeof(*(v).items));                                                  \
            (v).cap = (v).cap ? (v).cap * 2 : 4;                                                                       \
        }                                                                                                              \
        (v).items[(v).len++] = (item);                                                                                 \
    } while (0)
#define each(i, v) for (int i = 0; i < (v).len; i++)
typedef VECTOR(Text) Names;
extern Names *observed;

typedef struct {
    Place place;
    Text rule, message;
} Problem;

typedef VECTOR(Problem) Problems;
extern Problems *problems;
extern jmp_buf *recovery;
void note(Place place, Text rule, Text format, ...) FORMAT(3, 4);

// Resume at a definition or module boundary. Code inside a guard reports
// errors through error(), without retaining a pointer to a frame it left.
// Both actions must fall through and must not modify live local variables.
#define GUARD(action, on_error)                                                                                        \
    do {                                                                                                               \
        jmp_buf guard_next, *guard_previous = recovery;                                                                \
        recovery = &guard_next;                                                                                        \
        if (!setjmp(guard_next)) {                                                                                     \
            action;                                                                                                    \
        } else {                                                                                                       \
            on_error;                                                                                                  \
        }                                                                                                              \
        recovery = guard_previous;                                                                                     \
    } while (0)
int index_of(Names names, Text name);

typedef enum { SYMBOL, NAME, IGNORED, TYPE, INT, FLOAT, STRING, END, COMMENT, RAW } Kind;

typedef struct {
    Place at;
    Text text;
    Kind kind;
    int close;
    int external;
} Token;

typedef struct {
    Token *items;
    int len, cap;
    Names libraries;
} Tokens;

Tokens scan(Text file, Text source);
Tokens partial_tokens(Text file, Text source);
Tokens written(Text file, Text source);
Text format_source(Text file, Text source);
int format_files(int argc, char **argv);
typedef VECTOR(uint16_t) Units;
Units unescape(Token token);
Text quoted(Text start, Text end);

typedef enum {
    LITERAL,
    VAR,
    KEYS,
    CALL,
    GET,
    FUNCTION,
    BRANCH,
    BLOCK,
    BIND,
    DEFINE,
    PROVIDE,
    OP,
    NAMED,
    CHOICE,
    BOTH,
    EXCEPT,
    ARROW,
    MACRO,
    QUOTE,
    INSERT,
    FOREIGN,
    FROZEN,
    INPUT
} Form;

typedef enum { SINGLE, POSITIONS, LABELS, OTHERS } Rest;
typedef struct Node Node;
typedef struct Module Module;
typedef VECTOR(Node *) Nodes;

typedef struct {
    Nodes members;
    bool active, done;
} Group;

struct Node {
    Form form;
    Kind numeric;
    Token token;
    Text name, label, parameter;
    Place *key_place;
    Rest rest;
    Nodes parts, needs, arguments, references;
    Names parameters;
    Node **variables;
    Names *exposed;
    Node *annotation, *guard, *fallback;
    Node *binding, *value, *owner, *inferred, *expanded, *statement;
    Module *module;
    Group *group;
    int constructor, global, predicate, point;
    struct Target *target;
    bool invalid, used, reachable, addressed, checking, checked, definitions, generated, row, forward, mentioned,
        marked, binds, exhaustive;
};

#define part(x, n) ((x)->parts.items[n])
#define at(x) ((x)->token.at)
Node *node(Form form, Token t, Text name);
Node *unary(Form form, Token t, Node *a);
Node *binary(Form form, Token t, Node *a, Node *b);

typedef struct {
    Token origin;
    Place alias_place, path_place;
    Text path, alias;
    Names names, mentions;
    Tokens sites;
    Module *module;
    bool used, explicit_alias;
} Import;

typedef VECTOR(Import) Imports;
typedef struct Scope Scope;
typedef struct Program Program;

struct Scope {
    Scope *outer;
    Nodes bindings;
    Names parameters;
    Node **variables;
    Node *fn;
    Program *implicit;
};

// Locations survive expansion and recovery, even when a macro or an
// erroneous statement no longer occurs in the final syntax tree.
typedef struct {
    Place site;
    Node *target;
    Text name;
    bool declaration;
} Mention;

struct Module {
    Text path, file, source, code;
    Names expansions, libraries, lines;
    Imports imports;
    VECTOR(Mention) mentions;
    Nodes written;
    Tokens exported;
    Names exports, open;
    Node *body;
    Scope scope;
    bool loaded, declared, resolved, damaged;
};

typedef VECTOR(Module *) Modules;

typedef struct {
    Place at;
    bool reached;
} Point;

typedef struct {
    Text name, root;
    Names dependencies;
    bool cached;
} Package;

struct Program {
    Text library, cache, toolchain;
    Problems errors;
    VECTOR(Package *) packages;
    Package *project;
    Names companions, libraries;
    Buffer prototypes;
    Modules modules, order, tests;
    Module *main, *runner, *host, *prelude, *foundation, *testing;
    Node *unused;
    int constructors;
    unsigned expansion_seconds;
    Nodes globals;
    bool coverage, resolver;
    VECTOR(Point) points;
    Node *evaluation;
    int serial;
};

Module *prelude_module(Program *p, Import *im);
Text installation(void);
bool analyze(Program *program, Text source, bool all, bool testing);
void print_errors(Program *program);
bool invalid_reference(Node *statement);
int package_graph(Text root, Text *output);
Package *package_of(Program *p, Text path);
int cli(int argc, char **argv);
Node *annotation(Program *p, Module *m, Text source);
void parse(Module *m, Text source);
void parse_tokens(Module *m, Tokens tokens);
Text source_line(Module *m, int line);
Text comment_above(Module *m, int line);
Text module_comment(Module *m);
Node *definition_of(Module *m, Text name);
Node *union_of(Module *m, Text name);
Node *parse_statements(Text source);
void tests(Program *p);
void prepare_cache(Program *p, Text root);
Text c_compiler(void);
Text program_key(Program *p, Text source, bool release);
Text expansion_key(Text program, Text inputs);
void cache_executable(Text executable, Text path);
bool reuse(Text from, Text to);
void test_codes(Program *p, Text root, bool release);
void expansion_inputs(Module *m, Text directory, Text path, Text value);
void load(Program *p, Text input, bool tests);
void watch_tests(void);
void watch_ready(void);
void watch_input(Text path, bool package);
void list_files(Text dir, Names *files, bool formatting);
Node *lookup(Scope *scope, Text name);
Names position_names(Node *patterns);
int *destinations(Node *input, Names names, Node *args);
Node *accepted(Node *fn, Node *args);
Nodes place(Node *input, Node *args, bool *ok);
void coverage_points(Program *p);
bool need_parameter(Node *t, Text name);
void resolve(Program *p);
void unused_names(Program *p, Module *m);
Text evaluate(Program *p, Module *m, Node *call);
Text syntax_inputs(Program *p, Node *action);
Node *check_call(Program *p, Module *m, Node *call);
Node *evaluate_call(Program *p, Module *m, Node *macro);

typedef struct {
    Names parameters;
    Nodes arguments;
} Substitution;

Node *type_of(Form form, Text name);
Node *named(Text name);
Node *constructor_type(Node *def);
Node *copy_branch(Node *branch);
Node *copy_node(Node *type);
Node *field(Node *type, Text label, Rest rest);
Node *substitute(Node *type, Substitution sub);
Node *instantiate(Node *fn, Node *input);
Node *expand(Node *type);
Node *structure(Node *type);
Node *key(Node *type, int position, Text label);
Node *base(Node *type);
Node *intersect_type(Node *a, Node *b);
Node *without_type(Node *a, Node *b);
Node *unite(Node *left, Node *right);
bool atom(Node *type, Text name);
bool unknown(Node *type);
bool empty_type(Node *a);
bool equal_type(Node *a, Node *b);
bool relation_of(Node *a, Node *b, bool overlap);
bool simple_relation(Node *a, Node *b, bool overlap);
bool fits(Node *from, Node *to);
bool overlaps(Node *a, Node *b);
Text describe(Node *t);
Text group_hint(Node *given, Node *wanted);
_Noreturn void bad_argument(Module *here, Node *site, int number, Node *formal, Node *wanted, Node *given);
_Noreturn void bad_call(Module *here, Node *site, Node *fn, Node *args, Substitution sub, int mismatch);
_Noreturn void bad_pattern(Node *pattern, Node *input, Node *given);
_Noreturn void unreachable(Node *pattern, Node *test);
_Noreturn void missing_export(Node *site, Text alias, Module *m, Text name);
void validate_module(Module *m);
void groups(Node *block);
void type_groups(Node *block);
void check_recursion(Node *block);
bool mentions(Node *t, Names parameters);
void check_alias(Node *definition);
void parameter_kinds(Node *t, Names parameters, Place site);
void check(Program *p);
void check_expansion(Program *p);
void types(Program *p, FILE *out);

typedef struct {
    Nodes fields;
    int positions, labels, rest;
} KeyLayout;

KeyLayout key_layout(Node *keys);
bool same_keys(KeyLayout a, KeyLayout b);
Node *fixed_keys(Node *type);
int field_offset(KeyLayout layout, Node *item);

typedef struct {
    Node *main, *run, **sources;
} EntryPoints;

void write_core(Program *p, EntryPoints entry, FILE *out);
void core(Program *p, FILE *out);
void emit(Program *p, FILE *out);
#endif
