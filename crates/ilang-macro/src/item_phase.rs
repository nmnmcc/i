//! The item phase of syntax expansion.
//!
//! One step leaves all arguments untouched until the selected outermost macro
//! has run. The scheduler installs a successful result only after parsing it.
//! Tree access is kept behind helpers so the item scheduler (`expand_items`,
//! `item_step`) can schedule expansion without inspecting item forms.
use crate::{
    body_engine::{BodyEngine, Error, item_arguments},
    body_walk::{self, Hook, Local},
    prepare::MacroPosition,
    session::{DefinitionResolver, Transaction},
};
use ilang_syntax::ast::{
    Attribute, DItem, Export, Expr, ExprKind, Ident, Item, ItemKind, Module, Pattern, Type,
};
use ilang_syntax::lisp::{
    Datum, DatumKind,
    expansion::MacroArgument,
    scoped::ScopedSource,
    syntax::{Node, Syntax},
};
use ilang_syntax::span::Span;

/// A step either finishes an ordinary item or replaces it with the returned
/// items. `retained` is the written type definition: a macro on a type
/// definition adds items beside it and never replaces it.
pub enum Step {
    Finished(Item),
    Expanded {
        retained: Option<Item>,
        items: Vec<Item>,
        transactions: Vec<Transaction>,
    },
}

impl BodyEngine<'_> {
    fn item_syntax(&self, item: &Item) -> Syntax {
        self.item_root(item).0
    }

    /// Expands one outer item call, or one outer attribute call. A written type
    /// stays in the module; other attributed items are replaced by the result.
    #[allow(
        clippy::expect_used,
        clippy::panic,
        clippy::unreachable,
        reason = "not yet total: an attributed item must encode as an attribute wrapper; source span overflow"
    )]
    pub fn item_step(
        &mut self,
        mut item: Item,
        definitions: &dyn Definitions,
    ) -> Result<Step, Error> {
        for (index, attribute) in item.attributes.iter().enumerate() {
            if builtin(attribute) {
                continue;
            }
            if let Some(mac) = self.resolve(
                attribute.module.as_ref(),
                &attribute.name,
                &self.item_locals,
                0,
            ) {
                if let Some(previous) = item.attributes[..index].iter().find(|a| builtin(a)) {
                    return Err(Error::InvalidItem(
                        previous.span.0,
                        "a built-in attribute cannot precede a macro".into(),
                    ));
                }
                if index != 0 {
                    return Err(Error::InvalidItem(
                        item.attributes[0].span.0,
                        "an attribute before a macro must itself name a macro".into(),
                    ));
                }
                let written = self.item_syntax(&item);
                let inner = match written.node() {
                    Node::Round(parts) if matches!(parts.as_slice(), [at, _, _] if matches!(at.node(), Node::Symbol(s) if s == "@")) => {
                        parts[2].clone()
                    }
                    _ => panic!("an attributed item must encode as an attribute wrapper"),
                };
                let args = self.attribute_arguments(attribute);
                let call = self.atom(&attribute.name);
                let original_names = item_names(&item);
                let is_type = matches!(item.kind, ItemKind::TypeDef(_));
                let (result, budget, transactions) = self.execute(
                    &mac,
                    args,
                    &call,
                    attribute.span.0,
                    Some(inner.clone()),
                    MacroPosition::Item,
                )?;
                ilang_host::syntax::charge_tree(&budget, &result, true).map_err(|error| {
                    Error::Resource {
                        error: error.into(),
                        macro_name: mac.definition.name.clone(),
                        call: call.clone(),
                        invocation_span: attribute.span.0,
                    }
                })?;
                let result =
                    ilang_syntax::lisp::definitions::freshen_duplicate_heads(&result, || {
                        definitions.fresh_answer()
                    });
                let start =
                    u32::try_from(self.scoped.text().len() + 1).expect("source span overflow");
                let mut items = self
                    .scoped
                    .items_metered(&result, &call, |work, words| {
                        budget.charge(work, words).map_err(|e| Box::new(e) as _)
                    })
                    .map_err(|error| {
                        crate::body_engine::metered_error(
                            error,
                            &mac.definition.name,
                            &call,
                            attribute.span.0,
                        )
                    })?;
                let end = u32::try_from(self.scoped.text().len()).expect("source span overflow");
                self.scoped.inherit_call_chain(
                    Span::new(start, end),
                    attribute.span.0,
                    &mac.definition.name,
                );
                reject_macro_definitions(&items)?;
                if !is_type
                    && !item.doc.is_empty()
                    && let Some(first) = items.iter_mut().find(|out| {
                        item_names(out)
                            .iter()
                            .any(|name| original_names.contains(name))
                    })
                    && first.doc.is_empty()
                {
                    first.doc.clone_from(&item.doc);
                }
                let retained = if is_type {
                    let root_span = self.item_root(&item).1;
                    let inner_span = self.scoped.child_span(root_span, 2).unwrap_or(inner.span());
                    self.scoped
                        .set_item_override(item.span.0, inner.clone(), inner_span);
                    self.item_overrides.insert(item.span.0, (inner, inner_span));
                    item.attributes.remove(index);
                    Some(item)
                } else {
                    None
                };
                return Ok(Step::Expanded {
                    retained,
                    items,
                    transactions,
                });
            }
        }
        if let ItemKind::Macro { module, name, args } = &item.kind {
            if let Some(mac) = self.resolve(module.as_ref(), name, &self.item_locals, 0) {
                let args = self.item_call_arguments(args);
                let call = self.item_syntax(&item);
                let (result, budget, transactions) =
                    self.execute(&mac, args, &call, item.span.0, None, MacroPosition::Item)?;
                ilang_host::syntax::charge_tree(&budget, &result, true).map_err(|error| {
                    Error::Resource {
                        error: error.into(),
                        macro_name: mac.definition.name.clone(),
                        call: call.clone(),
                        invocation_span: item.span.0,
                    }
                })?;
                let result =
                    ilang_syntax::lisp::definitions::freshen_duplicate_heads(&result, || {
                        definitions.fresh_answer()
                    });
                let start =
                    u32::try_from(self.scoped.text().len() + 1).expect("source span overflow");
                let items = self
                    .scoped
                    .items_metered(&result, &call, |work, words| {
                        budget.charge(work, words).map_err(|e| Box::new(e) as _)
                    })
                    .map_err(|error| {
                        crate::body_engine::metered_error(
                            error,
                            &mac.definition.name,
                            &call,
                            item.span.0,
                        )
                    })?;
                let end = u32::try_from(self.scoped.text().len()).expect("source span overflow");
                self.scoped.inherit_call_chain(
                    Span::new(start, end),
                    item.span.0,
                    &mac.definition.name,
                );
                reject_macro_definitions(&items)?;
                return Ok(Step::Expanded {
                    retained: None,
                    items,
                    transactions,
                });
            }
            return Err(Error::InvalidItem(
                item.span.0,
                "an item call must name a macro".into(),
            ));
        }
        if matches!(item.kind, ItemKind::TypeDef(_)) {
            let (root, root_span) = self.item_root(&item);
            let start = self.item_replacements.len();
            let ItemKind::TypeDef(definition) = &mut item.kind else {
                unreachable!()
            };
            body_walk::type_definition(definition, self)?;
            if self.item_replacements.len() != start {
                let replacements = &self.item_replacements[start..];
                for (_, target, budget) in replacements {
                    ilang_host::syntax::charge_tree(budget, &root, true).map_err(|error| {
                        Error::Resource {
                            error: error.into(),
                            macro_name: "type macro".into(),
                            call: root.clone(),
                            invocation_span: item.span.0,
                        }
                    })?;
                    let output = &self
                        .scoped
                        .origin(*target)
                        .expect("expanded type has an origin")
                        .syntax;
                    ilang_host::syntax::charge_tree(budget, output, true).map_err(|error| {
                        Error::Resource {
                            error: error.into(),
                            macro_name: "type macro".into(),
                            call: root.clone(),
                            invocation_span: item.span.0,
                        }
                    })?;
                }
                let spans = replacements
                    .iter()
                    .map(|(old, new, _)| (*old, *new))
                    .collect::<Vec<_>>();
                let rewritten = self.scoped.rewrite_occurrences(&root, root_span, &spans);
                self.scoped
                    .set_item_override(item.span.0, rewritten.clone(), root_span);
                self.item_overrides
                    .insert(item.span.0, (rewritten, root_span));
                self.item_replacements.truncate(start);
            }
        }
        Ok(Step::Finished(item))
    }
}

use ilang_host::syntax::{DefinitionAbort, DefinitionReply};
use ilang_syntax::lisp::definition_schedule::Mode;
use ilang_syntax::lisp::syntax::Scope;
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

/// An identity is independent of a fresh answer's parameter identities.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct DefinitionIdentity {
    pub source: u32,
    pub scope: Scope,
    pub name: String,
    pub span: Span,
    pub builtin: bool,
}

/// A frozen view passed to a fresh macro run. `ready` is parallel to the
/// module's items and marks type definitions whose item-phase expansion ended.
#[derive(Clone)]
pub struct Snapshot {
    pub module: Module,
    pub ready: Vec<bool>,
    pub scoped: ScopedSource,
    pub source: u32,
    pub other_runs: bool,
    pub active: Option<usize>,
    pub epoch: u64,
    pub item_overrides: std::collections::HashMap<Span, (Syntax, Span)>,
}

pub struct Resolution {
    pub reply: DefinitionReply,
    /// A successful early answer is audited after all items are committed.
    pub audit: Option<DefinitionIdentity>,
}

/// Implemented by the package-graph definition lookup. A resolver receives
/// both the query while the invocation mark is present and the query after
/// that mark is flipped. It must use the same budget as the macro run.
pub trait Definitions: Send + Sync {
    fn fresh_answer(&self) -> u64;
    fn prepare(&self, _snapshot: &Snapshot) {}
    fn resolve(
        &self,
        snapshot: &Snapshot,
        in_run: &Syntax,
        result: &Syntax,
        mode: Mode,
        mark: u64,
        budget: &ilang_host::macro_budget::MacroBudget,
    ) -> Resolution;
}

#[derive(Debug)]
pub enum PhaseError {
    Step(Error),
    Waiting(Vec<Syntax>),
    Changed {
        query: Syntax,
        before: Box<DefinitionIdentity>,
        after: Option<Box<DefinitionIdentity>>,
    },
}

struct Slot {
    id: u64,
    item: Arc<Item>,
    ready: bool,
    depth: u16,
    root: Span,
    path: Vec<u32>,
}
/// Notes of successful item runs before a later phase failure.
#[derive(Clone, Debug)]
pub struct PhaseNote {
    pub mark: u64,
    pub origin: crate::session::ItemOrigin,
    pub message: String,
}
struct Audit {
    in_run: Syntax,
    result: Syntax,
    mark: u64,
    identity: DefinitionIdentity,
}

/// Expands a module's item phase with fresh attempts. The callback implements
/// hygienic package lookup; this driver enforces retry, ordering and atomicity.
/// Later phases consume transactions only after this function succeeds.
pub fn expand_items(
    engine: &mut BodyEngine<'_>,
    module: &mut Module,
    definitions: Arc<dyn Definitions>,
) -> Result<Vec<Transaction>, PhaseError> {
    ilang_syntax::deep::deep(|| expand_items_here(engine, module, definitions))
}

fn expand_items_here(
    engine: &mut BodyEngine<'_>,
    module: &mut Module,
    definitions: Arc<dyn Definitions>,
) -> Result<Vec<Transaction>, PhaseError> {
    engine.clear_failure_source();
    engine.phase_notes.clear();
    let original_source = engine.scoped.clone();
    let original_resolver = engine.resolver.clone();
    let original_transactions = engine.transactions.len();
    let original_overrides = engine.item_overrides.clone();
    let original_replacements = engine.item_replacements.clone();
    let result = expand_items_inner(engine, module, definitions);
    engine.resolver = original_resolver;
    if result.is_ok() {
        engine.phase_notes.clear();
    }
    if result.is_err() {
        if engine.failure_scoped().is_none() {
            engine.save_failure_source();
        }
        engine.scoped = original_source;
        engine.transactions.truncate(original_transactions);
        engine.item_overrides = original_overrides;
        engine.item_replacements = original_replacements;
    }
    result
}

#[allow(
    clippy::expect_used,
    reason = "not yet total: item snapshot epoch exhausted; definition audit lock poisoned"
)]
fn expand_items_inner(
    engine: &mut BodyEngine<'_>,
    module: &mut Module,
    definitions: Arc<dyn Definitions>,
) -> Result<Vec<Transaction>, PhaseError> {
    let mut slots: Vec<Slot> = module
        .items
        .iter()
        .cloned()
        .enumerate()
        .map(|(id, item)| Slot {
            id: id as u64,
            root: item.span.0,
            path: vec![id as u32],
            item: Arc::new(item),
            ready: false,
            depth: 0,
        })
        .collect();
    for slot in &mut slots {
        slot.ready = type_ready(engine, &slot.item)?;
    }
    let mut next_id = slots.len() as u64;
    let mut pending: VecDeque<u64> = slots.iter().map(|s| s.id).collect();
    let mut mode = Mode::Normal;
    let mut deferred = 0usize;
    let mut waits: Vec<(u64, Syntax)> = Vec::new();
    let mut audits = Vec::new();
    let mut epoch = 0u64;
    let mut transactions = Vec::new();
    while let Some(id) = pending.pop_front() {
        let index = slots
            .iter()
            .position(|s| s.id == id)
            .expect("pending item remains in module");
        engine.item_locals = generated_values(engine, &slots);
        if item_is_finished_without_run(engine, &slots[index].item, slots[index].ready) {
            slots[index].ready = true;
            waits.retain(|(waiting, _)| *waiting != id);
            deferred = 0;
            mode = Mode::Normal;
            continue;
        }
        // Freeze the items by sharing their immutable trees. Most item macros
        // never query definitions, so materialize the lookup module only when
        // the run asks for it, while retaining exactly this attempt's view.
        let current = Module {
            doc: module.doc.clone(),
            imports: module.imports.clone(),
            exports: module.exports.clone(),
            items: Vec::new(),
        };
        let items: Vec<_> = slots.iter().map(|s| s.item.clone()).collect();
        let ready: Vec<_> = slots.iter().map(|s| s.ready).collect();
        // One copy of the source map serves both this attempt's frozen
        // definition view and the rollback of a deferred or failed attempt.
        let frozen = Arc::new(engine.scoped.clone());
        let scoped = frozen.clone();
        let source = engine.source.0;
        let other_runs = !pending.is_empty();
        let snapshot_epoch = epoch;
        let item_overrides = engine.item_overrides.clone();
        let snapshot = std::sync::OnceLock::new();
        epoch = epoch.checked_add(1).expect("item snapshot epoch exhausted");
        let collected = Arc::new(Mutex::new(Vec::<Audit>::new()));
        let seen = collected.clone();
        let defs = definitions.clone();
        engine.resolver = Arc::new(move |query, mark, budget| {
            let result_query = query.flip_mark(mark);
            let snapshot = snapshot.get_or_init(|| {
                let mut module = current.clone();
                module.items = items.iter().map(|item| item.as_ref().clone()).collect();
                let snapshot = Snapshot {
                    module,
                    ready: ready.clone(),
                    scoped: scoped.as_ref().clone(),
                    source,
                    other_runs,
                    active: Some(index),
                    epoch: snapshot_epoch,
                    item_overrides: item_overrides.clone(),
                };
                defs.prepare(&snapshot);
                snapshot
            });
            let resolution = defs.resolve(snapshot, query, &result_query, mode, mark, budget);
            if let Some(identity) = resolution.audit {
                seen.lock()
                    .expect("definition audit lock poisoned")
                    .push(Audit {
                        in_run: query.clone(),
                        result: result_query,
                        mark,
                        identity,
                    });
            }
            resolution.reply
        });
        let original_origin = crate::session::ItemOrigin {
            source: engine.source.0,
            call: slots[index].root,
            path: slots[index].path.clone(),
        };
        let old_scoped = frozen;
        let old_transactions = engine.transactions.len();
        let old_overrides = engine.item_overrides.clone();
        let old_replacements = engine.item_replacements.clone();
        let attempt = engine.item_step(slots[index].item.as_ref().clone(), definitions.as_ref());
        match attempt {
            Ok(step) => {
                waits.retain(|(waiting, _)| *waiting != id);
                deferred = 0;
                mode = Mode::Normal;
                audits.extend(
                    collected
                        .lock()
                        .expect("definition audit lock poisoned")
                        .drain(..),
                );
                match step {
                    Step::Finished(item) => {
                        slots[index].item = Arc::new(item);
                        slots[index].ready = true;
                    }
                    Step::Expanded {
                        retained,
                        items,
                        transactions: effects,
                    } => {
                        let depth = slots[index]
                            .depth
                            .checked_add(1)
                            .expect("expansion depth overflow");
                        if depth > 256 {
                            return Err(PhaseError::Step(Error::Depth(slots[index].item.span.0)));
                        }
                        let mut replacements = Vec::new();
                        let root = slots[index].root;
                        let parent_path = slots[index].path.clone();
                        if let Some(item) = retained {
                            let ready = type_ready(engine, &item)?;
                            replacements.push(Slot {
                                id: next_id,
                                item: Arc::new(item),
                                ready,
                                depth,
                                root,
                                path: {
                                    let mut path = parent_path.clone();
                                    path.push(replacements.len() as u32);
                                    path
                                },
                            });
                            next_id += 1;
                        }
                        for item in items {
                            let ready = type_ready(engine, &item)?;
                            replacements.push(Slot {
                                id: next_id,
                                item: Arc::new(item),
                                ready,
                                depth,
                                root,
                                path: {
                                    let mut path = parent_path.clone();
                                    path.push(replacements.len() as u32);
                                    path
                                },
                            });
                            next_id += 1;
                        }
                        let new_ids: Vec<_> = replacements.iter().map(|s| s.id).collect();
                        slots.splice(index..=index, replacements);
                        for id in new_ids.into_iter().rev() {
                            pending.push_front(id);
                        }
                        transactions.extend(effects.into_iter().map(|mut transaction| {
                            let origin = crate::session::ItemOrigin {
                                source: engine.source.0,
                                call: root,
                                path: parent_path.clone(),
                            };
                            engine
                                .phase_notes
                                .extend(transaction.notes.iter().map(|message| PhaseNote {
                                    mark: transaction.mark,
                                    origin: origin.clone(),
                                    message: message.clone(),
                                }));
                            transaction.item_origin = Some(origin);
                            transaction
                        }));
                    }
                }
                for mut transaction in engine.transactions.drain(old_transactions..) {
                    engine
                        .phase_notes
                        .extend(transaction.notes.iter().map(|message| PhaseNote {
                            mark: transaction.mark,
                            origin: original_origin.clone(),
                            message: message.clone(),
                        }));
                    transaction.item_origin = Some(original_origin.clone());
                    transactions.push(transaction);
                }
            }
            Err(Error::Run {
                failure: crate::session::Failure::Aborted(DefinitionAbort::Deferred { at }),
                ..
            }) => {
                engine.scoped = Arc::unwrap_or_clone(old_scoped);
                engine.item_overrides = old_overrides;
                engine.item_replacements = old_replacements;
                engine.transactions.truncate(old_transactions);
                waits.retain(|(waiting, _)| *waiting != id);
                waits.push((id, at));
                pending.push_back(id);
                deferred += 1;
                if deferred == pending.len() {
                    if mode == Mode::Normal {
                        mode = Mode::Fallback;
                        deferred = 0;
                    } else {
                        return Err(PhaseError::Waiting(
                            pending
                                .iter()
                                .map(|id| {
                                    waits
                                        .iter()
                                        .find(|(waiting, _)| waiting == id)
                                        .expect("every pending item was deferred")
                                        .1
                                        .clone()
                                })
                                .collect(),
                        ));
                    }
                }
            }
            Err(error) => {
                engine.save_failure_source();
                engine.scoped = Arc::unwrap_or_clone(old_scoped);
                engine.item_overrides = old_overrides;
                engine.item_replacements = old_replacements;
                engine.transactions.truncate(old_transactions);
                return Err(PhaseError::Step(error));
            }
        }
    }
    let mut completed = Module {
        doc: module.doc.clone(),
        imports: module.imports.clone(),
        exports: module.exports.clone(),
        items: slots
            .into_iter()
            .map(|s| Arc::unwrap_or_clone(s.item))
            .collect(),
    };
    commit_exports(
        &mut completed,
        &transactions,
        engine.source.0,
        &engine.scoped,
    )?;
    let snapshot = Snapshot {
        module: completed.clone(),
        ready: vec![true; completed.items.len()],
        scoped: engine.scoped.clone(),
        source: engine.source.0,
        other_runs: false,
        active: None,
        epoch,
        item_overrides: engine.item_overrides.clone(),
    };
    definitions.prepare(&snapshot);
    for audit in audits {
        let budget = ilang_host::macro_budget::MacroBudget::default();
        let after = definitions
            .resolve(
                &snapshot,
                &audit.in_run,
                &audit.result,
                Mode::Fallback,
                audit.mark,
                &budget,
            )
            .audit;
        if after.as_ref() != Some(&audit.identity) {
            engine.phase_notes.retain(|note| note.mark != audit.mark);
            return Err(PhaseError::Changed {
                query: audit.result,
                before: Box::new(audit.identity),
                after: after.map(Box::new),
            });
        }
    }
    *module = completed;
    Ok(transactions)
}

fn item_is_finished_without_run(engine: &BodyEngine<'_>, item: &Item, ready: bool) -> bool {
    engine.item_is_finished_without_run(item, ready)
}

/// The definition lookup of a body or typed phase. After the item barrier
/// all module definitions are ready, so body and type expansion share one
/// hygienic lookup of `module` as it is, with no retried item runs.
pub fn completed_resolver(
    definitions: Arc<dyn Definitions>,
    module: &Module,
    scoped: &ScopedSource,
    source: ilang_package::SourceId,
    item_overrides: &std::collections::HashMap<Span, (Syntax, Span)>,
) -> Arc<DefinitionResolver> {
    let snapshot = Snapshot {
        module: module.clone(),
        ready: vec![true; module.items.len()],
        scoped: scoped.clone(),
        source: source.0,
        other_runs: false,
        active: None,
        epoch: u64::MAX,
        item_overrides: item_overrides.clone(),
    };
    definitions.prepare(&snapshot);
    Arc::new(move |query, mark, budget| {
        definitions
            .resolve(
                &snapshot,
                query,
                &query.flip_mark(mark),
                Mode::Fallback,
                mark,
                budget,
            )
            .reply
    })
}

fn generated_values(engine: &BodyEngine<'_>, slots: &[Slot]) -> Vec<body_walk::Local> {
    engine.generated_values(slots.iter().map(|slot| slot.item.as_ref()))
}

pub fn builtin(attribute: &Attribute) -> bool {
    attribute.module.is_none()
        && matches!(
            attribute.name.name.as_str(),
            "external"
                | "js"
                | "host"
                | "import"
                | "runtime"
                | "deprecated"
                | "macro"
                | "main"
                | "wasm"
        )
}

/// The names that an item defines.
pub fn item_names(item: &Item) -> Vec<String> {
    match &item.kind {
        ItemKind::TypeDef(t) => vec![t.name.name.clone()],
        ItemKind::Decl { name, .. } => vec![name.name.clone()],
        ItemKind::Bind(b) => {
            let mut out = Vec::new();
            body_walk::for_each_binder(&b.pattern, |name, _| out.push(name.to_owned()));
            out
        }
        ItemKind::Macro { .. } => Vec::new(),
    }
}

/// The arguments of an attribute that are all plain strings (and at least
/// one): these are passed as literal texts,
/// with no look at what made them.
fn plain_strings(args: &[DItem]) -> Option<Vec<(&str, Span)>> {
    if args.is_empty() {
        return None;
    }
    args.iter()
        .map(|arg| match arg {
            DItem::Pos(Expr {
                kind: ExprKind::String(text),
                span,
            }) => Some((text.as_str(), span.0)),
            _ => None,
        })
        .collect()
}

/// An expansion cannot define a macro.
pub fn reject_macro_definitions(items: &[Item]) -> Result<(), Error> {
    for item in items {
        if let Some(attribute) = item
            .attributes
            .iter()
            .find(|a| a.module.is_none() && a.name.name == "macro")
        {
            return Err(Error::InvalidItem(
                attribute.span.0,
                "an expansion cannot define a macro".into(),
            ));
        }
    }
    Ok(())
}

/// The module with the same header and no items.
pub fn header(module: &Module) -> Module {
    Module {
        doc: module.doc.clone(),
        imports: module.imports.clone(),
        exports: module.exports.clone(),
        items: Vec::new(),
    }
}

impl BodyEngine<'_> {
    pub(crate) fn attribute_arguments(&self, attribute: &Attribute) -> Vec<MacroArgument> {
        let Some(args) = &attribute.args else {
            return Vec::new();
        };
        match plain_strings(args) {
            Some(strings) => strings
                .into_iter()
                .map(|(text, span)| MacroArgument {
                    label: None,
                    syntax: Syntax::from_datum(
                        &Datum {
                            kind: DatumKind::String(text.to_owned()),
                            span,
                            docs: Vec::new(),
                        },
                        &self.scope(),
                    ),
                })
                .collect(),
            None => item_arguments(args, |e| self.node_syntax(e)),
        }
    }

    /// The arguments of an item call `[module.]name(data)`.
    pub(crate) fn item_call_arguments(&self, args: &[DItem]) -> Vec<MacroArgument> {
        item_arguments(args, |e| self.node_syntax(e))
    }

    /// The root syntax of an item: its override, what a macro made it from,
    /// or the written item encoded.
    pub(crate) fn item_root(&self, item: &Item) -> (Syntax, Span) {
        if let Some(root) = self.item_overrides.get(&item.span.0) {
            return root.clone();
        }
        (self.node_syntax(item), item.span.0)
    }

    /// Whether an item needs no run of the item phase.
    pub(crate) fn item_is_finished_without_run(&self, item: &Item, ready: bool) -> bool {
        if matches!(item.kind, ItemKind::Macro { .. }) {
            return false;
        }
        if matches!(item.kind, ItemKind::TypeDef(_)) && !ready {
            return false;
        }
        !item.attributes.iter().any(|a| {
            !builtin(a)
                && self
                    .resolve(a.module.as_ref(), &a.name, &self.item_locals, 0)
                    .is_some()
        })
    }

    /// The values that the items made by macros define: they are the locals
    /// of the item phase.
    pub(crate) fn generated_values<'i>(
        &self,
        items: impl IntoIterator<Item = &'i Item>,
    ) -> Vec<Local> {
        let mut out = Vec::new();
        for item in items {
            match &item.kind {
                ItemKind::Bind(binding) => {
                    body_walk::for_each_binder(&binding.pattern, |name, span| {
                        if self.scoped.is_generated(span) {
                            out.push(Local {
                                name: name.to_owned(),
                                span,
                                fn_only: None,
                            });
                        }
                    })
                }
                ItemKind::Decl { name, .. } if self.scoped.is_generated(name.span.0) => {
                    out.push(Local {
                        name: name.name.clone(),
                        span: name.span.0,
                        fn_only: None,
                    })
                }
                _ => {}
            }
        }
        out
    }
}

/// A written type is visible immediately, and is ready as soon as none of
/// its type positions names a macro; no macro is executed by this probe.
pub(crate) fn type_ready(engine: &mut BodyEngine<'_>, item: &Item) -> Result<bool, PhaseError> {
    let ItemKind::TypeDef(definition) = &item.kind else {
        return Ok(false);
    };
    struct Probe<'a, 'b>(&'a mut BodyEngine<'b>);
    enum Found {
        Macro,
        Error(Error),
    }
    impl Hook for Probe<'_, '_> {
        type Error = Found;
        fn is_macro(&mut self, _: &Expr, _: &[Local], _: u32) -> Result<bool, Found> {
            Ok(false)
        }
        #[allow(
            clippy::unreachable,
            reason = "not yet total: type probe does not expand expressions"
        )]
        fn expand(&mut self, _: &Expr, _: &[Local], _: u32) -> Result<Expr, Found> {
            unreachable!("type probe does not expand expressions")
        }
        fn is_type_macro(
            &mut self,
            ty: &Type,
            locals: &[Local],
            depth: u32,
        ) -> Result<bool, Found> {
            match Hook::is_type_macro(self.0, ty, locals, depth) {
                Ok(true) => Err(Found::Macro),
                Ok(false) => Ok(false),
                Err(error) => Err(Found::Error(error)),
            }
        }
        #[allow(
            clippy::unreachable,
            reason = "not yet total: type probe stops before expansion"
        )]
        fn expand_type(&mut self, _: &Type, _: &[Local], _: u32) -> Result<Type, Found> {
            unreachable!("type probe stops before expansion")
        }
        fn depth_error(&mut self, span: Span) -> Found {
            Found::Error(Error::Depth(span))
        }
        fn is_direct(&mut self, _: &Expr, _: &[Local], _: u32) -> bool {
            false
        }
    }
    match body_walk::type_definition(&mut definition.clone(), &mut Probe(engine)) {
        Ok(()) => Ok(true),
        Err(Found::Macro) => Ok(false),
        Err(Found::Error(error)) => Err(PhaseError::Step(error)),
    }
}

/// Export requests are checked only against the completed item phase. They do
/// not mutate the import graph and cannot publish a marked or foreign name.
pub(crate) fn commit_exports(
    module: &mut Module,
    transactions: &[Transaction],
    source: u32,
    scoped: &ScopedSource,
) -> Result<(), PhaseError> {
    for request in transactions
        .iter()
        .flat_map(|transaction| &transaction.requests)
    {
        let ilang_host::syntax::ItemRequest::Expose { name } = request else {
            continue;
        };
        let Node::Name(text) = name.node() else {
            return Err(PhaseError::Step(Error::InvalidItem(
                name.span(),
                "an export request needs a value name".into(),
            )));
        };
        if name.scope().module != source
            || !name.scope().marks.is_empty()
            || name.scope_identity().is_some()
        {
            return Err(PhaseError::Step(Error::InvalidItem(
                name.span(),
                "an export request needs an unmarked name in this module".into(),
            )));
        }
        if !defines_unmarked(module, text, source, scoped) {
            return Err(PhaseError::Step(Error::InvalidItem(
                name.span(),
                format!("the requested export `{text}` is not defined in this module"),
            )));
        }
        add_export(module, text, name.span());
    }
    Ok(())
}

/// Whether the module defines the value `text` with a name that no macro
/// marked.
pub fn defines_unmarked(module: &Module, text: &str, source: u32, scoped: &ScopedSource) -> bool {
    let unmarked = |span: Span| {
        scoped.origin(span).is_none_or(|origin| {
            origin.syntax.scope().module == source && origin.syntax.scope().marks.is_empty()
        })
    };
    module.items.iter().any(|item| match &item.kind {
        ItemKind::Bind(binding) => unmarked_binder(&binding.pattern, text, unmarked),
        ItemKind::Decl { name, .. } => name.name == *text && unmarked(name.span.0),
        _ => false,
    })
}

fn unmarked_binder(pattern: &Pattern, wanted: &str, unmarked: impl Fn(Span) -> bool) -> bool {
    let mut found = false;
    body_walk::for_each_binder(pattern, |text, span| {
        if text == wanted && unmarked(span) {
            found = true;
        }
    });
    found
}

/// Adds the export of a value, once.
pub fn add_export(module: &mut Module, text: &str, span: Span) {
    if !module
        .exports
        .iter()
        .any(|export| export.name.name == *text)
    {
        module.exports.push(Export {
            name: Ident::new(text, span),
            constructors: false,
            span: span.into(),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn module(source: &str) -> Module {
        let (module, errors) = ilang_syntax::parse::parse_module(source);
        assert!(errors.is_empty(), "{errors:?}");
        module
    }

    #[test]
    fn item_names_are_the_binders_and_the_defined_names() {
        let m = module("T = (Int)\nx: Int\n(a, C(k = b)) = f()\nm(1)");
        let names: Vec<_> = m.items.iter().map(item_names).collect();
        assert_eq!(names, [vec!["T"], vec!["x"], vec!["a", "b", "k"], vec![]]);
    }

    #[test]
    fn plain_string_arguments_are_told_from_a_call() {
        let m = module("@a(\"x\", \"y\")\n@b(\"x\", 1)\n@c()\n@d\n@e(k = \"x\")\nf = 1");
        let shapes: Vec<_> = m.items[0]
            .attributes
            .iter()
            .map(|a| a.args.as_deref().map(|args| plain_strings(args).is_some()))
            .collect();
        assert_eq!(
            shapes,
            [Some(true), Some(false), Some(false), None, Some(false)]
        );
        assert!(builtin(
            &module(
                // old-syntax-check: E0301
                "@main\nf = 1"
            )
            .items[0]
                .attributes[0]
        ));
        assert!(!builtin(&m.items[0].attributes[0]));
    }

    #[test]
    fn an_export_is_added_once_for_a_defined_value() {
        let mut m = module("(a)\nf = 1\ng: Int");
        let scoped = ScopedSource::new(String::new());
        assert!(defines_unmarked(&m, "f", 0, &scoped));
        assert!(defines_unmarked(&m, "g", 0, &scoped));
        assert!(!defines_unmarked(&m, "h", 0, &scoped));
        add_export(&mut m, "f", Span::default());
        add_export(&mut m, "f", Span::default());
        add_export(&mut m, "a", Span::default());
        let names: Vec<_> = m.exports.iter().map(|e| e.name.name.as_str()).collect();
        assert_eq!(names, ["a", "f"]);
        assert!(header(&m).items.is_empty());
        assert_eq!(header(&m).exports.len(), 2);
    }

    #[test]
    fn a_result_that_defines_a_macro_is_rejected() {
        let m = module("@macro\nf = (a) { a }\ng = 1");
        assert!(reject_macro_definitions(&m.items).is_err());
        assert!(reject_macro_definitions(&m.items[1..]).is_ok());
    }
}
