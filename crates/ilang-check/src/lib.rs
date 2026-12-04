//! Name resolution, the order of top-level values, and type inference: from
//! the parsed modules of a package graph to the resolved program (HIR) and
//! its types.
//!

// Functions are total (gate G9, check 3, of release 1.0): outside tests a
// panic, an `unwrap`, an `expect` or an `unreachable!` is an error. A place
// that keeps one has an `#[allow]` with its reason, and `scripts/checks shape`
// fails when the number of them goes up (scripts/check-shape-allows.json).
#![cfg_attr(
    not(test),
    deny(
        clippy::unwrap_used,
        clippy::expect_used,
        clippy::panic,
        clippy::unreachable
    )
)]

mod capabilities;
pub mod hir;
pub mod hygiene;
pub mod identity;
pub mod macro_sandbox;
pub mod order;
pub mod platform;
pub mod query;
pub mod resolve;
pub mod syn3_facts;
pub mod typed_macro;
pub mod types;
mod unused;

use ilang_package::{Diagnostic, ModuleKind, PackageGraph, PackageId, SourceId};
use ilang_syntax::ast;

/// The stable codes of the problems found by this crate.
pub mod code {
    // Names, imports, exports, patterns, and types.
    pub const UNKNOWN_NAME: &str = "E0201";
    pub const UNKNOWN_TYPE: &str = "E0202";
    pub const NO_MEMBER: &str = "E0203";
    pub const NOT_EXPORTED: &str = "E0204";
    pub const MODULE_AS_VALUE: &str = "E0205";
    pub const NOT_A_CONSTRUCTOR: &str = "E0206";
    pub const NOT_A_MODULE: &str = "E0207";
    pub const DEFINED_TWICE: &str = "E0208";
    pub const UNKNOWN_PACKAGE: &str = "E0209";
    pub const NO_MODULE: &str = "E0210";
    pub const SRC_IMPORTS_TEST: &str = "E0211";
    pub const IMPORTED_TWICE: &str = "E0212";
    pub const IMPORT_IS_TOP_LEVEL: &str = "E0213";
    pub const IMPORT_CIRCLE: &str = "E0214";
    pub const EXPORT_UNDEFINED: &str = "E0215";
    // E0216 is no longer given: `Alias(..)` is the same as `Alias`.
    pub const PATTERN_BINDS_TWICE: &str = "E0217";
    pub const PARAMS_BIND_TWICE: &str = "E0218";
    pub const PARAMS_SAME_LABEL: &str = "E0219";
    pub const CHOICES_DIFFER: &str = "E0220";
    pub const TYPE_PARAM_UNUSED: &str = "E0221";
    pub const TYPE_VAR_NOT_PARAM: &str = "E0222";
    pub const ALIAS_CIRCLE: &str = "E0223";
    pub const TYPE_ARITY: &str = "E0224";
    pub const ENV_TYPE: &str = "E0225";
    pub const TYPE_PARAM_TWICE: &str = "E0226";
    pub const EXPORT_HIDDEN_TYPE: &str = "E0227";
    pub const ENV_PARAMS_SAME: &str = "E0228";
    pub const TYPE_VAR_ARGS: &str = "E0230";
    pub const TYPE_VAR_IS_TYPE: &str = "E0231";
    pub const TYPE_PARAM_FORM: &str = "E0232";
    pub const MACRO_RESERVED: &str = "E0234";
    pub const MACRO_BINDER: &str = "E0235";
    pub const MANY_CONSTRUCTORS: &str = "E0238";
    pub const SUM_MEMBERS_SAME: &str = "E0239";
    // E0229, E0233 and E0237 were temporary value-type reservations.
    pub const VALUE_TYPE_CIRCLE: &str = "E0530";
    pub const VALUE_TYPE_PLACE: &str = "E0531";
    pub const TYPE_PATTERN_FORM: &str = "E0532";
    pub const VALUE_TYPE_OPEN: &str = "E0533";
    pub const VALUE_TYPE_NOT_FIXED: &str = "E0534";
    pub const TYPE_PATTERN_MISMATCH: &str = "E0535";
    pub const VALUE_TYPE_OWN_SCOPE: &str = "E0536";
    pub const TYPE_PATTERN_BINDER_IS_TYPE: &str = "E0537";
    // Attributes and entry points.
    pub const UNKNOWN_ATTRIBUTE: &str = "E0301";
    pub const ATTRIBUTE_ARGS: &str = "E0302";
    pub const ATTRIBUTE_PLACE: &str = "E0303";
    pub const ENTRY_FORM: &str = "E0304";
    pub const RESERVED_ILANG: &str = "E0306";
    pub const MAIN_TWICE: &str = "E0307";
    pub const DECLARATION_WITHOUT_EXTERNAL: &str = "E0308";
    pub const ATTRIBUTE_TWICE: &str = "E0309";
    pub const HOST_FORM: &str = "E0310";
    pub const HOST_TWICE: &str = "E0311";
    pub const ENTRY_PARAMS: &str = "E0312";
    pub const WASM_EXPORT_UNKNOWN: &str = "E0313";
    pub const WASM_EXPORT_ENTRY: &str = "E0314";
    pub const EXTERNAL_NOT_FN: &str = "E0315";
    pub const EXTERNAL_HOLE: &str = "E0316";
    pub const EXTERNAL_TYPE_VAR: &str = "E0317";
    pub const EXTERNAL_HOST_TYPE: &str = "E0318";
    pub const EXTERNAL_EFFECTS: &str = "E0319";
    pub const COMPILER_CAPABILITY: &str = "E0322";
    pub const HOST_TYPE: &str = "E0320";
    pub const EXPORT_NAME_TWICE: &str = "E0321";
    pub const HOSTCALL_NEEDS_FLAG: &str = "E0323";
    pub const MECHANICS_IN_SIGNATURE: &str = "E0324";
    pub const IMPLICIT_SERVICE_WRITTEN: &str = "E0325";
    pub const IMPORT_ARGS: &str = "E0326";
    pub const IMPORT_PLACE: &str = "E0327";
    pub const IMPORT_NAMESPACE: &str = "E0328";
    pub const IMPORT_TYPE_EXPORT: &str = "E0329";
    pub const DEPRECATED: &str = "W0301";
    // Order.
    pub const NEEDS_ITSELF: &str = "E0401";
    // Types.
    pub const TYPE_MISMATCH: &str = "E0501";
    pub const FN_ARITY: &str = "E0502";
    pub const TYPE_INVARIANT: &str = "E0503";
    pub const TYPE_AMBIGUOUS: &str = "E0504";
    pub const TYPE_OCCURS: &str = "E0505";
    pub const NEEDS_KNOWN_TYPE: &str = "E0506";
    pub const CALL_LABELS: &str = "E0507";
    // E0508 is no longer given: every value with a known type may
    // use `.f` and `.k`, and E0506 is given for one with no known type.
    pub const TOP_LEVEL_EFFECT: &str = "E0509";
    pub const PATTERN_FIELDS: &str = "E0510";
    pub const CASE_TYPE_VAR: &str = "E0511";
    pub const NO_FIELD: &str = "E0512";
    pub const TYPE_DIFF_VAR: &str = "E0513";
    pub const BAD_FORMAT: &str = "E0514";
    pub const ENV_FORMS: &str = "E0515";
    pub const CASE_NOT_COVERED: &str = "E0516";
    pub const NOT_KNOWN_CTOR: &str = "E0517";
    pub const TYPE_PLACE: &str = "E0518";
    pub const TYPE_RESOURCE_LIMIT: &str = "E0546";
    pub const LABEL_MAY_BE: &str = "E0544";
    pub const DUPLICATE_RECORD_LABEL: &str = "E0540";
    pub const INVALID_LABEL_PARAMETER: &str = "E0543";
    pub const INVALID_RECORD_KEY: &str = "E0541";
    pub const LABEL_PARAMETER_VALUE: &str = "E0542";
    pub const LABEL_ESCAPES: &str = "E0545";
    pub const BIT_PATTERN: &str = "E0519";
    // E0520 became warning W0503: disjoint equality is well defined.
    pub const ENTRY_TYPE: &str = "E0521";
    pub const CONSTRUCTOR_AS_PATTERN: &str = "E0522";
    // Shape groups.
    pub const NO_SHAPE_GROUP: &str = "E0550";
    pub const NO_BRANCH_SELECTED: &str = "E0552";
    pub const NEVER_USED: &str = "W0501";
    pub const VALUE_NOT_USED: &str = "W0502";
    pub const EQ_DISJOINT: &str = "W0503";
    pub const UNUSED_BINDING: &str = "W0504";
    pub const PATTERN_DISJOINT: &str = "W0505";
    pub const ONE_LINE_BINDING: &str = "W0506";
}

/// A parsed module of the graph.
pub struct Parsed {
    pub package: PackageId,
    pub path: String,
    pub source: SourceId,
    pub kind: ModuleKind,
    pub ast: ast::Module,
    /// Origins of names introduced by expansion in this module.
    pub scoped: Option<ilang_syntax::lisp::scoped::ScopedSource>,
    /// This module was built by the compiler and may call compiler internals.
    pub compiler_generated: bool,
    pub typed_macros: Option<std::sync::Arc<dyn typed_macro::Expander>>,
}

impl Clone for Parsed {
    fn clone(&self) -> Self {
        ilang_syntax::deep::deep(|| Self {
            package: self.package,
            path: self.path.clone(),
            source: self.source,
            kind: self.kind,
            ast: self.ast.clone(),
            scoped: self.scoped.clone(),
            compiler_generated: self.compiler_generated,
            typed_macros: self.typed_macros.clone(),
        })
    }
}

/// Parses the modules of the program. Syntax errors keep their codes.
///
/// Every module of the compiled package is parsed, and so are the prelude,
/// the runtime modules ([`ilang_package::library::RUNTIME`]), the library
/// modules that code generation calls ([`CODEGEN_LIBRARY`]), and the modules
/// named by the compiled package's manifest (`[wasm]` exports and entries).
/// A module of another package (the library `i` or a dependency) is parsed
/// only when one of those reaches it through imports; an unreached module is
/// not read, so its problems are not reported. Without a compiled package
/// every module of the graph is parsed.
///
/// The modules keep the order of the graph, whatever order they are reached
/// in, so module ids and diagnostics are deterministic.
pub fn parse(graph: &PackageGraph) -> (Vec<Parsed>, Vec<Diagnostic>) {
    let Some(root) = graph.root else {
        return parse_all(graph);
    };
    let mut index: std::collections::HashMap<(PackageId, &str), usize> =
        std::collections::HashMap::new();
    for (package, p) in graph.packages.iter().enumerate() {
        for (i, m) in p.modules.iter().enumerate() {
            index.insert((package, m.path.as_str()), i);
        }
    }
    let mut queue = std::collections::VecDeque::new();
    for i in 0..graph.packages[root].modules.len() {
        queue.push_back((root, i));
    }
    // The built-in package is only the prelude. The runtime and codegen
    // modules live in the versioned package `i`, reached by module path.
    for i in 0..graph.packages[graph.library].modules.len() {
        queue.push_back((graph.library, i));
    }
    for path in ilang_package::library::RUNTIME
        .iter()
        .chain(CODEGEN_LIBRARY)
    {
        for package in 0..graph.packages.len() {
            if let Some(&i) = index.get(&(package, *path)) {
                queue.push_back((package, i));
            }
        }
    }
    // A test build needs the library's test collection module parsed so that
    // its macros can install the collection entries.
    let wants_tests = graph.packages[root]
        .modules
        .iter()
        .any(|m| m.kind == ModuleKind::Test)
        || graph.packages[root]
            .manifest_source
            .is_some_and(|source| graph.sources.get(source).text.contains("collection"));
    if wants_tests {
        for package in 0..graph.packages.len() {
            if let Some(&i) = index.get(&(package, "i/test")) {
                queue.push_back((package, i));
            }
        }
    }
    // A program that declares a host service in the standard Io namespace
    // needs the library's `i/io` present to detect the conflict.
    if graph.packages[root]
        .modules
        .iter()
        .any(|m| graph.sources.get(m.source).text.contains("i:io/"))
    {
        for package in 0..graph.packages.len() {
            if let Some(&i) = index.get(&(package, "i/io")) {
                queue.push_back((package, i));
            }
        }
    }
    let pkg = &graph.packages[root];
    for e in pkg
        .wasm_exports
        .iter()
        .chain(&pkg.wasm_synchronous)
        .chain(pkg.entries.iter().map(|(_, e)| e))
    {
        let (first, rest) = e.module.split_once('/').unwrap_or((&e.module, ""));
        let package = if first == pkg.name {
            Some(root)
        } else {
            pkg.dependencies
                .iter()
                .find(|(n, _)| n == first)
                .and_then(|(_, id)| *id)
        };
        if let Some(p) = package {
            let path = format!("{}/{rest}", graph.packages[p].name);
            if let Some(&i) = index.get(&(p, path.as_str())) {
                queue.push_back((p, i));
            }
        }
    }
    let mut done: std::collections::HashMap<(PackageId, usize), (Parsed, Vec<Diagnostic>)> =
        std::collections::HashMap::new();
    while let Some((package, i)) = queue.pop_front() {
        if done.contains_key(&(package, i)) {
            continue;
        }
        let m = &graph.packages[package].modules[i];
        let (parsed, errors) = parse_one(graph, package, m);
        let mut targets = Vec::new();
        for import in &parsed.ast.imports {
            let Some(first) = import.path.first() else {
                continue;
            };
            if let Some(target) = import_package(graph, package, m.kind, first.name.as_str()) {
                let rest: Vec<&str> = import.path[1..].iter().map(|s| s.name.as_str()).collect();
                let path = format!("{}/{}", graph.packages[target].name, rest.join("/"));
                targets.push((target, path));
            }
        }
        if graph.sources.get(m.source).display.ends_with(".is") || has_macro(&parsed.ast) {
            for package in 0..graph.packages.len() {
                if index.contains_key(&(package, "i/syntax")) {
                    targets.push((package, "i/syntax".to_string()));
                }
            }
        }
        for (target, path) in targets {
            if let Some(&j) = index.get(&(target, path.as_str()))
                && !done.contains_key(&(target, j))
            {
                queue.push_back((target, j));
            }
        }
        done.insert((package, i), (parsed, errors));
    }
    let mut out = Vec::new();
    let mut diags = Vec::new();
    for (package, p) in graph.packages.iter().enumerate() {
        for i in 0..p.modules.len() {
            if let Some((parsed, errors)) = done.remove(&(package, i)) {
                out.push(parsed);
                diags.extend(errors);
            }
        }
    }
    (out, diags)
}

/// Library modules that code generation and macro expansion call by path,
/// whether or not the program imports them.
pub const CODEGEN_LIBRARY: &[&str] = &["i/fail", "i/request", "i/task", "i/syntax"];

/// Parses every module of the graph, also those that no import reaches.
pub fn parse_all(graph: &PackageGraph) -> (Vec<Parsed>, Vec<Diagnostic>) {
    let mut out = Vec::new();
    let mut diags = Vec::new();
    for (package, p) in graph.packages.iter().enumerate() {
        for m in &p.modules {
            let (parsed, errors) = parse_one(graph, package, m);
            out.push(parsed);
            diags.extend(errors);
        }
    }
    (out, diags)
}

fn import_package(
    graph: &PackageGraph,
    from: PackageId,
    kind: ModuleKind,
    first: &str,
) -> Option<PackageId> {
    let pkg = &graph.packages[from];
    if first == pkg.name {
        Some(from)
    } else if let Some((_, id)) = pkg.dependencies.iter().find(|(n, _)| n == first) {
        *id
    } else if kind == ModuleKind::Test {
        pkg.dev_dependencies
            .iter()
            .find(|(n, _)| n == first)
            .and_then(|(_, id)| *id)
    } else {
        None
    }
}

fn has_macro(ast: &ast::Module) -> bool {
    ast.items.iter().any(|item| {
        item.attributes
            .iter()
            .any(|a| a.module.is_none() && a.name.name == "macro")
    })
}

pub(crate) fn parse_one(
    graph: &PackageGraph,
    package: PackageId,
    m: &ilang_package::ModuleSource,
) -> (Parsed, Vec<Diagnostic>) {
    let source = graph.sources.get(m.source);
    let lisp = source.display.ends_with(".is");
    let (ast, mut errors) = if lisp {
        ilang_syntax::rows::from_lisp(&source.text)
    } else {
        ilang_syntax::parse::parse_module(&source.text)
    };
    let (_, more) = ilang_syntax::facts::SourceFacts::capture_module(&ast, lisp);
    errors.extend(more);
    errors.sort_by_key(|d| (d.span.start, d.span.end));
    let diags = errors
        .into_iter()
        .map(|d| Diagnostic::error(d.code.as_str(), Some(m.source), d.span, d.message))
        .collect();
    let parsed = Parsed {
        package,
        path: m.path.clone(),
        source: m.source,
        kind: m.kind,
        ast,
        scoped: None,
        compiler_generated: false,
        typed_macros: None,
    };
    (parsed, diags)
}

/// Parses, resolves, and orders the whole program. Resolution is skipped
/// when a module has a syntax error, so that one mistake is not reported
/// many times.
pub fn resolve_program(graph: &PackageGraph) -> (Option<hir::Program>, Vec<Diagnostic>) {
    let (mut parsed, mut diags) = parse(graph);
    if diags.iter().any(Diagnostic::is_error) {
        return (None, diags);
    }
    // Direct checking resolves quotes in the same form as the expansion driver.
    let mut templates = Vec::new();
    for module in &mut parsed {
        diags.extend(
            ilang_syntax::lisp::quote_lower::lower_expression_quotes(
                &mut module.ast,
                module.source.0,
                &mut templates,
            )
            .into_iter()
            .map(|d| Diagnostic::error(d.code.as_str(), Some(module.source), d.span, d.message)),
        );
    }
    let (program, more) = resolve_parsed(graph, &parsed);
    (Some(program), diags.into_iter().chain(more).collect())
}

/// Which bindings and functions a check keeps as the roots of the program:
/// the places it is run from.
#[derive(Clone, Copy, Debug)]
pub enum Roots<'a> {
    /// The program's entry and the host exports of its `[wasm].exports`.
    Program,
    /// None: a tool reads the project (its collections, its types) and runs
    /// no entry of it.
    Tools,
    /// The compiler wrappers of a macro program, by module path and name,
    /// as its host exports. They are made by the compiler: ordinary
    /// capability checks are not for them, and their whole import closure
    /// is checked for externals outside package i instead.
    Compiler(&'a [(&'a str, &'a str)]),
}

/// How the shown types give the implicit services (`Await`, `Owner`, ...).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Implicit {
    Hidden,
    /// Kept in the shown types (host-boundary 5.5 (5)).
    Shown,
}

/// What a check is for: its roots, how it shows types, and where it puts
/// the facts of the label migration.
#[derive(Clone, Copy, Debug)]
pub struct CheckOptions<'a> {
    pub roots: Roots<'a>,
    pub implicit: Implicit,
    /// Given only by `check_parsed_recording`.
    pub facts: Option<&'a syn3_facts::Facts>,
}

impl Default for CheckOptions<'_> {
    fn default() -> Self {
        CheckOptions {
            roots: Roots::Program,
            implicit: Implicit::Hidden,
            facts: None,
        }
    }
}

/// Resolve an already parsed module set. The expansion driver uses this entry
/// point after transforming syntax, keeping source identities and spans intact.
pub fn resolve_parsed(graph: &PackageGraph, parsed: &[Parsed]) -> (hir::Program, Vec<Diagnostic>) {
    resolve_parsed_with(graph, parsed, CheckOptions::default())
}

/// Resolves and orders the modules, with the capability checks of the roots.
fn resolve_parsed_with(
    graph: &PackageGraph,
    parsed: &[Parsed],
    options: CheckOptions<'_>,
) -> (hir::Program, Vec<Diagnostic>) {
    let (mut program, mut diags) = resolve::resolve(graph, parsed, options);
    order::order(&mut program, &mut diags);
    match options.roots {
        Roots::Program => capabilities::check(&program, graph, &mut diags),
        Roots::Tools => {}
        Roots::Compiler(_) => {
            let modules = (0..program.modules.len())
                .map(|i| hir::ModuleId(i as u32))
                .collect::<Vec<_>>();
            for id in
                macro_sandbox::foreign_externals(&program, graph, &modules, &program.host_exports)
            {
                let def = program.def(id);
                diags.push(Diagnostic::error(
                    code::COMPILER_CAPABILITY,
                    Some(program.module(id.module).source),
                    def.span,
                    "a macro program cannot execute an external declaration outside package i",
                ));
            }
        }
    }
    (program, diags)
}

/// Resolves and type-checks the parsed modules with these options.
fn check_parsed_with(
    graph: &PackageGraph,
    parsed: &[Parsed],
    options: CheckOptions<'_>,
) -> Checked {
    let (program, diags) = resolve_parsed_with(graph, parsed, options);
    check_resolved_with(graph, Some(program), diags, &[], options)
}

/// Resolve a compiler-owned program from the exact import closure of a macro
/// module. The supplied entries are compiler-generated wrappers: they expose
/// host-compatible Syntax values and install the allowed compiler services
/// ([`Roots::Compiler`]).
pub fn check_compiler_exports(
    graph: &PackageGraph,
    parsed: &[Parsed],
    entries: &[(&str, &str)],
) -> Checked {
    let options = CheckOptions {
        roots: Roots::Compiler(entries),
        ..CheckOptions::default()
    };
    let mut checked = check_parsed_with(graph, parsed, options);
    let Some((program, typed)) = checked.typed() else {
        return checked;
    };
    let requests: Vec<Diagnostic> = program
        .host_exports
        .iter()
        .filter(|entry| {
            typed
                .entry_services
                .get(entry)
                .is_some_and(|services| !services.is_empty())
        })
        .map(|&entry| {
            Diagnostic::error(
                code::COMPILER_CAPABILITY,
                Some(program.module(entry.module).source),
                program.def(entry).span,
                "a compiler wrapper must install its allowed services and cannot request a host service",
            )
        })
        .collect();
    checked.diags.extend(requests);
    checked
}

/// The result of `check`: how far it went, and the diagnostics.
pub struct Checked {
    pub outcome: Outcome,
    pub diags: Vec<Diagnostic>,
}

/// How far a check went, with what it made.
pub enum Outcome {
    /// A module has a syntax error, so nothing was resolved.
    Unresolved,
    /// Resolved, with no types: resolution found an error.
    Resolved(hir::Program),
    /// Resolved and type checked. The types may come with errors.
    Typed(hir::Program, Box<types::Typed>),
}

impl Outcome {
    pub fn program(&self) -> Option<&hir::Program> {
        match self {
            Outcome::Unresolved => None,
            Outcome::Resolved(program) | Outcome::Typed(program, _) => Some(program),
        }
    }
    pub fn program_mut(&mut self) -> Option<&mut hir::Program> {
        match self {
            Outcome::Unresolved => None,
            Outcome::Resolved(program) | Outcome::Typed(program, _) => Some(program),
        }
    }
    pub fn types(&self) -> Option<&types::Typed> {
        match self {
            Outcome::Typed(_, types) => Some(types),
            Outcome::Unresolved | Outcome::Resolved(_) => None,
        }
    }
    /// The program and its types, when both are there.
    pub fn typed(&self) -> Option<(&hir::Program, &types::Typed)> {
        match self {
            Outcome::Typed(program, types) => Some((program, types)),
            Outcome::Unresolved | Outcome::Resolved(_) => None,
        }
    }
    pub fn into_program(self) -> Option<hir::Program> {
        match self {
            Outcome::Unresolved => None,
            Outcome::Resolved(program) | Outcome::Typed(program, _) => Some(program),
        }
    }
    pub fn into_types(self) -> Option<types::Typed> {
        self.into_typed().map(|(_, types)| types)
    }
    pub fn into_typed(self) -> Option<(hir::Program, types::Typed)> {
        match self {
            Outcome::Typed(program, types) => Some((program, *types)),
            Outcome::Unresolved | Outcome::Resolved(_) => None,
        }
    }
}

impl Checked {
    pub fn program(&self) -> Option<&hir::Program> {
        self.outcome.program()
    }
    pub fn program_mut(&mut self) -> Option<&mut hir::Program> {
        self.outcome.program_mut()
    }
    pub fn types(&self) -> Option<&types::Typed> {
        self.outcome.types()
    }
    pub fn typed(&self) -> Option<(&hir::Program, &types::Typed)> {
        self.outcome.typed()
    }
    pub fn into_program(self) -> Option<hir::Program> {
        self.outcome.into_program()
    }
    pub fn into_types(self) -> Option<types::Typed> {
        self.outcome.into_types()
    }
    pub fn into_typed(self) -> Option<(hir::Program, types::Typed)> {
        self.outcome.into_typed()
    }
}

/// Parses, resolves, orders, and type checks the whole program. Types are
/// only inferred when resolution found no errors, so that one mistake is
/// not reported many times.
pub fn check(graph: &PackageGraph) -> Checked {
    let (program, diags) = resolve_program(graph);
    check_resolved_with(graph, program, diags, &[], CheckOptions::default())
}

/// Resolve and type-check the parsed modules after syntax expansion.
pub fn check_parsed(graph: &PackageGraph, parsed: &[Parsed]) -> Checked {
    check_parsed_with(graph, parsed, CheckOptions::default())
}

/// `check_parsed`, and the facts of the label migration
/// (`migrate-syntax3-labels`) that the check found, in the order found.
pub fn check_parsed_recording(
    graph: &PackageGraph,
    parsed: &[Parsed],
) -> (Checked, Vec<syn3_facts::Fact>) {
    let facts = syn3_facts::Facts::default();
    let options = CheckOptions {
        facts: Some(&facts),
        ..CheckOptions::default()
    };
    let checked = check_parsed_with(graph, parsed, options);
    (checked, facts.into_inner())
}

/// `check_parsed`, keeping the implicit services (`Await`, `Owner`, ...)
/// in the shown types instead of hiding them (host-boundary 5.5 (5)).
pub fn check_parsed_keeping_needs(graph: &PackageGraph, parsed: &[Parsed]) -> Checked {
    let options = CheckOptions {
        implicit: Implicit::Shown,
        ..CheckOptions::default()
    };
    check_parsed_with(graph, parsed, options)
}

/// Resolve and infer a project for collection discovery, without selecting
/// configured program entries or host exports as tool execution roots.
pub fn check_parsed_for_tools(graph: &PackageGraph, parsed: &[Parsed]) -> Checked {
    let options = CheckOptions {
        roots: Roots::Tools,
        ..CheckOptions::default()
    };
    check_parsed_with(graph, parsed, options)
}

/// Type-checks a program of [`resolve_parsed`] with these targets as roots.
pub fn check_resolved_selected(
    graph: &PackageGraph,
    program: hir::Program,
    diags: Vec<Diagnostic>,
    selected: &[(hir::DefId, bool)],
) -> Checked {
    check_resolved_with(
        graph,
        Some(program),
        diags,
        selected,
        CheckOptions::default(),
    )
}

fn check_resolved_with(
    graph: &PackageGraph,
    program: Option<hir::Program>,
    mut diags: Vec<Diagnostic>,
    selected: &[(hir::DefId, bool)],
    options: CheckOptions<'_>,
) -> Checked {
    // Compiler wrappers are checked by macro_sandbox in `resolve_parsed_with`.
    // Their module initializers may construct shape dispatchers from
    // compiler functions.
    if !matches!(options.roots, Roots::Compiler(_))
        && let Some(p) = &program
    {
        let targets: Vec<_> = selected.iter().map(|(target, _)| *target).collect();
        capabilities::check_selected(p, graph, &targets, &mut diags);
    }
    let outcome = match program {
        None => Outcome::Unresolved,
        Some(mut p) if !diags.iter().any(Diagnostic::is_error) => {
            let (typed, more) = types::check_recording(&p, &graph.sources, selected, options);
            diags.extend(more);
            typed_macro::apply(&mut p, &typed);
            map_expansion_diagnostics(&p, &graph.sources, &mut diags);
            Outcome::Typed(p, Box::new(typed))
        }
        Some(p) => {
            map_expansion_diagnostics(&p, &graph.sources, &mut diags);
            Outcome::Resolved(p)
        }
    };
    Checked { outcome, diags }
}

/// Validate a consumer-selected entry after the project has been checked.
/// The returned type data includes the selected entry's inferred services.
pub fn check_selected(
    graph: &PackageGraph,
    program: &mut hir::Program,
    target: hir::DefId,
    require_unit: bool,
) -> (types::Typed, Vec<Diagnostic>) {
    check_selected_many(graph, program, &[(target, require_unit)])
}

pub fn check_selected_many(
    graph: &PackageGraph,
    program: &mut hir::Program,
    selected: &[(hir::DefId, bool)],
) -> (types::Typed, Vec<Diagnostic>) {
    let (typed, mut diags) = types::check_selected(program, &graph.sources, selected);
    typed_macro::restore(program);
    typed_macro::apply(program, &typed);
    let targets: Vec<_> = selected.iter().map(|(target, _)| *target).collect();
    capabilities::check_selected(program, graph, &targets, &mut diags);
    map_expansion_diagnostics(program, &graph.sources, &mut diags);
    (typed, diags)
}

/// Map diagnostics from the checker's virtual expansion text to written
/// source. Warnings from templates are not emitted.
#[allow(
    clippy::expect_used,
    reason = "not yet total: a rule the types do not carry yet"
)]
pub fn map_expansion_diagnostics(
    program: &hir::Program,
    sources: &ilang_package::Sources,
    diags: &mut Vec<Diagnostic>,
) {
    diags.retain_mut(|d| {
        let Some(source) = d.source else { return true };
        let Some(index) = program.modules.iter().position(|m| m.source == source) else {
            return true;
        };
        let Some(origin) = program.origin(hir::ModuleId(index as u32), d.span) else {
            return true;
        };
        if origin.template.is_some() && d.severity == ilang_package::Severity::Warning {
            return false;
        }
        if let Some((template_source, template_span)) = origin.template {
            let virtual_text = &sources.get(source).text;
            let expanded = virtual_text
                .get(d.span.start as usize..d.span.end as usize)
                .expect("diagnostic span is inside expanded source");
            let name = origin
                .expansion
                .call_chain
                .last()
                .map_or("macro", |call| call.macro_name.as_str());
            d.message
                .push_str(&format!(" (in the expansion of `{name}`: `{expanded}`)"));
            d.related.push(ilang_package::DiagnosticNote {
                source: template_source,
                span: template_span,
                message: "expanded from this template".into(),
            });
            for call in origin.expansion.call_chain.iter().skip(1) {
                d.related.push(ilang_package::DiagnosticNote {
                    source: SourceId(call.syntax.scope().module),
                    span: call.syntax.span(),
                    message: format!("in the expansion of `{}`", call.macro_name),
                });
            }
        }
        d.source = Some(origin.source);
        d.span = origin.span;
        true
    });
}
