//! Project-wide, dependency-ordered syntax expansion.
use crate::{
    body_engine::BodyEngine,
    body_walk, collections,
    definition_world::DefinitionWorld,
    diagnostics,
    item_phase::{self, PhaseError},
    module_order,
    registry::Registry,
    session::{DefinitionResolver, Session, Transaction},
    validate,
};
use ilang_check::Parsed;
use ilang_package::{Diagnostic, PackageGraph, SourceId};
use ilang_syntax::lisp::scoped::ScopedSource;
use std::sync::Arc;

pub struct Expanded {
    pub parsed: Vec<Parsed>,
    pub diagnostics: Vec<Diagnostic>,
    pub transactions: Vec<Transaction>,
    /// Source-scoped quotation templates for a runtime test instance.
    pub templates: Vec<ilang_syntax::lisp::syntax::Syntax>,
}

impl Expanded {
    /// Lowers source quotations only after expansion has finished. The original
    /// expanded tree remains available to callers such as `i expand` until
    /// this method is called.
    pub fn lower_quotes(&mut self) {
        ilang_syntax::deep::deep(|| self.lower_quotes_here())
    }
    fn lower_quotes_here(&mut self) {
        for module in &mut self.parsed {
            self.diagnostics.extend(
                ilang_syntax::lisp::quote_lower::lower_expression_quotes(
                    &mut module.ast,
                    module.source.0,
                    &mut self.templates,
                )
                .into_iter()
                .map(|d| {
                    Diagnostic::error(d.code.as_str(), Some(module.source), d.span, d.message)
                }),
            );
        }
    }
}

/// Parses and expands each module after its dependencies. On failure the
/// diagnostics are returned without publishing partial output to the checker.
pub fn expand(graph: &mut PackageGraph) -> Result<Expanded, Vec<Diagnostic>> {
    ilang_syntax::deep::deep(|| expand_here(graph, false))
}

/// As [`expand`], but parses every module of the graph. Tools that query
/// modules the program does not import (editor completion) need this.
pub fn expand_all(graph: &mut PackageGraph) -> Result<Expanded, Vec<Diagnostic>> {
    ilang_syntax::deep::deep(|| expand_here(graph, true))
}

#[allow(
    clippy::expect_used,
    clippy::panic,
    reason = "not yet total: registry was built; definition resolver must be installed before execution"
)]
fn expand_here(graph: &mut PackageGraph, all: bool) -> Result<Expanded, Vec<Diagnostic>> {
    let (mut parsed, mut diagnostics) = if all {
        // Tools see every module outside the library plus the library's usual
        // closure; the library's test macro module is expanded only when a
        // project imports it.
        let (closure, _) = ilang_check::parse(graph);
        let kept: std::collections::HashSet<_> = closure
            .iter()
            .map(|p| (p.package, p.path.clone()))
            .collect();
        let (parsed, diagnostics) = ilang_check::parse_all(graph);
        (
            parsed
                .into_iter()
                .filter(|p| {
                    p.path != "i/test"
                        && (graph.packages[p.package].name != ilang_package::LIBRARY_NAME
                            || kept.contains(&(p.package, p.path.clone())))
                })
                .collect(),
            diagnostics,
        )
    } else {
        ilang_check::parse(graph)
    };
    if diagnostics.iter().any(Diagnostic::is_error) {
        return Err(diagnostics);
    }
    if !parsed.iter().any(|module| {
        module.ast.items.iter().any(|item| {
            item.attributes
                .iter()
                .any(|attribute| attribute.module.is_none() && attribute.name.name == "macro")
        })
    }) {
        return Ok(Expanded {
            parsed,
            diagnostics,
            transactions: Vec::new(),
            templates: Vec::new(),
        });
    }
    let order = match module_order::order(graph, &parsed) {
        Ok(order) => order,
        Err(_) => {
            diagnostics.extend(ilang_check::check_parsed(graph, &parsed).diags);
            return Err(diagnostics);
        }
    };
    let mut transactions = Vec::new();
    let mut session = Session::default();
    let next_answer = Arc::new(std::sync::atomic::AtomicU64::new(0));
    let mut definition_modules: Vec<_> = parsed.iter().cloned().map(Arc::new).collect();
    // One registry for the whole expansion. Before each phase it is brought up
    // to date with the one module the previous phase changed, which yields the
    // same index as rebuilding it from all of `parsed`.
    let mut registry: Option<Registry> = None;
    let mut changed: Option<usize> = None;
    for source in order {
        let index = parsed
            .iter()
            .position(|module| module.source == source)
            .expect("ordered module belongs to project");
        let updated = match (registry.as_mut(), changed.take()) {
            (None, _) => Registry::new(graph, &parsed).map(Some),
            (Some(registry), Some(changed)) => {
                registry.update(graph, &parsed, changed).map(|()| None)
            }
            (Some(_), None) => Ok(None),
        };
        match updated {
            Ok(Some(built)) => registry = Some(built),
            Ok(None) => {}
            Err(errors) => {
                diagnostics.extend(errors);
                return Err(diagnostics);
            }
        }
        let registry = registry.as_mut().expect("registry was built");
        // Definition queries can name the caller and its transitive imports,
        // including the modules that supplied macro templates. Freeze that
        // existing import closure rather than copying unrelated project ASTs.
        let definition_snapshot = match crate::prepare::import_indices(graph, &parsed, source) {
            Ok(indices) => indices
                .into_iter()
                .map(|i| definition_modules[i].clone())
                .collect(),
            Err(errors) => {
                diagnostics.extend(errors);
                return Err(diagnostics);
            }
        };
        let definitions = Arc::new(DefinitionWorld::new_shared(
            graph,
            definition_snapshot,
            next_answer.clone(),
        ));
        let mut ast = parsed[index].ast.clone();
        let scoped = parsed[index]
            .scoped
            .clone()
            .unwrap_or_else(|| ScopedSource::new(graph.sources.get(source).text.clone()));
        // Each attempt of the item phase puts in its own lookup (`expand_items`).
        let initial: Arc<DefinitionResolver> =
            Arc::new(|_, _, _| panic!("definition resolver must be installed before execution"));
        let mut engine = BodyEngine::new(
            graph,
            &parsed,
            registry,
            source,
            scoped,
            initial,
            &mut session,
        );
        let item_transactions =
            match item_phase::expand_items(&mut engine, &mut ast, definitions.clone()) {
                Ok(transactions) => transactions,
                Err(error) => {
                    let scoped = engine.failure_scoped().unwrap_or(&engine.scoped);
                    diagnostics.extend(map_failure(
                        source,
                        scoped,
                        engine
                            .failed_notes()
                            .iter()
                            .map(|note| {
                                Diagnostic::note(
                                    Some(SourceId(note.origin.source)),
                                    note.origin.call,
                                    note.message.clone(),
                                )
                            })
                            .collect(),
                    ));
                    diagnostics.extend(map_failure(source, scoped, phase(source, error)));
                    return Err(diagnostics);
                }
            };
        let scoped = engine.scoped.clone();
        let replacements = engine.type_replacements.clone();
        let item_overrides = engine.item_overrides.clone();
        drop(engine);
        graph.sources.set_text(source, scoped.text().to_owned());
        parsed[index].ast = ast;
        parsed[index].scoped = Some(scoped);
        if let Err(errors) = registry.update(graph, &parsed, index) {
            diagnostics.extend(errors);
            return Err(diagnostics);
        }
        let mut ast = parsed[index].ast.clone();
        let scoped = parsed[index]
            .scoped
            .clone()
            .expect("item phase installs source map");
        let resolver =
            item_phase::completed_resolver(definitions, &ast, &scoped, source, &item_overrides);
        let mut engine = BodyEngine::new(
            graph,
            &parsed,
            registry,
            source,
            scoped,
            resolver,
            &mut session,
        );
        engine.type_replacements = replacements;
        engine.item_overrides = item_overrides;
        if let Err(error) = body_walk::expressions(&mut ast, &mut engine) {
            diagnostics.extend(map_failure(
                source,
                &engine.scoped,
                notes(item_transactions.iter().chain(engine.transactions.iter())),
            ));
            diagnostics.extend(map_failure(
                source,
                &engine.scoped,
                diagnostics::body(source, error),
            ));
            return Err(diagnostics);
        }
        let scoped = engine.scoped.clone();
        let body_transactions = std::mem::take(&mut engine.transactions);
        drop(engine);
        graph.sources.set_text(source, scoped.text().to_owned());
        parsed[index].ast = ast;
        parsed[index].scoped = Some(scoped);
        definition_modules[index] = Arc::new(parsed[index].clone());
        changed = Some(index);
        diagnostics.extend(notes(
            item_transactions.iter().chain(body_transactions.iter()),
        ));
        transactions.extend(item_transactions);
        transactions.extend(body_transactions);
        if let Err(errors) = validate::module(graph, &parsed, source) {
            diagnostics.extend(errors);
            return Err(diagnostics);
        }
    }
    if parsed.iter().any(|p| {
        ilang_syntax::lisp::expansion::definitions(&p.ast, true)
            .is_ok_and(|ds| ds.iter().any(|d| d.signature.is_some()))
    }) {
        let driver = Arc::new(crate::typed::Driver::new(graph, &parsed));
        for p in &mut parsed {
            p.typed_macros = Some(driver.clone());
        }
    }
    Ok(Expanded {
        parsed,
        diagnostics,
        transactions,
        templates: Vec::new(),
    })
}
#[allow(
    clippy::expect_used,
    reason = "not yet total: a rule the types do not carry yet"
)]
fn notes<'a>(transactions: impl IntoIterator<Item = &'a Transaction>) -> Vec<Diagnostic> {
    transactions
        .into_iter()
        .flat_map(|transaction| {
            let (source, span) = transaction
                .location
                .expect("completed transaction has a call location");
            transaction
                .notes
                .iter()
                .map(move |message| Diagnostic::note(Some(source), span, message.clone()))
        })
        .collect()
}
fn phase(source: SourceId, error: PhaseError) -> Vec<Diagnostic> {
    match error {
        PhaseError::Step(error) => diagnostics::body(source, error),
        PhaseError::Waiting(queries) => queries
            .into_iter()
            .map(|query| {
                Diagnostic::error(
                    ilang_check::code::MACRO_RESERVED,
                    Some(SourceId(query.scope().module)),
                    query.span(),
                    "cyclic macro type-definition query",
                )
            })
            .collect(),
        PhaseError::Changed { query, .. } => vec![Diagnostic::error(
            ilang_check::code::MACRO_RESERVED,
            Some(SourceId(query.scope().module)),
            query.span(),
            "an early macro type-definition answer changed during expansion",
        )],
    }
}

/// A checked project and its complete, ordered collection contributions.
/// DefIds remain opaque and valid only for this checked program.
pub struct ProjectChecked {
    pub outcome: ilang_check::Outcome,
    pub diags: Vec<Diagnostic>,
    pub collections: Vec<collections::Entry>,
    /// Source-scoped quote templates for test instances of this project.
    pub templates: Vec<ilang_syntax::lisp::syntax::Syntax>,
}

impl ProjectChecked {
    pub fn program(&self) -> Option<&ilang_check::hir::Program> {
        self.outcome.program()
    }
    pub fn program_mut(&mut self) -> Option<&mut ilang_check::hir::Program> {
        self.outcome.program_mut()
    }
    pub fn types(&self) -> Option<&ilang_check::types::Typed> {
        self.outcome.types()
    }
    pub fn typed(&self) -> Option<(&ilang_check::hir::Program, &ilang_check::types::Typed)> {
        self.outcome.typed()
    }
    pub fn into_program(self) -> Option<ilang_check::hir::Program> {
        self.outcome.into_program()
    }
    pub fn into_types(self) -> Option<ilang_check::types::Typed> {
        self.outcome.into_types()
    }
    pub fn into_typed(self) -> Option<(ilang_check::hir::Program, ilang_check::types::Typed)> {
        self.outcome.into_typed()
    }
}

/// Expands and type-checks a project through the same path used by builds.
pub fn check(graph: &mut PackageGraph) -> ProjectChecked {
    check_project(graph, false)
}

/// Checks collection contributions before selecting an execution root.
pub fn check_for_tools(graph: &mut PackageGraph) -> ProjectChecked {
    check_project(graph, true)
}

/// Expands and checks a package with all targets of one test collection as roots.
#[allow(
    clippy::expect_used,
    reason = "not yet total: checked target has a type scheme"
)]
pub fn check_tests(graph: &mut PackageGraph, collection: Option<&str>) -> ProjectChecked {
    let expanded = {
        let _stage = ilang_syntax::trace::stage("expand");
        expand(graph)
    };
    match expanded {
        Ok(mut expanded) => {
            expanded.lower_quotes();
            let resolve = ilang_syntax::trace::stage("resolve");
            let (program, mut diags) = ilang_check::resolve_parsed(graph, &expanded.parsed);
            let mut entries = Vec::new();
            if !diags.iter().any(Diagnostic::is_error) {
                match collections::resolve_with_types(
                    &expanded.parsed,
                    &program,
                    None,
                    &expanded.transactions,
                ) {
                    Ok(found) => entries = found,
                    Err(errors) => diags.extend(errors),
                }
            }
            let roots: Vec<_> = entries
                .iter()
                .filter(|e| {
                    let name = format!(
                        "{}.{}",
                        program.module(e.collection.module).path,
                        program.def(e.collection).name
                    );
                    Some(name.as_str()) == collection
                })
                .map(|e| (e.target, true))
                .collect();
            drop(resolve);
            // Resolution has copied executable code into HIR. Collection lookup
            // below needs only imports and scope metadata from Parsed; typed
            // expanders retain their own immutable source snapshots. Release the
            // original item trees before inference raises its memory high-water.
            for module in &mut expanded.parsed {
                module.ast.items.clear();
            }
            let check = ilang_syntax::trace::stage("check");
            let mut checked = ilang_check::check_resolved_selected(graph, program, diags, &roots);
            drop(check);
            let ilang_check::Checked { outcome, diags } = &mut checked;
            if let Some((program, typed)) = outcome.typed()
                && !diags.iter().any(Diagnostic::is_error)
            {
                // Pre-inference collection discovery cannot validate aliases or
                // computed values. Validate all targets once their types exist.
                match collections::resolve(&expanded.parsed, program, typed, &expanded.transactions)
                {
                    Ok(found) => entries = found,
                    Err(errors) => diags.extend(errors),
                }
                for entry in &mut entries {
                    entry.signature = typed
                        .schemes
                        .get(&entry.target)
                        .expect("checked target has a type scheme")
                        .clone();
                }
            }
            if let Some(program) = checked.program() {
                ilang_check::map_expansion_diagnostics(
                    program,
                    &graph.sources,
                    &mut expanded.diagnostics,
                );
            }
            expanded.diagnostics.append(&mut checked.diags);
            ProjectChecked {
                outcome: checked.outcome,
                diags: expanded.diagnostics,
                collections: entries,
                templates: expanded.templates,
            }
        }
        Err(diagnostics) => ProjectChecked {
            outcome: ilang_check::Outcome::Unresolved,
            diags: diagnostics,
            collections: Vec::new(),
            templates: Vec::new(),
        },
    }
}

fn check_project(graph: &mut PackageGraph, tools: bool) -> ProjectChecked {
    match expand(graph) {
        Ok(mut expanded) => {
            expanded.lower_quotes();
            let mut checked = if tools {
                ilang_check::check_parsed_for_tools(graph, &expanded.parsed)
            } else {
                ilang_check::check_parsed(graph, &expanded.parsed)
            };
            let mut entries = Vec::new();
            let ilang_check::Checked { outcome, diags } = &mut checked;
            if let Some((program, typed)) = outcome.typed()
                && !diags.iter().any(Diagnostic::is_error)
            {
                match collections::resolve(&expanded.parsed, program, typed, &expanded.transactions)
                {
                    Ok(found) => entries = found,
                    Err(errors) => diags.extend(errors),
                }
            }
            if let Some(program) = checked.program() {
                ilang_check::map_expansion_diagnostics(
                    program,
                    &graph.sources,
                    &mut expanded.diagnostics,
                );
            }
            expanded.diagnostics.append(&mut checked.diags);
            ProjectChecked {
                outcome: checked.outcome,
                diags: expanded.diagnostics,
                collections: entries,
                templates: expanded.templates,
            }
        }
        Err(diagnostics) => ProjectChecked {
            outcome: ilang_check::Outcome::Unresolved,
            diags: diagnostics,
            collections: Vec::new(),
            templates: Vec::new(),
        },
    }
}

fn map_failure(
    source: SourceId,
    scoped: &ScopedSource,
    mut diagnostics: Vec<Diagnostic>,
) -> Vec<Diagnostic> {
    for diagnostic in &mut diagnostics {
        if diagnostic.source != Some(source) || !scoped.is_generated(diagnostic.span) {
            continue;
        }
        let Some(origin) = scoped.origin(diagnostic.span) else {
            // No expansion recorded this span, so it names no text of this
            // file. Keep the error, at the end of the written text, rather
            // than abort or point at text the user never wrote.
            let end = scoped.original_len();
            diagnostic.span = ilang_syntax::span::Span::new(end, end);
            diagnostic.related.push(ilang_package::DiagnosticNote {
                source,
                span: diagnostic.span,
                message: "the error lies in macro-generated code whose location was not recorded"
                    .into(),
            });
            continue;
        };
        let syntax = &origin.syntax;
        let template = syntax.scope().module != source.0 || !syntax.scope().marks.is_empty();
        if template {
            let primary = origin
                .call_chain
                .first()
                .map_or(&origin.call_site, |call| &call.syntax);
            diagnostic.related.push(ilang_package::DiagnosticNote {
                source: SourceId(syntax.scope().module),
                span: syntax.span(),
                message: "expanded from this template".into(),
            });
            diagnostic.source = Some(SourceId(primary.scope().module));
            diagnostic.span = primary.span();
        } else {
            diagnostic.source = Some(SourceId(syntax.scope().module));
            diagnostic.span = syntax.span();
        }
    }
    diagnostics
}
