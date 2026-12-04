//! The resolved program (HIR). It has the shape of the AST, but every name
//! use is resolved: to a local variable, a top-level definition, a
//! constructor, a type, or a type variable. Module members `m.x` are resolved
//! to the definition they name, so the HIR has no modules in expressions.
//! Every node keeps its span; spans are byte ranges in the file of the
//! module that holds the node (`Module::source`).
//!
//! The rule that the inferred type of an exported binding may use only exported
//! types, and the rules that an entry point has a type its kind allows (a test
//! gives `()`; a host export takes and gives only types the host can take), are
//! checked by type inference (`types/infer.rs`); resolution checks the
//! written types.

use ilang_package::{ModuleKind, PackageId, SourceId};
use ilang_syntax::ast::{BinOp, UnOp, resolved::Ident};
use ilang_syntax::span::Span;
use num_bigint::BigUint;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ModuleId(pub u32);

/// A custom type or an alias, from any module.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TypeId(pub u32);

/// A name bound by a pattern or an environment parameter. Unique in the
/// program. Top-level names are bound by patterns too: see `DefKind`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct VarId(pub u32);

/// A type variable. Unique in the program.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TyVarId(pub u32);

/// A top-level value name: the module and the index in `Module::defs`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct DefId {
    pub module: ModuleId,
    pub index: u32,
}

/// A constructor: its type and its index in that type.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct CtorRef {
    pub ty: TypeId,
    pub index: u32,
}

/// A top-level binding: the module and the index in `Module::bindings`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct BindingRef {
    pub module: ModuleId,
    pub index: u32,
}

#[derive(Clone, Debug, Default)]
pub struct Program {
    /// Stable package identities for semantic ordering in compiler queries.
    pub(crate) package_identities: Vec<crate::identity::PackageIdentity>,
    /// The top-level names that are the callee of a direct call of a chain
    /// with several shape groups: the call itself names the group.
    pub chain_uses: Vec<DefId>,
    /// The hidden group bindings of each top-level name bound to a chain
    /// with several shape groups, in group order.
    pub chain_groups: std::collections::HashMap<DefId, Vec<(crate::types::ShapeId, DefId)>>,
    pub typed_macros: std::collections::HashSet<DefId>,
    pub(crate) typed_macro_shapes: std::collections::HashMap<DefId, Vec<crate::types::ShapeId>>,
    pub typed_expander: Option<std::sync::Arc<dyn crate::typed_macro::Expander>>,
    pub(crate) expansion_names: Option<std::sync::Arc<crate::resolve::ExpansionNames>>,
    pub(crate) expansion_scopes:
        std::collections::HashMap<(ModuleId, Span), crate::resolve::ExpansionScope>,
    /// Original calls survive consumer-selected rechecking.
    pub typed_originals: std::collections::HashMap<(ModuleId, Span), Expr>,
    /// Reads in invalid dependency components, before query recovery.
    pub failed_reads: std::collections::HashSet<OfId>,
    /// Expression SCC members invalidated by a type-dependency cycle.
    pub failed_type_groups: std::collections::HashSet<BindingRef>,
    /// Written value reads and structural extraction items.
    pub of_sites: Vec<OfSite>,
    pub alias_patterns: Vec<AliasPattern>,
    /// Direct alias dependencies and their reverse closure, computed once.
    pub alias_dependencies: Vec<Vec<TypeId>>,
    pub alias_sources: Vec<Vec<OfId>>,
    pub value_aliases: Option<std::collections::HashSet<TypeId>>,
    pub modules: Vec<Module>,
    pub types: Vec<TypeDef>,
    /// The module of the built-in names, in the package `i`.
    pub prelude: Option<ModuleId>,
    /// The package that is compiled: its entry and consumer-selected bindings are
    /// entry points.
    pub root: Option<PackageId>,
    /// The host exports: the names in `[wasm].exports` of the
    /// compiled package that are exported functions of a module.
    pub host_exports: Vec<DefId>,
    /// Default and declared program entries, including unselected entries.
    pub declared_entries: Vec<DefId>,
    /// The number of `VarId`s and `TyVarId`s given out.
    pub var_count: u32,
    pub ty_var_count: u32,
    /// The written name of each `TyVarId`, by index.
    pub ty_var_names: Vec<String>,
    /// Filled by `order.rs`.
    pub order: Order,
    /// The functions of the host services, by the service type and
    /// the index of the field, when their types are correct.
    pub host_fns: std::collections::HashMap<(TypeId, u32), HostFn>,
    /// The external functions outside the package `i`, when their
    /// types are correct.
    pub external_fns: std::collections::HashMap<DefId, HostFn>,
    /// The mode of each raw `@import("ns", "label", mode)` declaration.
    pub import_modes: std::collections::HashMap<DefId, ImportMode>,
    /// The `@import("js", "expression")` declarations: `External` with the
    /// module `js` and the expression as the function. Not lowered yet.
    pub js_values: std::collections::HashSet<DefId>,
    /// The implicit services: `i/request.Await`, `Owner`, `Root` and
    /// `i/task.Scheduler`, `Runner`, when the library has them. They are
    /// never written in a need row outside `i`, and not shown there.
    pub implicit_services: Vec<TypeId>,
    /// The custom hostcall mechanics types ([`MECHANICS_TYPES`]), by type
    /// identity. The built-in `Request` and `Ticket` are mechanics too;
    /// `Call` and `CallGroup` are aliases and are checked as their bodies.
    pub mechanics_types: Vec<TypeId>,
    /// The module exports of the dependencies with `hostcall = true`, other
    /// than the library `i`: with the host exports of the root, the
    /// boundary-visible functions of host-boundary 5.5 (2).
    pub boundary_exports: Vec<DefId>,
}

/// The name of the synthesized accessor of an `@import` service type:
/// `make_` and the type name in snake case (`HttpClient` is
/// `make_http_client`, `TCPServer` is `make_tcp_server`). A value name has
/// no capitals, so `make_HttpClient` could not be written.
pub fn accessor_name(type_name: &str) -> String {
    let chars: Vec<char> = type_name.chars().collect();
    let mut out = String::from("make_");
    for (i, &c) in chars.iter().enumerate() {
        if c.is_ascii_uppercase() {
            let after_lower =
                i > 0 && (chars[i - 1].is_ascii_lowercase() || chars[i - 1].is_ascii_digit());
            let before_lower = i > 0
                && chars[i - 1].is_ascii_uppercase()
                && chars.get(i + 1).is_some_and(|n| n.is_ascii_lowercase());
            if after_lower || before_lower {
                out.push('_');
            }
            out.push(c.to_ascii_lowercase());
        } else {
            out.push(c);
        }
    }
    out
}

/// The `(module, name)` identities of the implicit services.
pub const IMPLICIT_SERVICES: [(&str, &str); 5] = [
    ("i/request", "Await"),
    ("i/request", "Owner"),
    ("i/request", "Root"),
    ("i/task", "Scheduler"),
    ("i/task", "Runner"),
];

/// The `(module, name)` identities of the custom hostcall mechanics types.
pub const MECHANICS_TYPES: [(&str, &str); 1] = [("i/hostcall", "Wait")];

impl Program {
    /// One of [`IMPLICIT_SERVICES`], by type identity.
    pub fn is_implicit_service(&self, t: TypeId) -> bool {
        self.implicit_services.contains(&t)
    }
}

/// A host function retains its wire signature so callers and emitters agree.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostFn {
    pub params: Vec<crate::types::HostType>,
    pub result: crate::types::HostType,
    /// Error members keep canonical wire order so their tags remain stable.
    pub errors: Vec<crate::types::HostType>,
    /// Preserve Result(A, Never) as distinct from a plain answer.
    pub request_result: bool,
}

impl Program {
    pub fn module(&self, id: ModuleId) -> &Module {
        &self.modules[id.0 as usize]
    }

    pub fn def(&self, id: DefId) -> &Def {
        &self.module(id.module).defs[id.index as usize]
    }

    pub fn ty(&self, id: TypeId) -> &TypeDef {
        &self.types[id.0 as usize]
    }

    pub fn binding(&self, b: BindingRef) -> &TopBinding {
        &self.module(b.module).bindings[b.index as usize]
    }
    /// The source location of expanded syntax. Template occurrences retain
    /// their definition location as well as the outermost written call.
    pub fn origin(&self, module: ModuleId, span: Span) -> Option<SourceOrigin<'_>> {
        let m = self.module(module);
        let scoped = m.scoped.as_ref()?;
        if !scoped.is_generated(span) {
            return None;
        }
        let origin = scoped
            .origin(span)
            .expect("expanded span must have an origin");
        let syntax = &origin.syntax;
        let template = syntax.scope().module != m.source.0 || !syntax.scope().marks.is_empty();
        let primary = if template {
            origin
                .call_chain
                .first()
                .map_or(&origin.call_site, |call| &call.syntax)
        } else {
            syntax
        };
        Some(SourceOrigin {
            source: SourceId(primary.scope().module),
            span: primary.span(),
            template: template.then_some((SourceId(syntax.scope().module), syntax.span())),
            expansion: origin,
        })
    }
}

pub struct SourceOrigin<'a> {
    pub source: SourceId,
    pub span: Span,
    pub template: Option<(SourceId, Span)>,
    pub expansion: &'a ilang_syntax::lisp::scoped::Origin,
}

#[derive(Clone, Debug)]
pub struct Module {
    pub path: String,
    pub package: PackageId,
    pub source: SourceId,
    pub kind: ModuleKind,
    pub scoped: Option<ilang_syntax::lisp::scoped::ScopedSource>,
    /// The modules that this module imports.
    pub imports: Vec<ModuleId>,
    /// The name that each import gives to its module.
    pub import_names: Vec<(String, ModuleId)>,
    /// The types that imports put into this module by name.
    pub imported_types: Vec<TypeId>,
    /// The top-level value names: names bound by top-level bindings, and
    /// declarations.
    pub defs: Vec<Def>,
    /// The types defined in this module.
    pub types: Vec<TypeId>,
    /// The top-level bindings, in source order.
    pub bindings: Vec<TopBinding>,
}

#[derive(Clone, Debug)]
pub struct Def {
    pub name: String,
    pub span: Span,
    pub kind: DefKind,
    pub exported: bool,
    pub deprecated: Option<String>,
}

#[derive(Clone, Debug)]
pub enum DefKind {
    /// A name bound by the pattern of `Module::bindings[binding]`. `var` is
    /// the variable of that name in the pattern.
    Binding { binding: u32, var: VarId },
    /// `@external("module", "function") name: Type`. Modules that
    /// start with `ilang:` are operations of the runtime, only in package `i`.
    External {
        module: String,
        function: String,
        ty: Type,
        /// The type variables of `ty`.
        ty_vars: Vec<TyVarId>,
    },
    /// `@runtime("module", "function") name: Type`: an operation of the
    /// runtime, only in the library package `i`. Resolved like `External`.
    Runtime {
        module: String,
        function: String,
        ty: Type,
        /// The type variables of `ty`.
        ty_vars: Vec<TyVarId>,
    },
    /// `make_<Type>`, synthesized for a type with `@import`: a function
    /// `() -> T` with no need that builds the service from its imports.
    ServiceAccessor { ty: TypeId },
}

impl DefKind {
    /// The written type of a declaration (`External` or `Runtime`).
    pub fn declared(&self) -> Option<(&Type, &[TyVarId])> {
        match self {
            DefKind::External { ty, ty_vars, .. } | DefKind::Runtime { ty, ty_vars, .. } => {
                Some((ty, ty_vars))
            }
            _ => None,
        }
    }

    /// The host module and function of a declaration (`External` or `Runtime`).
    pub fn foreign(&self) -> Option<(&str, &str)> {
        match self {
            DefKind::External {
                module, function, ..
            }
            | DefKind::Runtime {
                module, function, ..
            } => Some((module, function)),
            _ => None,
        }
    }
}

#[derive(Clone, Debug)]
pub struct TopBinding {
    pub binding: Binding,
    /// The names it binds, in pattern order.
    pub defs: Vec<DefId>,
    /// Program entry.
    pub main: bool,
}

#[derive(Clone, Debug)]
pub struct TypeDef {
    pub name: String,
    pub span: Span,
    pub module: ModuleId,
    /// The type parameters, in order.
    pub params: Vec<(String, TyVarId)>,
    pub body: TypeBody,
    pub exported: bool,
    /// Exported as `T(..)`.
    pub constructors_exported: bool,
    /// `@host("namespace")` or `@host("namespace", "async")`, or the host
    /// service of `@import`.
    pub host: Option<Host>,
    /// `@import("namespace")` or `@import("namespace", "now")`.
    pub import: Option<Import>,
    pub deprecated: Option<String>,
}

/// `@import` on a service type.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Import {
    pub namespace: String,
    pub mode: ImportMode,
}

/// How an imported call answers.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ImportMode {
    /// The answer is there when the call returns.
    Now,
    /// The host does the call; the caller waits for the answer.
    Later,
}

/// How a host service answers.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HostMode {
    /// `@host("ns")`, `@import("ns", "now")`.
    Now,
    /// `@host("ns", "async")`, `@import("ns")`.
    Later,
    /// `@host("ns", "request")`: fields return `Request(A)`.
    Request,
}

#[derive(Clone, Debug)]
pub struct Host {
    pub namespace: String,
    pub mode: HostMode,
    /// Derived from `mode`; kept for the readers that predate it.
    pub is_async: bool,
    /// Derived from `mode`; kept for the readers that predate it.
    pub is_request: bool,
}

impl Host {
    pub fn new(namespace: String, mode: HostMode) -> Host {
        Host {
            namespace,
            mode,
            is_async: mode != HostMode::Now,
            is_request: mode == HostMode::Request,
        }
    }

    pub fn asynchronous(&self) -> bool {
        self.mode != HostMode::Now
    }

    pub fn request(&self) -> bool {
        self.mode == HostMode::Request
    }
}

#[derive(Clone, Debug)]
pub enum TypeBody {
    Custom(Vec<CtorDef>),
    Alias(Type),
}

#[derive(Clone, Debug)]
pub struct CtorDef {
    pub name: String,
    pub span: Span,
    pub fields: Vec<FieldDef>,
}

#[derive(Clone, Debug)]
pub struct FieldDef {
    pub label: Option<Ident>,
    pub ty: Type,
}

// ---- Types ----

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum BuiltinType {
    Int,
    Float,
    String,
    List,
    BitArray,
    UtfCodepoint,
    Never,
    Boundary,
    Continuation,
    Key,
    Keyed,
    Request,
    Ticket,
}

impl BuiltinType {
    pub const ALL: [BuiltinType; 13] = [
        BuiltinType::Int,
        BuiltinType::Float,
        BuiltinType::String,
        BuiltinType::List,
        BuiltinType::BitArray,
        BuiltinType::UtfCodepoint,
        BuiltinType::Never,
        BuiltinType::Boundary,
        BuiltinType::Continuation,
        BuiltinType::Key,
        BuiltinType::Keyed,
        BuiltinType::Request,
        BuiltinType::Ticket,
    ];

    pub fn name(self) -> &'static str {
        match self {
            BuiltinType::Int => "Int",
            BuiltinType::Float => "Float",
            BuiltinType::String => "String",
            BuiltinType::List => "List",
            BuiltinType::BitArray => "BitArray",
            BuiltinType::UtfCodepoint => "UtfCodepoint",
            BuiltinType::Never => "Never",
            BuiltinType::Boundary => "Boundary",
            BuiltinType::Continuation => "Continuation",
            BuiltinType::Key => "Key",
            BuiltinType::Keyed => "Keyed",
            BuiltinType::Request => "Request",
            BuiltinType::Ticket => "Ticket",
        }
    }

    /// The number of type parameters.
    pub fn arity(self) -> usize {
        match self {
            BuiltinType::List | BuiltinType::Key | BuiltinType::Request => 1,
            BuiltinType::Boundary => 2,
            BuiltinType::Continuation => 3,
            _ => 0,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum TypeRef {
    Custom(TypeId),
    Builtin(BuiltinType),
}

#[derive(Clone, Debug)]
pub struct Type {
    pub kind: TypeKind,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub enum TypeKind {
    Lit(crate::types::LitValue),
    Of {
        value: ValueRef,
        site: OfId,
        projection: Option<ProjectionId>,
    },
    /// A named type with the right number of arguments. An alias is kept as
    /// itself; it is not expanded.
    Named {
        ty: TypeRef,
        args: Vec<Type>,
    },
    Var(TyVarId),
    /// `_`.
    Hole,
    Tuple(Vec<Type>),
    /// Closed labelled data: `(name = String, age = Int)`.
    Record {
        fields: Vec<(Ident, Type)>,
    },
    Fn {
        params: Vec<FnParamType>,
        ret: Box<Type>,
        /// An absent error row has no possible failures.
        err: Option<Box<Type>>,
        /// An absent service row requires no services.
        env: Option<Box<Type>>,
    },
    Union(Vec<Type>),
    Inter(Vec<Type>),
    Diff(Vec<Type>),
    /// A type that could not be resolved; the problem has been reported.
    Error,
}

#[derive(Clone, Debug)]
pub struct FnParamType {
    pub label: Option<Ident>,
    pub ty: Type,
}

// ---- Expressions ----

/// `pattern = value`, at the top level or in a block.
#[derive(Clone, Debug)]
pub struct Binding {
    pub pattern: Pattern,
    pub value: Expr,
    /// The value is a direct value: the binding is generalized,
    /// and its names may be used inside the function bodies of the
    /// value.
    pub direct: bool,
    /// The type variables written in the annotations of this binding that
    /// are not variables of an outer binding. They are generalized
    /// with it.
    pub ty_vars: Vec<TyVarId>,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub enum Stmt {
    Bind(Binding),
    /// A provide retains its value and written type for service-key checking.
    Env {
        /// Supply a whole data value or an opaque environment row.
        spread: bool,
        /// The source provide this item belongs to.
        group: Option<Span>,
        ty: Type,
        value: Expr,
        span: Span,
    },
    Expr(Expr),
}

#[derive(Clone, Debug)]
pub struct Block {
    pub stmts: Vec<Stmt>,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub struct Expr {
    pub kind: ExprKind,
    pub span: Span,
}

/// What a name in an expression is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ValueRef {
    /// A name bound by a pattern or a parameter in a function or a block.
    Local(VarId),
    /// A top-level name: a binding or a declaration, in this module or
    /// another (as an imported name, or as `module.name`). Built-in values
    /// (`panic`, `assert`) are top-level names of the prelude.
    Def(DefId),
    /// A constructor, used as a value or a function.
    Ctor(CtorRef),
}

#[derive(Clone, Debug)]
pub enum ExprKind {
    Int(BigUint),
    Float(f64),
    String(String),
    Name(ValueRef),
    Tuple(Vec<Expr>),
    Record {
        base: Option<Box<Expr>>,
        fields: Vec<(Ident, Expr)>,
    },
    List {
        items: Vec<Expr>,
        rest: Option<Box<Expr>>,
    },
    BitArray(Vec<Segment<Expr>>),
    Block(Block),
    Fn(Box<Function>),
    /// A multi-shape function value: one function per shape group of a
    /// chain, in the order of the first branch of each group.
    Multi(Vec<MultiGroup>),
    Case {
        subject: Box<Expr>,
        clauses: Vec<Clause>,
    },
    Call {
        callee: Box<Expr>,
        args: Vec<Arg>,
    },
    /// `v.f`. Never a module member: those are `Name`.
    Field {
        target: Box<Expr>,
        name: Ident,
    },
    TupleIndex {
        target: Box<Expr>,
        index: BigUint,
        index_span: Span,
    },
    /// `C(..base, f: e)`.
    RecordUpdate {
        ctor: CtorRef,
        ctor_span: Span,
        base: Box<Expr>,
        fields: Vec<(Ident, Expr)>,
    },
    Unary {
        op: UnOp,
        expr: Box<Expr>,
    },
    Binary {
        op: BinOp,
        lhs: Box<Expr>,
        rhs: Box<Expr>,
    },
    /// An expression that could not be resolved; the problem has been
    /// reported.
    Error,
}

#[derive(Clone, Debug)]
pub struct Arg {
    pub label: Option<Ident>,
    pub value: Expr,
}

/// One shape group of a multi-shape function value. The value is the name
/// of the group's function or a function expression; it takes the parts of
/// the shape in canonical order.
#[derive(Clone, Debug)]
pub struct MultiGroup {
    pub shape: crate::types::ShapeId,
    pub value: Expr,
}

#[derive(Clone, Debug)]
pub struct Clause {
    /// The choices `p1 | p2 | …`. They bind the same names, with the same
    /// `VarId`s.
    pub patterns: Vec<Pattern>,
    pub guard: Option<Expr>,
    pub body: Expr,
    pub span: Span,
}

/// Resolved functions retain separate result, error and service rows.
#[derive(Clone, Debug)]
pub struct Function {
    pub params: Vec<Param>,
    pub ret: Option<RetType>,
    pub body: Block,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub struct RetType {
    pub value: Type,
    pub err: Option<Type>,
    pub env: Option<Type>,
}

#[derive(Clone, Debug)]
pub enum Param {
    Pattern {
        pattern: Pattern,
        /// The label: the last name in the `=` chain at the top.
        label: Option<String>,
    },
    /// `rest` distinguishes an opaque row capture from one named service.
    Env {
        rest: bool,
        var: VarId,
        name: Ident,
        ty: Type,
    },
}

#[derive(Clone, Debug)]
pub struct Segment<T> {
    pub value: T,
    pub format: Option<Format>,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub struct Format {
    pub name: Ident,
    pub arg: Option<Box<Expr>>,
}

#[derive(Clone, Debug)]
pub struct Pattern {
    pub kind: PatternKind,
    pub span: Span,
}

/// A name that a pattern binds.
#[derive(Clone, Debug)]
pub struct Binder {
    pub var: VarId,
    pub name: String,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub enum PatternKind {
    Quote {
        template: u32,
        syntax: TypeId,
        functions: [DefId; 5],
        captures: Vec<(bool, Pattern)>,
    },
    Var(Binder),
    Discard,
    /// `x: T` or `_: T`.
    Typed {
        binder: Option<Binder>,
        ty: Type,
    },
    /// `x = p`.
    Named {
        binder: Binder,
        pattern: Box<Pattern>,
    },
    /// A written constructor-field label, without a binder.
    Keyed {
        label: Ident,
        pattern: Box<Pattern>,
    },
    Int {
        negative: bool,
        value: BigUint,
    },
    Float {
        negative: bool,
        value: f64,
    },
    String(String),
    /// A string with a fixed prefix and suffix around one binder.
    Prefix {
        prefix: String,
        suffix: String,
        rest: Option<Binder>,
    },
    /// `C(p, …)`, `C(p, ..)`. The parts are as written; matching them to
    /// fields by position and label is left to type checking.
    Constructor {
        ctor: CtorRef,
        args: Vec<Pattern>,
        spread: bool,
    },
    Tuple(Vec<Pattern>),
    /// Closed data, with parts in canonical key order.
    Data {
        shape: crate::types::ShapeId,
        parts: Vec<Pattern>,
    },
    /// `rest`: `None` is no rest; `Some(None)` is `..` or `.._`.
    List {
        items: Vec<Pattern>,
        rest: Option<Option<Binder>>,
    },
    BitArray(Vec<Segment<Pattern>>),
    /// A pattern that could not be resolved, with its resolved parts.
    Error(Vec<Pattern>),
}

impl Pattern {
    /// The complete shape of a closed data pattern.
    pub fn data_shape(&self) -> Option<crate::types::ShapeId> {
        match &self.kind {
            PatternKind::Tuple(parts) => {
                Some(crate::types::ShapeId::positional(parts.len() as u32))
            }
            PatternKind::Data { shape, .. } => Some(*shape),
            _ => None,
        }
    }
}

// ---- Order ----

#[derive(Clone, Debug, Default)]
pub struct Order {
    /// The groups of top-level bindings, each after the groups it
    /// uses. Modules come after the modules they import.
    pub groups: Vec<Vec<BindingRef>>,
    /// The order in which top-level values are worked out.
    pub init: Vec<BindingRef>,
}

/// One written read, retained for readiness and diagnostics, never a solver head.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct OfId(pub u32);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ProjectionId(pub u32);
#[derive(Clone, Debug)]
pub struct OfSite {
    pub module: ModuleId,
    pub span: Span,
    pub value: ValueRef,
    pub projection: Option<ProjectionId>,
    pub permanent: bool,
}
#[derive(Clone, Debug)]
pub struct AliasPattern {
    pub heads: Vec<(Span, TypeRef)>,
    pub head_span: Span,
    pub module: ModuleId,
    pub span: Span,
    pub source: Type,
    pub pattern: TypePattern,
    pub binders: Vec<TypeId>,
}
#[derive(Clone, Debug)]
pub enum TypePattern {
    Bind(TypeId),
    Skip,
    Named(TypeRef, Vec<TypePattern>),
    Tuple(Vec<TypePattern>),
    Exact(Type),
    Error,
}

/// Visits every type node, preserving value-reference provenance.
pub fn walk_type(t: &Type, f: &mut impl FnMut(&Type)) {
    f(t);
    match &t.kind {
        TypeKind::Named { args, .. }
        | TypeKind::Tuple(args)
        | TypeKind::Union(args)
        | TypeKind::Inter(args)
        | TypeKind::Diff(args) => {
            for t in args {
                walk_type(t, f);
            }
        }
        TypeKind::Record { fields } => {
            for (_, field) in fields {
                walk_type(field, f);
            }
        }
        TypeKind::Fn {
            params,
            ret,
            err,
            env,
        } => {
            for p in params {
                walk_type(&p.ty, f);
            }
            walk_type(ret, f);
            for t in err.iter().chain(env) {
                walk_type(t, f);
            }
        }
        TypeKind::Lit(_)
        | TypeKind::Of { .. }
        | TypeKind::Var(_)
        | TypeKind::Hole
        | TypeKind::Error => {}
    }
}

/// Whether a type transitively depends on a value. This survives completion.
pub fn value_dependent(p: &Program, t: &Type) -> bool {
    if p.of_sites.is_empty() {
        return false;
    }
    if let Some(aliases) = &p.value_aliases {
        let mut found = false;
        walk_type(t, &mut |t| match &t.kind {
            TypeKind::Of { .. } => found = true,
            TypeKind::Named {
                ty: TypeRef::Custom(id),
                ..
            } => found |= aliases.contains(id),
            _ => {}
        });
        return found;
    }
    fn go(p: &Program, t: &Type, seen: &mut std::collections::HashSet<TypeId>) -> bool {
        let mut found = false;
        walk_type(t, &mut |t| match &t.kind {
            TypeKind::Of { .. } => found = true,
            TypeKind::Named {
                ty: TypeRef::Custom(id),
                ..
            } if seen.insert(*id) => {
                if let TypeBody::Alias(body) = &p.ty(*id).body {
                    found |= go(p, body, seen);
                }
            }
            _ => {}
        });
        found
    }
    go(p, t, &mut std::collections::HashSet::new())
}

/// Summaries use only direct written edges; propagating provenance visits
/// each alias and edge once plus the materialized source sets (O1).
pub fn summarize_aliases(p: &mut Program) {
    let mut dependents = vec![Vec::new(); p.types.len()];
    let mut dependencies = vec![Vec::new(); p.types.len()];
    let mut affected = std::collections::HashSet::new();
    let mut queue = std::collections::VecDeque::new();
    for (i, d) in p.types.iter().enumerate() {
        let TypeBody::Alias(body) = &d.body else {
            continue;
        };
        walk_type(body, &mut |t| match &t.kind {
            TypeKind::Of { .. } => {
                if affected.insert(TypeId(i as u32)) {
                    queue.push_back(TypeId(i as u32));
                }
            }
            TypeKind::Named {
                ty: TypeRef::Custom(id),
                ..
            } if matches!(p.ty(*id).body, TypeBody::Alias(_)) => {
                dependencies[i].push(*id);
            }
            _ => {}
        });
        dependencies[i].sort();
        dependencies[i].dedup();
        for id in &dependencies[i] {
            dependents[id.0 as usize].push(TypeId(i as u32));
        }
    }
    while let Some(id) = queue.pop_front() {
        for next in &dependents[id.0 as usize] {
            if affected.insert(*next) {
                queue.push_back(*next);
            }
        }
    }
    let mut sources = vec![Vec::new(); p.types.len()];
    let mut remaining = dependencies.iter().map(Vec::len).collect::<Vec<_>>();
    let mut ready = std::collections::VecDeque::new();
    for (i, d) in p.types.iter().enumerate() {
        if let TypeBody::Alias(t) = &d.body {
            walk_type(t, &mut |t| {
                if let TypeKind::Of { site, .. } = t.kind {
                    sources[i].push(site);
                }
            });
            if remaining[i] == 0 {
                ready.push_back(i);
            }
        }
    }
    while let Some(i) = ready.pop_front() {
        for dep in &dependencies[i] {
            let extra = sources[dep.0 as usize].clone();
            sources[i].extend(extra);
        }
        sources[i].sort_by_key(|site| site.0);
        sources[i].dedup();
        for next in &dependents[i] {
            let k = next.0 as usize;
            remaining[k] -= 1;
            if remaining[k] == 0 {
                ready.push_back(k);
            }
        }
    }
    p.alias_sources = sources;
    p.alias_dependencies = dependencies;
    p.value_aliases = Some(affected);
}

/// A node of a value tree: what one step of [`children`] reaches.
#[derive(Clone, Copy)]
pub enum Node<'a> {
    Expr(&'a Expr),
    Pattern(&'a Pattern),
    Block(&'a Block),
}

/// The expressions, patterns and blocks directly inside `node`, in source
/// order. Types are not nodes; neither are environment parameters nor the
/// rest binder of a list pattern, which bind names but hold no value tree.
pub fn children<'a>(node: Node<'a>, mut f: impl FnMut(Node<'a>)) {
    match node {
        Node::Expr(e) => match &e.kind {
            ExprKind::Int(_)
            | ExprKind::Float(_)
            | ExprKind::String(_)
            | ExprKind::Name(_)
            | ExprKind::Error => {}
            ExprKind::Tuple(xs) => xs.iter().for_each(|x| f(Node::Expr(x))),
            ExprKind::Multi(groups) => groups.iter().for_each(|g| f(Node::Expr(&g.value))),
            ExprKind::Record { base, fields } => {
                base.iter().for_each(|x| f(Node::Expr(x)));
                fields.iter().for_each(|(_, x)| f(Node::Expr(x)));
            }
            ExprKind::List { items, rest } => items
                .iter()
                .chain(rest.as_deref())
                .for_each(|x| f(Node::Expr(x))),
            ExprKind::BitArray(segs) => {
                for s in segs {
                    f(Node::Expr(&s.value));
                    if let Some(arg) = s.format.as_ref().and_then(|x| x.arg.as_deref()) {
                        f(Node::Expr(arg));
                    }
                }
            }
            ExprKind::Block(b) => f(Node::Block(b)),
            ExprKind::Fn(fun) => {
                for p in &fun.params {
                    if let Param::Pattern { pattern, .. } = p {
                        f(Node::Pattern(pattern));
                    }
                }
                f(Node::Block(&fun.body));
            }
            ExprKind::Case { subject, clauses } => {
                f(Node::Expr(subject));
                for c in clauses {
                    c.patterns.iter().for_each(|p| f(Node::Pattern(p)));
                    c.guard.iter().for_each(|g| f(Node::Expr(g)));
                    f(Node::Expr(&c.body));
                }
            }
            ExprKind::Call { callee, args } => {
                f(Node::Expr(callee));
                args.iter().for_each(|a| f(Node::Expr(&a.value)));
            }
            ExprKind::Field { target, .. }
            | ExprKind::TupleIndex { target, .. }
            | ExprKind::Unary { expr: target, .. } => f(Node::Expr(target)),
            ExprKind::RecordUpdate { base, fields, .. } => {
                f(Node::Expr(base));
                fields.iter().for_each(|(_, x)| f(Node::Expr(x)));
            }
            ExprKind::Binary { lhs, rhs, .. } => {
                f(Node::Expr(lhs));
                f(Node::Expr(rhs));
            }
        },
        Node::Pattern(p) => match &p.kind {
            PatternKind::Quote { captures, .. } => {
                captures.iter().for_each(|(_, p)| f(Node::Pattern(p)))
            }
            PatternKind::Named { pattern, .. } | PatternKind::Keyed { pattern, .. } => {
                f(Node::Pattern(pattern))
            }
            PatternKind::Constructor { args, .. }
            | PatternKind::Tuple(args)
            | PatternKind::Data { parts: args, .. }
            | PatternKind::Error(args)
            | PatternKind::List { items: args, .. } => {
                args.iter().for_each(|p| f(Node::Pattern(p)))
            }
            PatternKind::BitArray(segs) => {
                for s in segs {
                    f(Node::Pattern(&s.value));
                    if let Some(arg) = s.format.as_ref().and_then(|x| x.arg.as_deref()) {
                        f(Node::Expr(arg));
                    }
                }
            }
            PatternKind::Var(_)
            | PatternKind::Discard
            | PatternKind::Typed { .. }
            | PatternKind::Prefix { .. }
            | PatternKind::Int { .. }
            | PatternKind::Float { .. }
            | PatternKind::String(_) => {}
        },
        Node::Block(b) => {
            for s in &b.stmts {
                match s {
                    Stmt::Bind(b) => {
                        f(Node::Pattern(&b.pattern));
                        f(Node::Expr(&b.value));
                    }
                    Stmt::Env { value, .. } | Stmt::Expr(value) => f(Node::Expr(value)),
                }
            }
        }
    }
}

/// Calls `f` with `root` and with every node inside it, each before the nodes
/// inside it, in source order: the one walk of a value tree. `f` gives the
/// state for the nodes directly inside the node it is given, so a rule can
/// know, for example, whether a node is in a function body. The work is on
/// a stack of its own, as a resolved macro tree may be deeper than the
/// host's stack.
pub fn walk<'a, S: Copy>(root: Node<'a>, state: S, mut f: impl FnMut(Node<'a>, S) -> S) {
    let mut work = vec![(root, state)];
    while let Some((node, state)) = work.pop() {
        let inner = f(node, state);
        let first = work.len();
        children(node, |c| work.push((c, inner)));
        work[first..].reverse();
    }
}

/// The names that a pattern binds, in source order.
pub fn pattern_binders<'a>(p: &'a Pattern, f: &mut impl FnMut(&'a Binder)) {
    match &p.kind {
        PatternKind::Var(b) | PatternKind::Named { binder: b, .. } => f(b),
        PatternKind::Typed { binder, .. } => binder.iter().for_each(&mut *f),
        PatternKind::Prefix { rest, .. } => rest.iter().for_each(&mut *f),
        _ => {}
    }
    children(Node::Pattern(p), |c| {
        if let Node::Pattern(c) = c {
            pattern_binders(c, f);
        }
    });
    if let PatternKind::List {
        rest: Some(Some(b)),
        ..
    } = &p.kind
    {
        f(b);
    }
}

/// All written types in a binding, including nested bodies and patterns.
/// Runtime-use analysis deliberately does not call this visitor.
pub fn binding_types(b: &Binding, f: &mut impl FnMut(&Type)) {
    fn pattern(p: &Pattern, f: &mut impl FnMut(&Type)) {
        match &p.kind {
            PatternKind::Typed { ty, .. } => f(ty),
            PatternKind::Named { pattern: p, .. } | PatternKind::Keyed { pattern: p, .. } => {
                pattern(p, f)
            }
            PatternKind::Constructor { args, .. }
            | PatternKind::Tuple(args)
            | PatternKind::Data { parts: args, .. }
            | PatternKind::Error(args) => {
                for p in args {
                    pattern(p, f);
                }
            }
            PatternKind::List { items, .. } => {
                for p in items {
                    pattern(p, f);
                }
            }
            PatternKind::BitArray(segs) => {
                for seg in segs {
                    pattern(&seg.value, f);
                    if let Some(arg) = seg.format.as_ref().and_then(|s| s.arg.as_deref()) {
                        expr(arg, f);
                    }
                }
            }
            _ => {}
        }
    }
    fn block(b: &Block, f: &mut impl FnMut(&Type)) {
        for s in &b.stmts {
            match s {
                Stmt::Bind(b) => binding_types(b, f),
                Stmt::Env { ty, value, .. } => {
                    f(ty);
                    expr(value, f);
                }
                Stmt::Expr(e) => expr(e, f),
            }
        }
    }
    fn expr(e: &Expr, f: &mut impl FnMut(&Type)) {
        match &e.kind {
            ExprKind::Fn(fun) => {
                for p in &fun.params {
                    match p {
                        Param::Pattern { pattern: p, .. } => pattern(p, f),
                        Param::Env { ty, .. } => f(ty),
                    }
                }
                if let Some(ret) = &fun.ret {
                    for t in [Some(&ret.value), ret.err.as_ref(), ret.env.as_ref()]
                        .into_iter()
                        .flatten()
                    {
                        f(t);
                    }
                }
                block(&fun.body, f);
            }
            ExprKind::Block(b) => block(b, f),
            ExprKind::Case { subject, clauses } => {
                expr(subject, f);
                for c in clauses {
                    for p in &c.patterns {
                        pattern(p, f);
                    }
                    if let Some(g) = &c.guard {
                        expr(g, f);
                    }
                    expr(&c.body, f);
                }
            }
            ExprKind::Tuple(ts) => {
                for e in ts {
                    expr(e, f);
                }
            }
            ExprKind::Record { base, fields } => {
                if let Some(base) = base {
                    expr(base, f);
                }
                for (_, value) in fields {
                    expr(value, f);
                }
            }
            ExprKind::List { items, rest } => {
                for e in items.iter().chain(rest.as_deref()) {
                    expr(e, f);
                }
            }
            ExprKind::Call { callee, args } => {
                expr(callee, f);
                for a in args {
                    expr(&a.value, f);
                }
            }
            ExprKind::Field { target, .. } | ExprKind::TupleIndex { target, .. } => expr(target, f),
            ExprKind::Multi(groups) => {
                for g in groups {
                    expr(&g.value, f);
                }
            }
            ExprKind::RecordUpdate { base, fields, .. } => {
                expr(base, f);
                for (_, e) in fields {
                    expr(e, f);
                }
            }
            ExprKind::Unary { expr: e, .. } => expr(e, f),
            ExprKind::Binary { lhs, rhs, .. } => {
                expr(lhs, f);
                expr(rhs, f);
            }
            ExprKind::BitArray(segs) => {
                for seg in segs {
                    expr(&seg.value, f);
                    if let Some(arg) = seg.format.as_ref().and_then(|s| s.arg.as_deref()) {
                        expr(arg, f);
                    }
                }
            }
            ExprKind::Int(_)
            | ExprKind::Float(_)
            | ExprKind::String(_)
            | ExprKind::Name(_)
            | ExprKind::Error => {}
        }
    }
    pattern(&b.pattern, f);
    expr(&b.value, f);
}

/// Visit expressions in evaluation syntax order; returning false preserves a
/// checked hole.
pub fn visit_expr_mut(e: &mut Expr, visit: &mut impl FnMut(&mut Expr) -> bool) {
    if !visit(e) {
        return;
    }
    fn block(b: &mut Block, f: &mut impl FnMut(&mut Expr) -> bool) {
        for s in &mut b.stmts {
            match s {
                Stmt::Bind(b) => visit_expr_mut(&mut b.value, f),
                Stmt::Env { value, .. } | Stmt::Expr(value) => visit_expr_mut(value, f),
            }
        }
    }
    fn pattern(p: &mut Pattern, f: &mut impl FnMut(&mut Expr) -> bool) {
        match &mut p.kind {
            PatternKind::Quote { captures, .. } => {
                for (_, p) in captures {
                    pattern(p, f);
                }
            }
            PatternKind::Named { pattern: p, .. } | PatternKind::Keyed { pattern: p, .. } => {
                pattern(p, f)
            }
            PatternKind::Constructor { args, .. }
            | PatternKind::Tuple(args)
            | PatternKind::Data { parts: args, .. }
            | PatternKind::Error(args)
            | PatternKind::List { items: args, .. } => {
                for p in args {
                    pattern(p, f);
                }
            }
            PatternKind::BitArray(ss) => {
                for s in ss {
                    pattern(&mut s.value, f);
                    if let Some(x) = s.format.as_mut().and_then(|x| x.arg.as_mut()) {
                        visit_expr_mut(x, f);
                    }
                }
            }
            _ => {}
        }
    }
    match &mut e.kind {
        ExprKind::Tuple(xs) => {
            for x in xs {
                visit_expr_mut(x, visit);
            }
        }
        ExprKind::Multi(groups) => {
            for g in groups {
                visit_expr_mut(&mut g.value, visit);
            }
        }
        ExprKind::Record { base, fields } => {
            if let Some(x) = base {
                visit_expr_mut(x, visit);
            }
            for (_, x) in fields {
                visit_expr_mut(x, visit);
            }
        }
        ExprKind::List { items, rest } => {
            for x in items {
                visit_expr_mut(x, visit);
            }
            if let Some(x) = rest {
                visit_expr_mut(x, visit);
            }
        }
        ExprKind::BitArray(ss) => {
            for s in ss {
                visit_expr_mut(&mut s.value, visit);
                if let Some(x) = s.format.as_mut().and_then(|x| x.arg.as_mut()) {
                    visit_expr_mut(x, visit);
                }
            }
        }
        ExprKind::Block(b) => block(b, visit),
        ExprKind::Fn(f) => {
            for p in &mut f.params {
                if let Param::Pattern { pattern: p, .. } = p {
                    pattern(p, visit);
                }
            }
            block(&mut f.body, visit);
        }
        ExprKind::Case { subject, clauses } => {
            visit_expr_mut(subject, visit);
            for c in clauses {
                for p in &mut c.patterns {
                    pattern(p, visit);
                }
                if let Some(g) = &mut c.guard {
                    visit_expr_mut(g, visit);
                }
                visit_expr_mut(&mut c.body, visit);
            }
        }
        ExprKind::Call { callee, args } => {
            visit_expr_mut(callee, visit);
            for a in args {
                visit_expr_mut(&mut a.value, visit);
            }
        }
        ExprKind::Field { target, .. }
        | ExprKind::TupleIndex { target, .. }
        | ExprKind::Unary { expr: target, .. } => visit_expr_mut(target, visit),
        ExprKind::RecordUpdate { base, fields, .. } => {
            visit_expr_mut(base, visit);
            for (_, x) in fields {
                visit_expr_mut(x, visit);
            }
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            visit_expr_mut(lhs, visit);
            visit_expr_mut(rhs, visit);
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::String(_)
        | ExprKind::Name(_)
        | ExprKind::Error => {}
    }
}

/// Binding identities introduced inside an expression, for checked-hole scope validation.
pub fn expression_binders(expression: &Expr) -> Vec<Binder> {
    fn pattern(p: &Pattern, out: &mut Vec<Binder>) {
        pattern_binders(p, &mut |b| out.push(b.clone()));
    }
    let mut out = Vec::new();
    let mut e = expression.clone();
    visit_expr_mut(&mut e, &mut |e| {
        match &e.kind {
            ExprKind::Fn(f) => {
                for p in &f.params {
                    match p {
                        Param::Pattern { pattern: p, .. } => pattern(p, &mut out),
                        Param::Env { var, name, .. } => out.push(Binder {
                            var: *var,
                            name: name.name.clone(),
                            span: name.span,
                        }),
                    }
                }
            }
            ExprKind::Block(b) => {
                for s in &b.stmts {
                    if let Stmt::Bind(b) = s {
                        pattern(&b.pattern, &mut out);
                    }
                }
            }
            ExprKind::Case { clauses, .. } => {
                for c in clauses {
                    for p in &c.patterns {
                        pattern(p, &mut out);
                    }
                }
            }
            _ => {}
        }
        true
    });
    out
}
