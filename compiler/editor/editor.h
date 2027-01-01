// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef I_EDITOR_H
#define I_EDITOR_H

#include "compiler.h"
#include "cJSON.h"

typedef cJSON Json;

static inline Json *object(void) { return cJSON_CreateObject(); }

static inline Json *array(void) { return cJSON_CreateArray(); }

static inline Json *get(Json *o, Text name) { return cJSON_GetObjectItemCaseSensitive(o, name); }

static inline Text string(Json *o) { return cJSON_IsString(o) ? o->valuestring : ""; }

static inline Text text(Json *o, Text name) { return string(get(o, name)); }

static inline int number(Json *o, Text name) {
    Json *n = get(o, name);
    return cJSON_IsNumber(n) ? n->valueint : 0;
}

static inline void add(Json *list, Json *value) { cJSON_AddItemToArray(list, value); }

static inline void put(Json *o, Text name, Json *value) { cJSON_AddItemToObject(o, name, value); }

static inline void put_text(Json *o, Text name, Text value) { cJSON_AddStringToObject(o, name, value ? value : ""); }

static inline void put_num(Json *o, Text name, int n) { cJSON_AddNumberToObject(o, name, n); }

static inline void put_bool(Json *o, Text name, bool yes) { cJSON_AddBoolToObject(o, name, yes); }

static inline Text json(Json *value) { return cJSON_PrintUnformatted(value); }

static inline Json *parse_json(Text source) { return cJSON_ParseWithOpts(source, NULL, true); }

static inline Json *duplicate(Json *o) { return cJSON_Duplicate(o, true); }

typedef struct {
    Place from, to;
} Span;
typedef struct View View;
typedef struct File File;

typedef struct {
    Span where;
    Node *target, *expression;
    Text name;
    int kind;
    bool declaration;
} Use;

enum { NAMESPACE, TYPE_NAME, FUNCTION_NAME, VARIABLE, PARAMETER, PROPERTY };

typedef VECTOR(Use) Uses;
typedef VECTOR(File *) Files;

struct File {
    View *view;
    Module *module;
    Text path, source;
    Names lines;
    Tokens tokens;
    Uses uses;
    Nodes calls, aliases;
    Modules available;
    bool indexed, readonly;
};

struct View {
    Text root;
    Program program;
    Files files;
};

typedef struct {
    VECTOR(View *) views;
    Names folders;
    bool runs;
    int error;
    Text message;
} Workspace;

Text file_of(Text uri);
Text uri_of(Text path);
Text directory_of(Text path);
Text project_of(Text path);
Text line_at(File *file, int line);
int units(Text s);
Text advance(Text s, int characters);
Span span(Place place, int length);
Json *position(Place here);
Json *range(Span span);
Json *location(Span span);
Json *edit(Span span, Text value);
Json *reply(Json *id, Json *result, int code, Text message);
Json *initialize(Text version);
void send_packet(int fd, char kind, Text data);

void load_clients(Workspace *w, Text module);
View *open_project(Workspace *w, Text root);
void load_workspace(Workspace *workspace, Json *options, int fd);
File *file_at(Workspace *workspace, Text path);
File *module_file(View *view, Module *module);
void index_file(File *file);
int compare_places(Place a, Place b);
Span definition(Use *use);
Use *use_at(File *file, Place p);
Node *local_name(Module *m, Text name);
Node *member_of(Node *type, Text name);
Node *type_of_name(Node *target);
Text detail(Node *target);
Text documentation(Node *target);
Json *markdown(Text signature, Text comment);
Json *outline(File *file);
Json *symbols(Workspace *workspace, Text query);
Json *hints(File *file, Json *range);
Json *colors(File *file);
Json *lenses(File *file);
Json *hover(Use *use);
Json *references(Workspace *workspace, File *file, Use *use, bool include, bool highlight);
Json *rename_name(Workspace *workspace, File *file, Use *use, Text name);
Json *move_files(Workspace *workspace, Json *files);

typedef struct {
    File *file;
    Place cursor;
    Span word;
    Text prefix;
    int before, open, callee, argument;
    bool prose, type;
    Node *args, *fn;
} Context;

Token token_at(File *file, int n);
Context context_at(File *file, Place cursor);
bool in_scope(File *file, Place p, Node *target);
Node *visible(File *file, Place p, Text name);
Json *signature_help(Context context);
Modules available(File *file);
Module *imported(File *file, Text alias, bool *automatic);
void read_exports(Module *module);
Text last_name(Text path);
Json *import_edit(File *file, Text path, Text name);
Json *complete(Context context);
Json *actions(File *file, Json *params);
Json *answer(Workspace *workspace, Json *request);
#endif
