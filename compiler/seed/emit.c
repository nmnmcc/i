// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// The compiler emits a C function for each closure. The values in a frame are owned until moved
// into an argument, a result, or a field. A single exit path drops everything left in the frame.
typedef struct {
    int id, index;
    KeyLayout layout;
    Text name;
} StaticShape;

typedef struct {
    bool read;
    Nodes providers;
} Demand;

// An immutable expression can be copied into the generated code wherever
// it is used. Other values are owned by the frame until moved.
typedef struct {
    Text code;
    bool constant;
} Value;

typedef VECTOR(Value) Values;

static Value fixed(Text code) { return (Value) {code, true}; }

static Value stored(Text code) { return (Value) {code, false}; }

typedef struct {
    Program *program;
    Demand *demand;
    Node **sources;
    Value *globals;
    int global_count;
    Buffer declarations, constants, init, bodies;
    VECTOR(StaticShape) shapes;
    Names labels, strings, floats, integers, sets, tail_sites;
    Nodes services, predicates, static_functions;
    int serial;
} Generator;

typedef struct Frame {
    Generator *g;
    struct Frame *outer;
    Node *function, *branch;
    Buffer code;
    Nodes bindings;
    Values values;
    Names captures;
    int slots;
} Frame;

static Text fresh(Generator *g, Text prefix) { return fmt("%s%d", prefix, ++g->serial); }

static Text slot(int n) { return fmt("v[%d]", n); }

static Text move(Value value) { return value.constant ? value.code : fmt("i_move(&%s)", value.code); }

static Text keep(Value value) { return value.constant ? value.code : fmt("i_keep(%s)", value.code); }

// Static values already have an address. Reserve a writable slot only
// for a binding whose initializer runs at startup.
static Value global(Generator *g, Node *x) {
    Value *name = &g->globals[x->global];
    if (!name->code) *name = stored(fmt("globals[%d]", g->global_count++));
    return *name;
}

static Value temp(Frame *f, Text expression) {
    Text name = slot(f->slots++);
    writef(&f->code, "%s=%s;\nif(!%s)goto failed;\n", name, expression, name);
    return stored(name);
}

static void bind(Frame *f, Node *target, Value value) {
    if (target->global)
        writef(&f->code, "%s=%s;\n", global(f->g, target).code, keep(value));
    else {
        push(f->bindings, target);
        push(f->values, value);
    }
}

static Value closure(Frame *outer, Node *fn, bool top_level);

static Value lookup_value(Frame *f, Node *target) {
    if (!target) fatal("Missing binding during code generation.");
    if (target->global) return global(f->g, target);
    if (target->value == f->function && f->function && !target->forward) return stored("self");
    each (i, f->bindings)
        if (target == f->bindings.items[i]) return f->values.items[i];
    // A local function can appear before a value it captures and after a
    // call to it. At its first use all its dependencies are available (3.11).
    // Only a cycle of captures needs a slot to be filled in afterwards.
    if (target->owner == f->function && target->value && target->value->form == FUNCTION) {
        if (!target->checking) {
            target->checking = true;
            Value value = closure(f, target->value, false);
            target->checking = false;
            if (target->forward) {
                Value cell = lookup_value(f, target);
                writef(&f->code, "((Cell*)%s)->value=%s;\n", cell.code, move(value));
                return cell;
            }
            bind(f, target, value);
            return value;
        }
        target->forward = true;
        Value slot = temp(f, "i_cell(i_unit)");
        bind(f, target, slot);
        return slot;
    }
    if (!f->outer) error(at(target), "3.11", "'%s' is used before its definition.", target->name);
    Value outer = lookup_value(f->outer, target);
    if (outer.constant) return outer;
    Value capture = stored(fmt("I_CAPTURED(self,%d)", f->captures.len));
    push(f->captures, outer.code);
    bind(f, target, capture);
    return capture;
}

static Text string(Generator *g, Text quoted) {
    int found = index_of(g->strings, quoted);
    if (found < 0) {
        found = g->strings.len;
        push(g->strings, quoted);
        Units units = unescape((Token) {.text = quoted});
        writef(&g->declarations, "static const String str%d={{-1,I_STRING,0,0},%d,{", found, units.len);
        each (k, units) writef(&g->declarations, "%u,", units.items[k]);
        writef(&g->declarations, "0}};\n");
    }
    return fmt("((I)&str%d)", found);
}

// Keep source positions out of the success path of ordinary calls. A tail
// call passes two indices to its successor and can discard its frame.
// A standard library wrapper passes through the caller's positions unchanged.
static Text location(Generator *g, Node *x) {
    Place p = at(x);
    if (!p.file || p.line <= 0 || *p.file == '<' || g->program->evaluation) return NULL;
    size_t n = strlen(g->program->library);
    if (!strncmp(p.file, g->program->library, n) && p.file[n] == '/') return NULL;
    Text path = p.file;
    while (!strncmp(path, "./", 2)) path += 2;
    Text name = fmt("%s(%d,%d)", path, p.line, p.column);
    return string(g, quoted(name, name + strlen(name)));
}

static Value checked(Frame *f, Node *x, Text expression) {
    Text site = location(f->g, x);
    if (!site) return temp(f, expression);
    Text name = slot(f->slots++);
    writef(&f->code, "%s=%s;\nif(!%s){i_trace(%s);goto failed;}\n", name, expression, name, site);
    return stored(name);
}

static Text label(Generator *g, Text key) { return string(g, fmt("\"%s\"", key)); }

static Text literal(Generator *g, Node *x) {
    if (x->token.kind == STRING) return string(g, x->name);
    if (x->token.kind == FLOAT) {
        // Use the exact binary64 value checked by i. Decimal source can
        // round to zero or describe the same bits in several ways.
        Text bits = fmt("%a", strtod(x->name, NULL));
        int i = index_of(g->floats, bits);
        if (i < 0) {
            i = g->floats.len;
            push(g->floats, bits);
            writef(&g->declarations, "static const Float float%d={{-1,I_FLOAT,0,0},%s};\n", i, bits);
        }
        return fmt("((I)&float%d)", i);
    }
    int64_t n = strtoll(x->name, NULL, 10);
    if (n >= -(1ll << 62) && n < (1ll << 62)) return fmt("I_SMALL(INT64_C(%s))", x->name);
    int i = index_of(g->integers, x->name);
    if (i < 0) {
        i = g->integers.len;
        push(g->integers, x->name);
        Text bits = n == INT64_MIN ? "INT64_MIN" : fmt("INT64_C(%s)", x->name);
        writef(&g->declarations, "static const Integer integer%d={{-1,I_INTEGER,0,0},%s};\n", i, bits);
    }
    return fmt("((I)&integer%d)", i);
}

// Sort compiled keys in the same order as the runtime's lookup for
// a set built by a spread or by C. The usual path is a direct address.
static int shape_order(const void *x, const void *y) {
    const StaticShape *a = x, *b = y;
    if (a->id != b->id) return a->id - b->id;
    KeyLayout l = a->layout, r = b->layout;
    if (l.positions != r.positions) return l.positions - r.positions;
    if (l.labels != r.labels) return l.labels - r.labels;
    for (int i = l.positions; i < l.positions + l.labels; i++) {
        int n = strcmp(l.fields.items[i]->label, r.fields.items[i]->label);
        if (n) return n;
    }
    return 0;
}

static Text shape_reference(Generator *g, Node *constructor, KeyLayout l, bool empty_value) {
    int id = constructor ? constructor->constructor : 0;
    int count = l.positions + l.labels;
    if (!count && id <= 2) {
        if (empty_value) return id == 0 ? "i_unit" : id == 1 ? "i_true" : "i_false";
        return id == 0 ? "(&i_unit_shape)" : id == 1 ? "(&i_true_shape)" : "(&i_false_shape)";
    }
    Text reference = empty_value ? "((I)&empty%d)" : "(&shape%d)";
    StaticShape item = {id, g->shapes.len, l, constructor ? constructor->name : ""};
    each (i, g->shapes)
        if (!shape_order(&item, &g->shapes.items[i])) return fmt(reference, i);
    int index = item.index;
    push(g->shapes, item);
    writef(&g->declarations, "static const Shape shape%d;\n", index);
    if (!count) writef(&g->declarations, "static const Set empty%d={{-1,I_SET,0,0},&shape%d};\n", index, index);
    return fmt(reference, index);
}

static Text shape(Generator *g, Node *constructor, KeyLayout l) { return shape_reference(g, constructor, l, false); }

// A to_source function can itself use this shape. Define the table
// after the declarations of every function value it can refer to.
static void define_shape(Generator *g, StaticShape item) {
    KeyLayout l = item.layout;
    int count = l.positions + l.labels;
    Buffer fields = {0};
    if (!count) writef(&fields, ",.empty=(I)&empty%d", item.index);
    Node *source = g->sources[item.id];
    if (source) writef(&fields, ",.source=%s", global(g, source).code);
    if (l.labels) {
        writef(&fields, ",.labels=(const I[]){");
        for (int i = l.positions; i < count; i++) {
            Text name = l.fields.items[i]->label;
            if (index_of(g->labels, name) < 0) push(g->labels, name);
            writef(&fields, "%s,", label(g, name));
        }
        writef(&fields, "}");
    }
    writef(&g->declarations, "static const Shape shape%d={.constructor=%d,.positions=%d,.count=%d,.name=\"%s\"%s};\n",
           item.index, item.id, l.positions, count, item.name, fields.data ? fields.data : "");
}

static int label_order(const void *x, const void *y) { return strcmp(*(Text *) x, *(Text *) y); }

static void tables(Generator *g) {
    each (i, g->shapes) define_shape(g, g->shapes.items[i]);
    if (g->labels.len > 1) qsort(g->labels.items, g->labels.len, sizeof(Text), label_order);
    if (g->shapes.len > 1) qsort(g->shapes.items, g->shapes.len, sizeof(StaticShape), shape_order);
    Buffer *out = &g->declarations;
    writef(out, "const int i_label_count=%d;\nconst I i_labels[]={", g->labels.len);
    each (i, g->labels) writef(out, "%s,", label(g, g->labels.items[i]));
    writef(out, "0};\nconst int i_shape_count=%d;\nconst Shape *const i_shapes[]={", g->shapes.len);
    each (i, g->shapes) writef(out, "&shape%d,", g->shapes.items[i].index);
    writef(out, "NULL};\n");
    writef(out, "static const I tail_sites[]={0");
    each (i, g->tail_sites) writef(out, ",%s", g->tail_sites.items[i]);
    writef(out, "};\nstatic void trace_tail(Sites sites){\n"
                "if(sites){i_trace(tail_sites[(uint32_t)sites]);i_trace(tail_sites[sites>>32]);}}\n");
}

static Text plan(Generator *g, Node *constructor, KeyLayout l, Names names) {
    Text id = fresh(g, "plan");
    Text target = shape(g, constructor, l);
    Buffer fields = {0};
    if (l.positions && names.len) {
        writef(&fields, ",.names=(const I[]){");
        for (int i = 0; i < l.positions; i++)
            writef(&fields, "%s,", i < names.len && names.items[i] ? label(g, names.items[i]) : "0");
        writef(&fields, "}");
    }
    if (l.positions + l.labels) {
        writef(&fields, ",.optional=(const bool[]){");
        for (int i = 0; i < l.positions + l.labels; i++) writef(&fields, "%d,", l.fields.items[i]->fallback != NULL);
        writef(&fields, "}");
    }
    writef(&g->declarations, "static Plan %s={.shape=%s,.further=%d%s};\n", id, target, l.rest,
           fields.data ? fields.data : "");
    return id;
}

// Type tests borrow their argument. A declaration before the body closes a recursive alias.
static Text test(Generator *g, Node *t) {
    if (!t) return "i_any";
    if (t->predicate) return fmt("test%d", t->predicate);
    // The expansion of a recursive alias can contain fresh nodes for
    // the same instantiation. Give these one forward declaration.
    if (t->form == NAMED) {
        each (i, g->predicates) {
            Node *other = g->predicates.items[i];
            if (equal_type(t, other)) return fmt("test%d", other->predicate);
        }
        push(g->predicates, t);
    }
    t->predicate = ++g->serial;
    Text id = fmt("test%d", t->predicate);
    writef(&g->declarations, "static bool %s(I);\n", id);
    Buffer code = {0};
    Text expr = NULL;
    switch (t->form) {
    case LITERAL:
        expr = fmt("i_matches(x,%s)", literal(g, t));
        break;
    case ARROW:
        expr = "i_is(x,I_FUNCTION)";
        break;
    case CHOICE:
    case BOTH:
    case EXCEPT: {
        Text left = test(g, part(t, 0)), right = test(g, part(t, 1));
        expr = fmt("%s(x)%s%s(x)", left, t->form == CHOICE ? "||" : t->form == BOTH ? "&&" : "&&!", right);
        break;
    }
    case KEYS: {
        KeyLayout l = key_layout(t);
        Text place = plan(g, NULL, l, (Names) {0});
        writef(&code, "I fields[%d]={0};\nif(!i_take(&%s,x,fields))return false;\nbool ok=true", l.fields.len + 1,
               place);
        each (i, l.fields) {
            Node *field = l.fields.items[i];
            Text check = test(g, field);
            if (field->rest == SINGLE)
                writef(&code, "&&%s(fields[%d])", check, i);
            else
                writef(&code, "&&i_every(fields[%d],%s)", i, check);
        }
        writef(&code, ";\ni_clear(fields,%d);\n", l.fields.len);
        expr = "ok";
        break;
    }
    case NAMED:
        if (same(t->name, "Int"))
            expr = "i_is_small(x)||i_is(x,I_INTEGER)";
        else if (same(t->name, "Float"))
            expr = "i_is(x,I_FLOAT)";
        else if (same(t->name, "String"))
            expr = "i_is(x,I_STRING)";
        else if (same(t->name, "Handle"))
            expr = "i_is(x,I_HOST)";
        else if (same(t->name, "Bytes"))
            expr = "i_is(x,I_BYTES)";
        else if (same(t->name, "Array"))
            expr = fmt("i_is(x,I_ARRAY)&&i_every(x,%s)", test(g, t->arguments.items[0]));
        else if (same(t->name, "Data"))
            expr = "i_is_data(x)";
        else if (same(t->name, "Never"))
            expr = "false";
        else if (!t->binding)
            expr = "true";
        else if (t->binding->constructor) {
            Node *def = part(t->binding, 0);
            KeyLayout l = key_layout(def);
            expr = fmt("i_has(x,%s)", shape(g, t->binding, l));
            // A constructor guarantees every fixed field. Only fields
            // involving a parameter can narrow an instance, including
            // parameters inside arrays and other nominal types.
            if (t->arguments.len) {
                KeyLayout given = key_layout(structure(t));
                each (i, l.fields)
                    if (mentions(l.fields.items[i], def->parameters) ||
                        mentions(l.fields.items[i], t->binding->parameters))
                        expr = fmt("%s&&%s(I_FIELD(x,%d))", expr, test(g, given.fields.items[i]), i);
            }
        } else
            expr = fmt("%s(x)", test(g, expand(t)));
        break;
    default:
        error(at(t), "4.8", "This type cannot be tested at run time.");
    }
    writef(&g->bodies, "static bool %s(I x){\n%sreturn %s;\n}\n", id, code.data ? code.data : "", expr);
    return id;
}

// If every branch accepts the same fixed keys, callers can place the
// arguments at compile time. Keep the set entry for calls through a value,
// including spreads whose keys are only known when the program runs.
typedef struct Target {
    Text id, any, name;
    Names names;
    Node *keys, *binding;
    bool packed;
    KeyLayout layout;
} Target;

static Target *target_of(Generator *g, Node *fn) {
    if (fn->target) return fn->target;
    Target *t = fn->target = alloc(sizeof(Target));
    t->binding = fn->binding;
    t->name = fn->binding ? fn->binding->name : fn->form == DEFINE ? fn->name : "lambda";
    Text name = t->name;
    size_t length = strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_");
    t->id = t->any = fmt("fn%d_%s", ++g->serial, length == strlen(name) ? name : "generated");
    Node *keys = fn->form == FUNCTION  ? part(part(fn, 0), 0)
                 : fn->form == FOREIGN ? part(fn->binding->annotation, 0)
                                       : part(fn, 0);
    t->names = position_names(fn->form == FUNCTION ? fn : keys);
    t->layout = key_layout(keys);
    if (!t->layout.rest && t->layout.fields.len <= 4) {
        t->keys = keys;
        if (fn->form == FUNCTION)
            for (int i = 1; i < fn->parts.len; i++)
                if (!same_keys(t->layout, key_layout(part(part(fn, i), 0)))) {
                    t->keys = NULL;
                    break;
                }
        if (t->keys) t->any = fmt("%s_any", t->id);
    }
    writef(&g->declarations, "static Entry %s;\n", t->id);
    return t;
}

static void begin(Buffer *out, Text id) {
    writef(out, "static I %s(I self,I a0,I a1,I a2,I a3,Services *s,Sites sites){\n", id);
}

static bool called_only(Target *t) { return t->binding && t->binding->global && !t->binding->addressed; }

static void entry(Generator *g, Target *t, int captures) {
    KeyLayout l = t->layout;
    if (t->keys && (t->packed || !called_only(t))) {
        Text place = plan(g, NULL, l, t->names);
        writef(&g->declarations, "static Entry %s;\n", t->any);
        begin(&g->bodies, t->any);
        writef(
            &g->bodies,
            "I v[4]={0};\n"
            "if(!i_take(&%s,a0,v)){i_drop(self);i_drop(a0);i_drop_services(s);return i_panic(\"Invalid arguments to %s.\");}\n"
            "i_drop(a0);\nI_TAIL %s(self,v[0],v[1],v[2],v[3],s,sites);\n}\n",
            place, t->name, t->id);
    }
    if (called_only(t)) {
        begin(&g->bodies, t->id);
        return;
    }
    // Callbacks from C can use the direct entry for positional arguments.
    bool positional = t->keys && !l.labels;
    writef(&g->declarations, "static const Code %s_code={%s,%s,%d,%d,\"%s\"};\n", t->id, positional ? t->id : "NULL",
           t->any, positional ? l.positions : -1, captures, t->name);
    if (!captures)
        writef(&g->declarations, "static const Function %s_value={{-1,I_FUNCTION,0,0},&%s_code};\n", t->id, t->id);
    begin(&g->bodies, t->id);
}

static Text function_value(Target *t, int captures) {
    if (called_only(t)) return NULL;
    return captures ? fmt("i_function(&%s_code)", t->id) : fmt("((I)&%s_value)", t->id);
}

// How C writes a plain value of a type. The modules that this compiler reads write Int, Float and Bool as they are.
static Text plain(Node *type) {
    return atom(type, "Int")                                 ? "int"
           : atom(type, "Float")                             ? "float"
           : type->form == NAMED && same(type->name, "Bool") ? "bool"
                                                             : NULL;
}

static Text c_type(Node *type) {
    Text name = plain(type);
    return !name ? "I" : *name == 'i' ? "int64_t" : *name == 'f' ? "double" : "bool";
}

static Text foreign(Generator *g, Node *target, Node *value) {
    // These entry points pull in the system resolver through tcp.c.
    if (same(value->name, "i_p_http_client") || same(value->name, "i_p_http_request") ||
        same(value->name, "i_p_http_dial") || same(value->name, "i_p_http_wrap") ||
        same(value->name, "i_p_http_serve") || same(value->name, "i_p_http_wait"))
        g->program->resolver = true;
    Target *t = target_of(g, value);
    KeyLayout l = t->layout;
    entry(g, t, 0);
    Buffer args = {0};
    Buffer prototype = {0};
    bool direct = same(value->label, "plain");
    Node *type = target->annotation, *result = part(type, 1);
    writef(&prototype, "extern %s %s(%s", direct ? c_type(result) : "I", value->name,
           direct && !l.fields.len ? "void" : "");
    each (i, l.fields) {
        Text arg = fmt(t->keys ? "a%d" : "v[%d]", i);
        if (direct) {
            Node *key = part(part(type, 0), i);
            Node *of = key->annotation ? key->annotation : key;
            writef(&prototype, "%s%s", i ? "," : "", c_type(of));
            writef(&args, plain(of) ? "%si_to_%s(%s)" : "%s%.0s%s", i ? "," : "", plain(of) ? plain(of) : "", arg);
        } else {
            writef(&prototype, "I,");
            writef(&args, "%s,", arg);
        }
    }
    writef(&prototype, direct ? ");\n" : "Services *);\n");
    writef(&g->declarations, "%s", prototype.data);
    Program *p = g->program;
    each (i, target->module->libraries) {
        Text name = target->module->libraries.items[i];
        if (index_of(p->libraries, name) < 0) push(p->libraries, name);
    }
    Text file = target->module->file;
    if (ends(file, ".i")) {
        Text companion = fmt("%sc", copy(file, strlen(file) - 1));
        if (exists(companion)) {
            if (index_of(p->companions, companion) < 0) push(p->companions, companion);
            writef(&p->prototypes, "%s", prototype.data);
        }
    }
    writef(&g->bodies, "i_drop(self);\n");
    if (!t->keys) {
        Text place = plan(g, NULL, l, t->names);
        writef(&g->bodies,
               "I v[%d]={0};\n"
               "if(!i_take(&%s,a0,v)){i_drop(a0);i_drop_services(s);return i_panic(\"Invalid arguments to %s.\");}\n"
               "i_drop(a0);\n",
               l.fields.len + 1, place, target->name);
    }
    Text given = args.data ? args.data : "";
    if (direct && plain(result))
        writef(&g->bodies,
               "const int *why=i_steady();\nI result=i_%s(%s(%s));\nif(i_fails(why))i_abandoned(i_move(&result));\n",
               plain(result), value->name, given);
    else
        writef(&g->bodies, direct ? "I result=%s(%s);\nif(result)i_keep(result);\n" : "I result=%s(%ss);\n",
               value->name, given);
    if (direct)
        each (i, l.fields) writef(&g->bodies, t->keys ? "i_drop(a%d);\n" : "i_drop(v[%d]);\n", i);
    writef(&g->bodies, "i_drop_services(s);\n"
                       "if(!result){if(i_leaving.why==I_STAYS)i_panic(\"A C function returned no value.\");\n"
                       "trace_tail(sites);}\nreturn result;\n}\n");
    return function_value(t, 0);
}

static Text constructor(Generator *g, Node *def) {
    Target *t = target_of(g, def);
    KeyLayout l = t->layout;
    entry(g, t, 0);
    writef(&g->bodies, "i_drop(self);i_drop_services(s);\n");
    if (!t->keys)
        writef(&g->bodies, "if(!i_has(a0,%s)){i_drop(a0);return i_panic(\"Invalid keys for %s.\");}\n",
               shape(g, NULL, l), def->name);
    writef(&g->bodies, "I result=i_set(%s);\n", shape(g, def, l));
    if (t->keys) {
        each (i, l.fields) writef(&g->bodies, "I_FIELD(result,%d)=a%d;\n", i, i);
    } else {
        each (i, l.fields) writef(&g->bodies, "I_FIELD(result,%d)=i_keep(I_FIELD(a0,%d));\n", i, i);
        writef(&g->bodies, "i_drop(a0);\n");
    }
    writef(&g->bodies, "return result;\n}\n");
    return function_value(t, 0);
}

static Value expression(Frame *f, Node *x, bool tail);
static void match(Frame *f, Node *pat, Value subject, Text miss, Names names, bool certain);

// Positional fields always come first. Labels have a fixed offset if all
// alternatives have the same number of positions and smaller labels.
static int known_offset(Node *type, Text label) {
    Node *t = structure(type);
    if (!t) return -1;
    if (t->form == EXCEPT) return known_offset(part(t, 0), label);
    if (t->form == CHOICE || t->form == BOTH) {
        int a = known_offset(part(t, 0), label), b = known_offset(part(t, 1), label);
        if (t->form == BOTH && (a < 0 || b < 0)) return a < 0 ? b : a;
        return a == b ? a : -1;
    }
    if (t->form != KEYS) return -1;
    int offset = 0;
    bool found = false;
    each (i, t->parts) {
        Node *item = part(t, i);
        if (item->rest != SINGLE || item->fallback) return -1;
        if (!item->label || strcmp(item->label, label) < 0)
            offset++;
        else if (same(item->label, label))
            found = true;
    }
    return found ? offset : -1;
}

static int service(Generator *g, Node *binding) {
    each (i, g->services)
        if (g->services.items[i] == binding) return i;
    push(g->services, binding);
    return g->services.len - 1;
}

// The process grants #Foreign. Providers copy the initial table on
// their first write, just as they copy a table shared with another task.
static void initial_services(Generator *g) {
    Node *permission = lookup(&g->program->foundation->scope, "#Foreign");
    int slot = service(g, permission);
    Text value = shape_reference(g, permission, (KeyLayout) {0}, true);
    Buffer *out = &g->declarations;
    writef(out, "static const Services initial={{-1,I_ARRAY,0,0},I_SERVICES,I_SERVICES,{");
    each (i, g->services) writef(out, "%s,", i == slot ? value : "i_unit");
    writef(out, "}};\n");
}

static bool positional_services(Node *given) {
    if (given->form != KEYS) return false;
    each (i, given->parts)
        if (part(given, i)->rest != SINGLE) return false;
    return true;
}

static Value provide(Frame *f, Node *x, bool tail) {
    Node *given = part(x, 1), *type = expand(given->inferred);
    if (!type || type->form != KEYS) error(at(given), "4.14", "Expected a fixed set of services.");
    Names values = {0};
    if (positional_services(given)) {
        bool any = false;
        each (i, given->parts) {
            Node *item = part(given, i);
            if (!item->reachable) {
                push(values, NULL);
                continue;
            }
            any = true;
            Value value = expression(f, item, false);
            push(values, move(value));
        }
        if (!any) return expression(f, part(x, 0), tail);
    } else {
        Value set = expression(f, given, false);
        each (i, type->parts) push(values, fmt("i_keep(I_FIELD(%s,%d))", set.code, i));
    }
    if (!type->parts.len) return expression(f, part(x, 0), tail);
    // Store the old table among the owned values so that every exit,
    // including failure and cancellation, releases it exactly once.
    Text before = NULL;
    if (!tail) {
        before = slot(f->slots++);
        writef(&f->code, "%s=(I)i_keep_services(s);\n", before);
    }
    writef(&f->code, "s=i_writable(s,I_SERVICES);\n");
    each (i, type->parts) {
        if (!values.items[i]) continue;
        Node *v = expand(part(type, i));
        if (!v->binding || !v->binding->constructor) error(at(given), "4.14", "Expected a constructed service.");
        writef(&f->code, "i_supply(s,%d,%s);\n", service(f->g, v->binding), values.items[i]);
    }
    Value result = expression(f, part(x, 0), tail);
    if (!tail) writef(&f->code, "i_drop_services(s);s=(Services*)%s;\n", move(stored(before)));
    return result;
}

// Look at all patterns before evaluating any default [4.16].
static void fields(Frame *f, Node *pat, KeyLayout l, int start, Text miss, bool certain) {
    each (i, pat->parts) {
        Node *item = part(pat, i);
        if (item->rest != OTHERS)
            match(f, item, stored(slot(start + field_offset(l, item))), miss, position_names(item), certain);
    }
    // Load services only for a matching branch. A different overload
    // may be callable without providing these services.
    if (f->branch && pat == part(f->branch, 0)) {
        Node *branch = f->branch;
        Generator *g = f->g;
        if (pat->inferred) {
            int pos = 0;
            each (i, pat->parts) {
                Node *item = part(pat, i);
                if (item->rest != SINGLE) continue;
                Node *type = key(pat->inferred, pos, item->label);
                if (!item->label) ++pos;
                if (!type) continue;
                Text value = slot(start + field_offset(l, item));
                writef(&f->code, "if(%s&&!%s(%s))goto %s;\n", value, test(g, type), value, miss);
            }
        }
        each (j, branch->needs) {
            Node *need = branch->needs.items[j], *type = expand(need->annotation);
            if (need->name[0] == '_') continue;
            if (!type->binding || !type->binding->constructor)
                error(at(need), "4.6", "Expected a service constructor.");
            Value value =
                temp(f, fmt("i_required(s,%d,%d)", service(g, type->binding), type->binding->constructor == 6));
            bind(f, need, value);
        }
    }
    each (i, pat->parts) {
        Node *item = part(pat, i);
        if (!item->fallback) continue;
        Text target = slot(start + field_offset(l, item));
        writef(&f->code, "if(!%s){\n", target);
        Value fallback = expression(f, item->fallback, false);
        writef(&f->code, "%s=%s;\n}\n", target, move(fallback));
        if (item->global) bind(f, item, stored(target));
    }
}

static void match(Frame *f, Node *pat, Value subject, Text miss, Names names, bool certain) {
    Text value = subject.code;
    Generator *g = f->g;
    Buffer *out = &f->code;
    if (pat->rest == OTHERS) return;
    if (pat->form == LITERAL) {
        if (!certain) writef(out, "if(!i_matches(%s,%s))goto %s;\n", value, literal(g, pat), miss);
    } else if (pat->form == VAR) {
        if (pat->annotation && !certain) {
            Text check = test(g, pat->annotation);
            writef(out, "if(%s&&!", value);
            if (pat->rest == SINGLE)
                writef(out, "%s(%s)", check, value);
            else
                writef(out, "i_every(%s,%s)", value, check);
            writef(out, ")goto %s;\n", miss);
        }
        if (pat->name[0] != '_' && !(pat->global && pat->fallback)) bind(f, pat, subject);
    } else if (pat->form == KEYS) {
        KeyLayout l = key_layout(pat);
        int start = f->slots;
        f->slots += l.fields.len;
        if (pat->binding) {
            Node *given = part(pat->binding, 0);
            KeyLayout known = key_layout(given);
            int *dest = destinations(pat, names, given);
            if (!certain) writef(out, "if(!i_has(%s,%s))goto %s;\n", value, shape(g, pat->binding, known), miss);
            each (i, given->parts) {
                if (dest[i] < 0) continue;
                int field = field_offset(l, part(pat, dest[i]));
                writef(out, "v[%d]=i_keep(I_FIELD(%s,%d));\n", start + field, value,
                       field_offset(known, part(given, i)));
            }
        } else {
            Text place = plan(g, NULL, l, names);
            writef(out, "if(!i_take(&%s,%s,v+%d))goto %s;\n", place, value, start, miss);
        }
        fields(f, pat, l, start, miss, certain);
    } else
        error(at(pat), "4.8", "Unsupported pattern.");
}

// A local function is built by lookup_value at its first use. If its only
// user is a discarded provider, its dependencies are unreachable too.
static bool local_function(Node *s) {
    return s->form == BIND && part(s, 1)->form == FUNCTION && part(s, 0)->form == VAR && !part(s, 0)->global;
}

static void statement(Frame *f, Node *s) {
    if (s->form == DEFINE) return;
    bool binding = s->form == BIND;
    if (binding) {
        if (s->point) writef(&f->code, "i_coverage[%d].hit=true;\n", s->point - 1);
        if (local_function(s)) return;
    }
    Value value = expression(f, binding ? part(s, 1) : s, false);
    // Even a pattern that ignores every field can mention a constant.
    if (value.constant) writef(&f->code, "(void)%s;\n", value.code);
    if (binding) match(f, part(s, 0), value, "invalid", position_names(part(s, 0)), true);
}

static Value closure(Frame *outer, Node *fn, bool top_level) {
    Generator *g = outer->g;
    Frame f = {.g = g, .outer = outer, .function = fn};
    Target *t = target_of(g, fn);
    int arguments = t->keys ? t->layout.fields.len : 1;
    // Arguments live across branches. A miss drops only the temporaries
    // of the branch that failed. The next branch reuses those slots.
    int slots = arguments;
    each (i, fn->parts) {
        f.slots = arguments;
        Node *branch = part(fn, i), *keys = part(branch, 0);
        Text miss = fresh(g, "next");
        f.branch = branch;
        bool certain = (fn->parts.len == 1 && !keys->guard) || (i == fn->parts.len - 1 && keys->exhaustive);
        if (t->keys)
            fields(&f, keys, key_layout(keys), 0, miss, certain);
        else
            match(&f, keys, stored(slot(0)), miss, t->names, certain);
        if (keys->guard) {
            Value guard = expression(&f, keys->guard, false);
            writef(&f.code, "if(%s!=i_true)goto %s;\n", guard.code, miss);
        }
        expression(&f, part(branch, 1), true);
        writef(&f.code, "%s:;\n", miss);
        if (i + 1 < fn->parts.len && f.slots > arguments)
            writef(&f.code, "i_clear(v+%d,%d);memset(v+%d,0,sizeof(I)*%d);\n", arguments, f.slots - arguments,
                   arguments, f.slots - arguments);
        if (f.slots > slots) slots = f.slots;
    }
    entry(g, t, f.captures.len);
    writef(&g->bodies, "I v[%d]={", slots + 1);
    for (int i = 0; i < arguments; i++) writef(&g->bodies, "a%d,", i);
    writef(&g->bodies,
           "0},result=0;\n"
           "if(I_UNLIKELY(i_asked)&&!i_answer())goto failed;\n%s"
           "invalid:i_panic(\"No matching pattern in %s.\");\n"
           "failed:;\ni_clear(v,%d);i_drop(self);\n"
           "if(!result)trace_tail(sites);\n"
           "i_drop_services(s);return result;\n}\n",
           f.code.data, t->name, slots);
    if (top_level) {
        if (f.captures.len) fatal("A top-level function has local captures.");
        return (Value) {0};
    }
    Text fn_value = function_value(t, f.captures.len);
    if (!f.captures.len) return fixed(fn_value);
    Value result = temp(outer, fn_value);
    each (i, f.captures) writef(&outer->code, "I_CAPTURED(%s,%d)=i_keep(%s);\n", result.code, i, f.captures.items[i]);
    return result;
}

// A spread with a closed row only changes where the arguments
// come from. Keep one origin per surviving key. Later labels replace
// earlier ones, but even an overwritten expression is evaluated.
typedef struct {
    int argument, field;
} Origin;

typedef struct {
    Node *keys;
    VECTOR(Origin) origins;
} Arguments;

static void insert(Arguments *args, Node *field, int argument, int offset) {
    Origin origin = {argument, offset};
    if (field->label)
        each (i, args->keys->parts)
            if (same(part(args->keys, i)->label, field->label)) {
                args->origins.items[i] = origin;
                return;
            }
    // Two spreads can have the same source type. Positions in the
    // result must have distinct identities for field_offset.
    push(args->keys->parts, offset < 0 ? field : copy_node(field));
    push(args->origins, origin);
}

static Arguments flatten(Node *keys) {
    Arguments args = {0}, original = {.keys = keys};
    bool spread = false;
    each (i, keys->parts)
        if (part(keys, i)->rest != SINGLE) spread = true;
    if (!spread) return original;
    args.keys = node(KEYS, keys->token, NULL);
    each (i, keys->parts) {
        Node *item = part(keys, i);
        if (item->rest == SINGLE) {
            insert(&args, item, i, -1);
            continue;
        }
        Node *row = fixed_keys(item->inferred);
        if (!row) return original;
        KeyLayout layout = key_layout(row);
        each (k, layout.fields) insert(&args, layout.fields.items[k], i, k);
    }
    return args;
}

static Values evaluate_items(Frame *f, Node *keys, Arguments args) {
    Values values = {0}, result = {0};
    each (i, keys->parts) {
        Value value = expression(f, part(keys, i), false);
        push(values, value);
    }
    if (args.keys == keys) return values;
    each (i, args.origins) {
        Origin origin = args.origins.items[i];
        Value value = values.items[origin.argument];
        if (origin.field < 0)
            values.items[origin.argument] = (Value) {0};
        else if (value.constant)
            value = fixed(fmt("I_FIELD(%s,%d)", value.code, origin.field));
        else
            value = temp(f, fmt("i_keep(I_FIELD(%s,%d))", value.code, origin.field));
        push(result, value);
    }
    each (i, values)
        if (values.items[i].code) writef(&f->code, "i_drop(%s);\n", move(values.items[i]));
    return result;
}

// Forwarding an entire set of arguments preserves its shape, even
// when the exact labels or the number of positions are unknown.
static bool same_constructor(Node *type, Node *constructor) {
    Node *t = expand(type);
    if (!t) return false;
    if (t->form == EXCEPT) return same_constructor(part(t, 0), constructor);
    if (t->form == CHOICE)
        return same_constructor(part(t, 0), constructor) && same_constructor(part(t, 1), constructor);
    if (t->form == BOTH) return same_constructor(part(t, 0), constructor) || same_constructor(part(t, 1), constructor);
    if (t->form == KEYS) return t->binding == constructor;
    return constructor && t->form == NAMED && t->binding == constructor;
}

// A literal tree can be emitted once. A tree containing a binding or
// closure still needs its environment, but constructing it cannot fail or
// have an effect. Everything else must be evaluated in source order [5.2].
typedef enum { EVALUATE, CONSTRUCT, CONSTANT } ValueKind;

// Expansions can wrap a function name in a block. A block around one
// expression contributes no statements of its own. Keep coverage points.
static Node *callee(Node *call) {
    Node *fn = part(call, 0);
    while (fn->form == BLOCK && fn->parts.len == 1 && !fn->point && !part(fn, 0)->point) fn = part(fn, 0);
    return fn;
}

// A function in a literal at module scope has no enclosing local bindings.
static Node *fixed_function(Node *x) {
    if (x->form == FUNCTION) return x;
    if (x->form != VAR && x->form != GET) return NULL;
    Node *def = x->binding;
    if (!def || !def->global) return NULL;
    if (def->constructor) return def;
    Node *v = def->value;
    return v && (v->form == FUNCTION || v->form == FOREIGN) ? v : NULL;
}

static ValueKind value_kind(Node *x, bool top_level) {
    if (x->point) return EVALUATE;
    if (x->form == LITERAL || (top_level && fixed_function(x))) return CONSTANT;
    if (x->form == FUNCTION || ((x->form == GET || x->form == VAR) && x->binding)) return CONSTRUCT;
    if (x->form == CALL) {
        Node *fn = callee(x);
        if ((fn->form != VAR && fn->form != GET) || !fn->binding || !fn->binding->constructor) return EVALUATE;
        x = part(x, 1);
    }
    if (x->form != KEYS) return EVALUATE;
    ValueKind result = CONSTANT;
    each (i, x->parts) {
        Node *item = part(x, i);
        if (item->rest != SINGLE) return EVALUATE;
        ValueKind kind = value_kind(item, top_level);
        if (kind == EVALUATE) return EVALUATE;
        if (kind == CONSTRUCT) result = CONSTRUCT;
    }
    return result;
}

// Look through one call of a top-level factory. A guard, a parameter
// (even one with a default), or another statement can change the outcome.
static Node *factory(Node *x) {
    if (x->form != CALL || part(x, 1)->parts.len) return NULL;
    Node *fn = callee(x);
    if ((fn->form != VAR && fn->form != GET) || !fn->binding || !fn->binding->global) return NULL;
    Node *value = fn->binding->value;
    if (!value || value->form != FUNCTION || value->parts.len != 1) return NULL;
    Node *branch = part(value, 0), *keys = part(branch, 0), *body = part(branch, 1);
    return !keys->guard && !keys->parts.len && body->form == BLOCK && body->parts.len == 1 ? part(body, 0) : NULL;
}

static Node *constant_call(Generator *g, Node *x) {
    if (!g->demand) return NULL;
    Node *body = factory(x);
    return body && value_kind(body, false) == CONSTANT ? body : NULL;
}

static bool construction(Node *x) {
    Node *body = factory(x);
    return value_kind(body ? body : x, false) != EVALUATE;
}

static Text constant_set(Generator *g, Node *keys, Node *constructor);

static Text constant_value(Generator *g, Node *x) {
    if (x->form == LITERAL) return literal(g, x);
    Node *fn = fixed_function(x);
    if (fn) {
        // Emit the body after the addresses of later globals are known.
        if (fn == x) push(g->static_functions, fn);
        return function_value(target_of(g, fn), 0);
    }
    if (x->form == CALL) return constant_set(g, part(x, 1), callee(x)->binding);
    return constant_set(g, x, NULL);
}

static Text constant_set(Generator *g, Node *keys, Node *constructor) {
    KeyLayout layout = key_layout(keys);
    if (!keys->parts.len) return shape_reference(g, constructor, layout, true);
    Buffer fields = {0};
    writef(&fields, "%s,{", shape(g, constructor, layout));
    each (i, layout.fields) writef(&fields, "%s,", constant_value(g, layout.fields.items[i]));
    writef(&fields, "}");
    int index = index_of(g->sets, fields.data);
    if (index < 0) {
        index = g->sets.len;
        push(g->sets, fields.data);
        writef(&g->constants, "static const Set set%d={{-1,I_SET,0,0},%s};\n", index, fields.data);
    }
    return fmt("((I)&set%d)", index);
}

static Value make_set(Frame *f, Node *keys, Node *constructor) {
    if (value_kind(keys, false) == CONSTANT) return fixed(constant_set(f->g, keys, constructor));
    if (keys->parts.len == 1 && part(keys, 0)->rest != SINGLE && same_constructor(part(keys, 0)->inferred, constructor))
        return expression(f, part(keys, 0), false);
    Generator *g = f->g;
    Buffer *out = &f->code;
    Arguments args = flatten(keys);
    Node *x = args.keys;
    KeyLayout l = key_layout(x);
    Values values = evaluate_items(f, keys, args);
    if (!l.rest) {
        Value result = temp(f, fmt("i_set(%s)", shape(g, constructor, l)));
        each (i, x->parts)
            writef(out, "I_FIELD(%s,%d)=%s;\n", result.code, field_offset(l, part(x, i)), move(values.items[i]));
        return result;
    }
    Text builder = fresh(g, "set");
    writef(out, "Building *%s=i_start(%d);\n", builder, constructor ? constructor->constructor : 0);
    each (i, x->parts) {
        Node *item = part(x, i);
        Text value = move(values.items[i]);
        if (item->rest != SINGLE)
            writef(out, "if(!i_add_all(%s,%s)){i_abandon(%s);i_panic(\"Invalid spread.\");goto failed;}\n", builder,
                   value, builder);
        else if (item->label)
            writef(out, "i_add_label(%s,%s,%s);\n", builder, label(g, item->label), value);
        else
            writef(out, "i_add(%s,%s);\n", builder, value);
    }
    return temp(f, fmt("i_finish(%s)", builder));
}

// Arithmetic is monomorphic after checking. Equality still compares
// arbitrary data when either operand's representation is unknown.
static Text operation(Node *x, Value left, Value right) {
    Text op = x->name, a = move(left), b = right.code ? move(right) : NULL;
    if (same(op, "<>")) return fmt("i_p_concat(%s,%s,s)", a, b);
    bool equal = same(op, "==") || same(op, "!=");
    if (equal || *op == '<' || *op == '>') {
        if (x->numeric == INT || x->numeric == FLOAT) {
            Text read = x->numeric == INT ? "i_use_int" : "i_use_float";
            return fmt("i_bool(%s(%s)%s%s(%s))", read, a, op, read, b);
        }
        if (equal) return fmt("i_p_%s(%s,%s,s)", *op == '=' ? "equal" : "not_equal", a, b);
    }
    if (x->numeric == FLOAT) {
        if (!b) return fmt("i_float(-i_use_float(%s))", a);
        if (same(op, "%")) return fmt("i_float(fmod(i_use_float(%s),i_use_float(%s)))", a, b);
        return fmt("i_float(i_use_float(%s)%si_use_float(%s))", a, op, b);
    }
    if (x->numeric != INT) error(at(x), "4.5", "Cannot determine the numeric type of '%s'.", op);
    if (!b) return fmt("i_p_subtract(i_int(0),%s,s)", a);
    Text name = same(op, "+")   ? "add"
                : same(op, "-") ? "subtract"
                : same(op, "*") ? "multiply"
                : same(op, "/") ? "divide"
                                : "remainder";
    return fmt("i_p_%s(%s,%s,s)", name, a, b);
}

static Value conditional(Frame *f, Node *condition, Node *yes, Node *no, bool tail) {
    Value test_value = expression(f, condition, false);
    Text result = tail ? NULL : slot(f->slots++);
    writef(&f->code, "if(%s==i_true){\n", test_value.code);
    Value a = yes ? expression(f, yes, tail) : (Value) {0};
    if (!yes && tail) writef(&f->code, "result=i_true;goto failed;\n");
    if (!tail) writef(&f->code, "%s=%s;\n", result, yes ? move(a) : "i_true");
    writef(&f->code, "}else{\n");
    Value b = no ? expression(f, no, tail) : (Value) {0};
    if (!no && tail) writef(&f->code, "result=i_false;goto failed;\n");
    if (!tail) writef(&f->code, "%s=%s;\n", result, no ? move(b) : "i_false");
    writef(&f->code, "}\n");
    return stored(result);
}

static Node *known_function(Node *fn) {
    // Section 3.11 rules out cycles consisting only of aliases.
    while ((fn->form == VAR || fn->form == GET) && fn->binding && fn->binding->value) fn = fn->binding->value;
    return fn->form == FUNCTION || fn->form == FOREIGN ? fn : NULL;
}

static bool direct_arguments(Target *t, Node *keys, int places[4]) {
    if (!t->keys || keys->parts.len > 4) return false;
    each (i, keys->parts)
        if (part(keys, i)->rest != SINGLE) return false;
    int *dest = destinations(t->keys, t->names, keys);
    bool filled[4] = {0};
    each (i, keys->parts) {
        if (dest[i] < 0 || filled[dest[i]]) return false;
        filled[dest[i]] = true;
        places[i] = field_offset(t->layout, part(t->keys, dest[i]));
    }
    each (i, t->keys->parts)
        if (!filled[i] && !part(t->keys, i)->fallback) return false;
    return true;
}

// Counts the places in a tail call that read a slot, and remembers the last one. Another name can stand for the same slot,
// or for a part of it. A local function that does not exist yet can read anything.
static int reads(Frame *f, Node *x, Text slot, Node **found) {
    if (!x) return 0;
    if (x->form == VAR && x->binding) {
        each (i, f->bindings)
            if (x->binding == f->bindings.items[i]) {
                Text code = f->values.items[i].code;
                if (!code || !strstr(code, slot)) return 0;
                *found = same(code, slot) ? x : NULL;
                return *found ? 1 : 2;
            }
        return x->binding->value && x->binding->value->form == FUNCTION && !x->binding->global ? 2 : 0;
    }
    int count = reads(f, x->guard, slot, found) + reads(f, x->fallback, slot, found);
    each (i, x->parts) count += reads(f, part(x, i), slot, found);
    // A function inside the call captures the value, and can run many times.
    return x->form == FUNCTION && count ? 2 : count;
}

// The only place in a tail call that reads a slot takes the value. An array that a loop builds then stays unshared.
static void take_last(Frame *f, Node *x) {
    each (i, f->bindings) {
        Text code = f->values.items[i].code;
        Node *found = NULL;
        if (code && !strncmp(code, "v[", 2) && reads(f, x, code, &found) == 1) found->last = true;
    }
}

static Value call(Frame *f, Node *x, bool tail) {
    if (tail) take_last(f, x);
    Node *value = constant_call(f->g, x);
    if (value) return expression(f, value, false);
    Node *function = callee(x), *keys = part(x, 1);
    Node *target = function->binding;
    if ((function->form == VAR || function->form == GET) && target && target->constructor)
        return make_set(f, keys, target);
    Node *known = known_function(function);
    Target *t = known ? target_of(f->g, known) : NULL;
    bool global_call = known && known->binding && known->binding->global && target == known->binding &&
                       (function->form == VAR || function->form == GET);
    Text self = global_call ? "i_unit" : move(expression(f, function, false));
    Arguments args = flatten(keys);
    Node *original = keys;
    keys = args.keys;
    int places[4] = {0};
    bool direct = t && direct_arguments(t, keys, places);
    bool positional = !t && !tail && keys->parts.len <= 4;
    each (i, keys->parts)
        if (part(keys, i)->label || part(keys, i)->rest != SINGLE) positional = false;
    Text values[4] = {"0", "0", "0", "0"};
    if (direct || positional) {
        // Evaluate in source order, move to parameter order afterwards.
        Values items = evaluate_items(f, original, args);
        each (i, keys->parts) values[direct ? places[i] : i] = move(items.items[i]);
    } else
        values[0] = move(expression(f, original, false));
    if (positional) {
        Buffer arguments = {0};
        each (i, keys->parts) writef(&arguments, "%s,", values[i]);
        return checked(
            f, x,
            fmt("i_apply%d(%s,%si_keep_services(s))", keys->parts.len, self, arguments.data ? arguments.data : ""));
    }
    Text id = t ? (direct ? t->id : t->any) : "((Function*)callee)->code->any";
    if (tail) {
        Text site = location(f->g, x);
        if (site) {
            push(f->g->tail_sites, site);
            writef(&f->code, "sites=(sites<<32)|%du;\n", f->g->tail_sites.len);
        }
        writef(&f->code,
               "{I callee=%s,p0=%s,p1=%s,p2=%s,p3=%s;\n"
               "i_clear(v,%d);i_drop(self);\nI_TAIL %s(callee,p0,p1,p2,p3,s,sites);}\n",
               self, values[0], values[1], values[2], values[3], f->slots, id);
        return (Value) {0};
    }
    if (!t) return checked(f, x, fmt("i_call(%s,%s,i_keep_services(s))", self, values[0]));
    return checked(
        f, x, fmt("%s(%s,%s,%s,%s,%s,i_keep_services(s),0)", id, self, values[0], values[1], values[2], values[3]));
}

// Make a local closure before the first statement that mentions it, even
// if the first reference in that statement is in a conditional arm.
static void prepare_functions(Frame *f, Node *block, Node *x) {
    if (!x || !x->reachable) return;
    if (x->form == VAR && x->binding) {
        Node *t = x->binding;
        if (t->owner == f->function && t->value && t->value->form == FUNCTION)
            each (i, block->parts) {
                Node *s = part(block, i);
                if (s->form == BIND && part(s, 0) == t) {
                    lookup_value(f, t);
                    break;
                }
            }
        return;
    }
    prepare_functions(f, block, x->guard);
    prepare_functions(f, block, x->fallback);
    each (i, x->parts) prepare_functions(f, block, part(x, i));
}

static Value expression(Frame *f, Node *x, bool tail) {
    Generator *g = f->g;
    Buffer *out = &f->code;
    Value value = {0};
    if (x->point) writef(out, "i_coverage[%d].hit=true;\n", x->point - 1);
    switch (x->form) {
    case INPUT:
        value = temp(f, "i_compiler_input()");
        break;
    case FROZEN:
        return expression(f, part(x, 0), tail);
    case LITERAL:
        value = fixed(literal(g, x));
        break;
    case VAR:
    case GET:
        if (x->binding) {
            Value bound = lookup_value(f, x->binding);
            if (bound.constant)
                value = bound;
            else {
                Text source = x->binding->forward ? fmt("((Cell*)%s)->value", bound.code) : bound.code;
                value = temp(f, fmt(x->last && !x->binding->forward ? "i_move(&%s)" : "i_keep(%s)", source));
            }
        } else {
            Value from = expression(f, part(x, 0), false);
            int index = x->token.kind == INT ? atoi(x->name) : known_offset(part(x, 0)->inferred, x->name);
            if (index < 0)
                value = temp(f, fmt("i_get(%s,-1,%s)", move(from), label(g, x->name)));
            else if (from.constant)
                value = fixed(fmt("I_FIELD(%s,%d)", from.code, index));
            else
                value = temp(f, fmt("i_field(%s,%d)", move(from), index));
        }
        break;
    case KEYS:
        value = make_set(f, x, NULL);
        break;
    case FUNCTION:
        value = closure(f, x, false);
        break;
    case FOREIGN:
        value = fixed(foreign(g, x->binding, x));
        break;
    case BLOCK:
        each (i, x->parts) {
            Node *item = part(x, i);
            if (item->form != BIND || part(item, 1)->form != FUNCTION) prepare_functions(f, x, item);
            if (i == x->parts.len - 1) return expression(f, item, tail);
            statement(f, item);
        }
        error(at(x), "3.12", "A block must end with an expression.");
    case CALL:
        value = call(f, x, tail);
        break;
    case OP: {
        if (same(x->name, "&&")) return conditional(f, part(x, 0), part(x, 1), NULL, tail);
        if (same(x->name, "||")) return conditional(f, part(x, 0), NULL, part(x, 1), tail);
        Value a = expression(f, part(x, 0), false);
        Value b = x->parts.len == 2 ? expression(f, part(x, 1), false) : (Value) {0};
        value = checked(f, x, operation(x, a, b));
        break;
    }
    case PROVIDE:
        return provide(f, x, tail);
    case MACRO: {
        Node *args = part(x, 0);
        if (same(x->name, "if") && args->parts.len == 3)
            return conditional(f, part(args, 0), part(args, 1), part(args, 2), tail);
        error(at(x), "7.1", "Cannot expand '@%s'.", x->name);
    }
    default:
        error(at(x), "7.2", "Unexpected syntax in the generated program.");
    }
    if (tail && value.code) writef(out, "result=%s;goto failed;\n", move(value));
    return value;
}

// Follow references from entry points. A top-level function used only as
// the target of known calls has no captures and needs no function object.
static void visit(Generator *g, Node *x, bool as_value) {
    if (!x) return;
    if (as_value) x->addressed = true;
    if (x->reachable) return;
    x->reachable = true;
    if (x->constructor) visit(g, g->sources[x->constructor], true);
    if (x->global && x->statement && x->statement->form == BIND && part(x->statement, 0) != x)
        visit(g, x->statement, false);
    if (g->demand && local_function(x)) return;
    // A service can be read by a callback, including one in another
    // service. Visit deferred values on the first reachable read. A cycle
    // of providers without a reader needs no code or service slots.
    if (g->demand && x->form == BRANCH)
        each (i, x->needs) {
            Node *need = x->needs.items[i];
            if (need->name[0] == '_') continue;
            Demand *d = &g->demand[expand(need->annotation)->binding->constructor];
            if (d->read) continue;
            d->read = true;
            each (j, d->providers) visit(g, d->providers.items[j], false);
        }
    if (g->demand && x->form == PROVIDE && positional_services(part(x, 1))) {
        Node *given = part(x, 1), *type = expand(given->inferred);
        given->reachable = true;
        each (i, given->parts) {
            Node *item = part(given, i);
            Demand *d = &g->demand[expand(part(type, i))->binding->constructor];
            if (d->read || !construction(item))
                visit(g, item, false);
            else
                push(d->providers, item);
        }
        visit(g, part(x, 0), false);
        return;
    }
    if (x->form == CALL) {
        Node *constant = constant_call(g, x);
        if (constant) {
            visit(g, constant, false);
            return;
        }
        Node *fn = callee(x), *keys = part(x, 1), *binding = fn->binding;
        if ((fn->form == VAR || fn->form == GET) && binding && binding->global) {
            Node *v = binding->value;
            if (binding->constructor || (v && (v->form == FUNCTION || v->form == FOREIGN))) {
                if (!binding->constructor) {
                    Target *t = target_of(g, v);
                    int places[4];
                    if (t->keys && !direct_arguments(t, flatten(keys).keys, places)) t->packed = true;
                }
                visit(g, binding, false);
                visit(g, keys, false);
                return;
            }
        }
    }
    if (x->form == VAR || x->form == GET) visit(g, x->binding, true);
    visit(g, x->value, false);
    visit(g, x->guard, false);
    visit(g, x->fallback, false);
    each (i, x->parts) visit(g, part(x, i), false);
}

static void source_functions(Generator *g) {
    Program *p = g->program;
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (!m->resolved) continue;
        Node *source = lookup(&m->scope, "to_source");
        if (!source || source->module != m || !source->value) continue;
        Node *fn = source->value;
        each (k, fn->parts) {
            Node *branch = part(fn, k);
            if (branch->form != BRANCH || !part(branch, 0)->parts.len) continue;
            Node *item = part(part(branch, 0), 0);
            Node *def = item->annotation ? item->annotation->binding : item->binding;
            if (def && def->constructor) g->sources[def->constructor] = source;
        }
    }
}

static bool constant_global(Node *x) {
    return x->global && x->value && x->value->form != FUNCTION && !x->statement->point &&
           value_kind(x->value, true) == CONSTANT;
}

static void roots(Generator *g) {
    Program *p = g->program;
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (!m->resolved) continue;
        each (k, m->body->parts) {
            Node *s = part(m->body, k);
            if (s->form != BIND) continue;
            Node *x = part(s, 0), *v = part(s, 1);
            if (constant_global(x)) continue;
            if (x->form != VAR || x->name[0] == '_' ||
                (v->form != FUNCTION && v->form != FOREIGN && strncmp(m->path, "std/", 4)))
                visit(g, s, false);
        }
    }
}

static EntryPoints reachable(Generator *g) {
    Program *p = g->program;
    Module *entry = p->runner ? p->runner : p->main;
    Node *main = entry ? lookup(&entry->scope, "main") : NULL;
    Node *run = lookup(&p->host->scope, p->evaluation ? "expand" : "run");
    if (!main && !p->evaluation) fatal("[5.1] No 'main' function.");
    if (!run) fatal("Missing std/host.run.");
    // A to_source body can itself reach another constructor [5.8].
    // Follow that edge as soon as we find the first constructor.
    g->sources = alloc((p->constructors + 1) * sizeof(Node *));
    source_functions(g);
    visit(g, run, false);
    if (p->evaluation)
        visit(g, p->evaluation, false);
    else {
        visit(g, main, true);
        roots(g);
    }
    each (i, p->globals) {
        Node *def = p->globals.items[i];
        if (def->constructor && !def->reachable) g->sources[def->constructor] = NULL;
    }
    if (p->evaluation) check_expansion(p);
    return (EntryPoints) {main, run, g->sources};
}

void core(Program *p, FILE *out) {
    Generator g = {.program = p};
    write_core(p, reachable(&g), out);
}

void emit(Program *p, FILE *out) {
    Generator g = {.program = p};
    g.globals = alloc((p->globals.len + 1) * sizeof(Value));
    if (!p->evaluation && !p->coverage) g.demand = alloc((p->constructors + 1) * sizeof(Demand));
    Frame f = {.g = &g};
    if (p->points.len) {
        Buffer points = {0};
        each (i, p->points) {
            Point point = p->points.items[i];
            writef(&points, "{%s,%d,%d},\n", label(&g, point.at.file), point.at.line, point.reached);
        }
        writef(&g.declarations, "static Coverage points[]={%s{0,0,0}};\n", points.data);
        writef(&g.init, "i_coverage=points;\n");
    }
    EntryPoints entry = reachable(&g);
    Node *main = entry.main, *run = entry.run;
    // The host is called with one positional argument, either main or
    // a compile-time function. A computed host still uses the value entry.
    Target *host = run->value && run->value->form == FUNCTION ? target_of(&g, run->value) : NULL;
    bool direct = host && host->keys && host->layout.positions == 1 && !host->layout.labels;
    if (!direct) run->addressed = true;
    // A function can refer to a later definition. Place all immutable
    // addresses before emitting any bodies, including mutually recursive ones.
    each (i, p->globals) {
        Node *x = p->globals.items[i];
        if (!x->reachable) continue;
        if (x->constructor && entry.sources[x->constructor]) shape(&g, x, key_layout(part(x, 0)));
        if (x->constructor && x->addressed)
            g.globals[x->global] = fixed(constructor(&g, x));
        else if (x->addressed && x->value && (x->value->form == FUNCTION || x->value->form == FOREIGN))
            g.globals[x->global] = fixed(function_value(target_of(&g, x->value), 0));
        else if (constant_global(x))
            g.globals[x->global] = fixed(constant_value(&g, x->value));
    }
    each (i, g.static_functions) closure(&f, g.static_functions.items[i], true);
    for (int pass = 0; pass < 2; pass++) {
        each (i, p->order) {
            Module *m = p->order.items[i];
            if (!m->resolved) continue;
            each (k, m->body->parts) {
                Node *s = part(m->body, k);
                if (!p->evaluation && s->form == MACRO) error(at(s), "7.1", "Unexpanded top-level macro.");
                if (s->form != BIND) continue;
                Node *target = part(s, 0), *v = part(s, 1);
                if (!target->reachable && !s->reachable) continue;
                bool fn = v->form == FUNCTION || v->form == FOREIGN;
                if (fn != (pass == 0)) continue;
                if (fn && target->global) {
                    if (s->point) writef(&f.code, "i_coverage[%d].hit=true;\n", s->point - 1);
                    if (v->form == FOREIGN)
                        foreign(&g, target, v);
                    else
                        closure(&f, v, true);
                } else if (!constant_global(target))
                    statement(&f, s);
            }
        }
    }
    Text argument = p->evaluation ? move(closure(&f, p->evaluation, false)) : keep(global(&g, main));
    if (direct)
        writef(&f.code, "result=%s(i_unit,%s,0,0,0,(Services*)&initial,0);\n", host->id, argument);
    else
        writef(&f.code, "result=i_apply1(%s,%s,(Services*)&initial);\n", keep(global(&g, run)), argument);
    if (p->evaluation)
        writef(&f.code, "result=i_write_expansion(result);\n");
    else {
        Text site = location(&g, main);
        if (site) writef(&f.code, "if(!result)i_trace(%s);\n", site);
    }
    writef(
        &f.code,
        "goto failed;\ninvalid:i_panic(\"Invalid binding.\");\nfailed:i_clear(v,%d);i_drop_services(s);return result;\n",
        f.slots);
    initial_services(&g);
    tables(&g);
    fprintf(
        out,
        "// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception\n"
        "#include \"native.h\"\n#include <string.h>\n#include <math.h>\nenum { I_SERVICES=%d };\nstatic I globals[%d];\n%s\n%s\n%s\n"
        "static I start(void){\nI v[%d]={0},result=0;\nServices *s=NULL;\n%s\n%s\n}\n"
        "int main(int argc,char **argv){i_testing=%s;return i_run(argc,argv,start,globals,%d);}\n",
        g.services.len, g.global_count ? g.global_count : 1, g.declarations.data,
        g.constants.data ? g.constants.data : "", g.bodies.data, f.slots + 1, g.init.data ? g.init.data : "",
        f.code.data, p->runner ? "true" : "false", g.global_count);
}
