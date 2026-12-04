//! Facts for the resolver-aware label migration: the checker records, while it
//! resolves and type checks,
//! the written places that `migrate-syntax3-labels` rewrites. A check
//! records them only when it is given a [`Facts`] (`check_parsed_recording`);
//! the facts never change what is checked.

use crate::hir::{Expr, ExprKind, Stmt, ValueRef};
use ilang_syntax::span::Span;
use std::sync::Mutex;

/// An argument as written: the span of its label, when it has one, and of
/// its value, and whether the value is a direct value.
#[derive(Clone, Debug)]
pub struct ArgFact {
    pub label: Option<Span>,
    pub value: Span,
    pub direct: bool,
}

/// The written file the spans of a fact are in: its shown path and its
/// length. A fact from a checker run on other text (such as a macro
/// sandbox) is recognised by the length.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct File {
    pub shown: String,
    pub len: u32,
}

impl File {
    pub fn of(sources: &ilang_package::Sources, source: ilang_package::SourceId) -> File {
        let f = sources.get(source);
        File {
            shown: f.display.clone(),
            len: f.text.len() as u32,
        }
    }
}

#[derive(Clone, Debug)]
pub enum Fact {
    /// A call of a function that is not a constructor with an argument by
    /// label, or a call of a constructor. `params` are the labels of the
    /// parameters (the field labels of a constructor); `to[i]` is the
    /// parameter of the argument `i`, counting the left side of `|>`
    /// (`first`) as argument 0.
    Call {
        file: File,
        span: Span,
        callee: Span,
        callee_direct: bool,
        ctor: bool,
        first: Option<(Span, bool)>,
        args: Vec<ArgFact>,
        params: Vec<Option<String>>,
        to: Vec<usize>,
    },
    /// A part of a constructor pattern matched to the field `label` by
    /// label, whose top is a name or `name: T`.
    PatternPart {
        file: File,
        span: Span,
        label: String,
    },
    /// A label of a parameter of a function type: from the start of the
    /// label to the start of the type.
    FnTypeLabel { file: File, label: Span, ty: Span },
}

/// The facts of one check, in the order they were found. The resolver and
/// the type checker are given it by reference, and the deep pass of the
/// resolver runs on a thread of its own, so it is behind a lock.
#[derive(Debug, Default)]
pub struct Facts(Mutex<Vec<Fact>>);

impl Facts {
    pub fn record(&self, f: Fact) {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .push(f);
    }

    /// The facts, in the order they were recorded.
    pub fn into_inner(self) -> Vec<Fact> {
        self.0
            .into_inner()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

/// An expression made without running any code.
pub fn direct(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::String(_)
        | ExprKind::Name(_)
        | ExprKind::Fn(_) => true,
        ExprKind::Unary { expr, .. } => {
            matches!(expr.kind, ExprKind::Int(_) | ExprKind::Float(_)) || literal_group(expr)
        }
        ExprKind::Tuple(items) => items.iter().all(direct),
        ExprKind::List { items, rest } => items.iter().chain(rest.as_deref()).all(direct),
        ExprKind::Record { base: None, fields } => fields.iter().all(|(_, e)| direct(e)),
        ExprKind::Call { callee, args } => {
            matches!(callee.kind, ExprKind::Name(ValueRef::Ctor(_)))
                && args.iter().all(|a| direct(&a.value))
        }
        ExprKind::Block(b) => matches!(&b.stmts[..], [Stmt::Expr(e)] if direct(e)),
        _ => false,
    }
}

fn literal_group(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Int(_) | ExprKind::Float(_) => true,
        ExprKind::Block(b) => matches!(&b.stmts[..], [Stmt::Expr(e)] if literal_group(e)),
        _ => false,
    }
}
