//! One syntax-expansion session: fresh marks, run isolation and transactions.
use std::sync::Arc;

use ilang_host::syntax::{
    DefinitionAbort, DefinitionContext, DefinitionReply, ItemContext, ItemRequest,
};
use ilang_syntax::lisp::expansion::{MacroArgument, MacroDefinition};
use ilang_syntax::lisp::syntax::{
    ExpansionError, Syntax, SyntaxError, flip_mark_all, validate_expansion_at,
};

use crate::prepare::MacroPosition;
use crate::run::{MacroProgram, RunOutcome};

/// One successful run's effects. They are visible only after expansion and
/// output validation both succeed; the driver commits them with item phase.
pub struct Transaction {
    /// Written macro arguments and its validated result, for i expand --trace.
    pub trace: String,
    pub notes: Vec<String>,
    pub requests: Vec<ItemRequest>,
    /// Filled by the item driver after the entire result validates.
    pub item_origin: Option<ItemOrigin>,
    /// Unique invocation mark, used to discard only a run invalidated by audit.
    pub mark: u64,
    pub location: Option<(ilang_package::SourceId, ilang_syntax::span::Span)>,
}
#[derive(Clone, Debug)]
pub struct ItemOrigin {
    pub source: u32,
    pub call: ilang_syntax::span::Span,
    pub path: Vec<u32>,
}

pub struct Expanded {
    pub syntax: Syntax,
    pub transactions: Vec<Transaction>,
}

#[derive(Debug)]
pub enum Failure {
    Syntax(SyntaxError),
    /// A returned result breaks a restriction at this node, which may come
    /// from a template in another module.
    Expansion(ExpansionError),
    Aborted(DefinitionAbort),
    Stopped(ilang_host::Stop),
    Host(anyhow::Error),
}

/// A definition callback returns a fresh, unmarked answer. The session marks
/// it in the same way as arguments before it crosses into the guest. It is
/// given the mark of the run that asks (`u64`) and the run's budget.
pub type DefinitionResolver =
    dyn Fn(&Syntax, u64, &ilang_host::macro_budget::MacroBudget) -> DefinitionReply + Send + Sync;

#[derive(Default)]
pub struct Session {
    next_mark: u64,
    depth: u16,
    pub(crate) types: Option<Arc<ilang_host::syntax::TypeCallback>>,
    /// Imported macro definitions are stable after dependency-ordered expansion.
    /// Compiled code is shared across caller modules; each invocation still starts
    /// a fresh guest instance and receives its own budget and resolver.
    pub(crate) compiled:
        std::collections::HashMap<(u32, String, u8), Arc<crate::body_engine::Compiled>>,
}

impl Session {
    /// Expands one call and recursively expands its result while this run still
    /// occupies an expansion-depth frame. A retried call obtains a new mark.
    #[allow(clippy::too_many_arguments)]
    #[allow(
        clippy::expect_used,
        reason = "not yet total: macro mark space exhausted; typed answer marks"
    )]
    pub fn run(
        &mut self,
        definition: &MacroDefinition,
        arguments: &[MacroArgument],
        item: Option<Syntax>,
        call: &Syntax,
        position: MacroPosition,
        program: &MacroProgram,
        export: &str,
        templates: Arc<[Syntax]>,
        resolver: Arc<DefinitionResolver>,
        expand_result: impl FnOnce(
            &mut Self,
            Syntax,
            &ilang_host::macro_budget::MacroBudget,
        ) -> Result<Expanded, Failure>,
    ) -> Result<Expanded, Failure> {
        if self.depth == 256 {
            return Err(Failure::Syntax(SyntaxError {
                message: "macro expansion exceeds depth 256".into(),
                span: call.span(),
            }));
        }
        let budget = ilang_host::macro_budget::MacroBudget::default();
        let arguments = definition
            .arguments(arguments, item, call)
            .map_err(Failure::Syntax)?;
        let mark = self.next_mark;
        self.next_mark = mark.checked_add(1).expect("macro mark space exhausted");
        for argument in &arguments {
            ilang_host::syntax::charge_tree(&budget, argument, true).map_err(Failure::Host)?;
        }
        let marked = flip_mark_all(&arguments, mark);
        let resolver_budget = budget.clone();
        let context = Arc::new(DefinitionContext::new(move |query| {
            match resolver(query, mark, &resolver_budget) {
                DefinitionReply::Answer(answer) => {
                    if ilang_host::syntax::charge_tree(&resolver_budget, &answer, true).is_err() {
                        return DefinitionReply::CompileError {
                            message: "macro resource limit exceeded".into(),
                            at: query.clone(),
                        };
                    }
                    DefinitionReply::Answer(answer.flip_mark(mark))
                }
                other => other,
            }
        }));
        if let Some(types) = self.types.clone() {
            let cache = std::sync::Mutex::new(ilang_syntax::lisp::syntax::MarkCache::new(mark));
            context.set_types(Arc::new(move |op, args| {
                types(op, args).map(|xs| cache.lock().expect("typed answer marks").flip(&xs))
            }));
        }
        let items = (position == MacroPosition::Item)
            .then(|| Arc::new(ItemContext::new(marked.clone().into(), call.clone())));
        self.depth += 1;
        let result = (|| {
            let outcome = crate::run::invoke_with_items_budget(
                program,
                export,
                &marked,
                templates,
                context.clone(),
                items.clone(),
                budget.clone(),
            )
            .map_err(Failure::Host)?;
            let syntax = match outcome {
                RunOutcome::Returned(syntax) => syntax,
                RunOutcome::Aborted(abort) => return Err(Failure::Aborted(abort)),
                RunOutcome::Stopped(stop) => return Err(Failure::Stopped(stop)),
            };
            ilang_host::syntax::charge_tree(&budget, &syntax, true).map_err(Failure::Host)?;
            validate_expansion_at(&syntax, &marked).map_err(Failure::Expansion)?;
            let requests = items
                .as_ref()
                .map_or_else(Vec::new, |items| items.take_requests());
            for request in &requests {
                match request {
                    ItemRequest::Add {
                        collection,
                        target,
                        at,
                        ..
                    } => {
                        for tree in [collection, target, at] {
                            ilang_host::syntax::charge_tree(&budget, tree, true)
                                .map_err(Failure::Host)?;
                        }
                    }
                    ItemRequest::Expose { name } => {
                        ilang_host::syntax::charge_tree(&budget, name, true)
                            .map_err(Failure::Host)?;
                    }
                }
            }
            let (syntax, requests) =
                ilang_host::syntax::flip_output_and_requests(&syntax, &requests, mark);
            let notes = context.take_notes();
            let trace = format!(
                "{}({}) => {}",
                definition.name,
                arguments
                    .iter()
                    .map(Syntax::show)
                    .collect::<Vec<_>>()
                    .join(", "),
                syntax.show()
            );
            let mut expanded = expand_result(self, syntax, &budget)?;
            expanded.transactions.insert(
                0,
                Transaction {
                    trace,
                    notes,
                    requests,
                    item_origin: None,
                    mark,
                    location: None,
                },
            );
            Ok(expanded)
        })();
        self.depth -= 1;
        result
    }
}
