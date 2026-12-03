//! The one rule for the items after `<-`, for the two readers of the tree:
//! the parser of the normal surface and the reader of the Lisp surface
//! (§3, §6.8, §9.2). A written need, a service pattern and provided data
//! are keyed by type, so they have no labels and their order does not
//! count. In a need and a service pattern, `..` may be on any item, at most
//! once; provided data may spread more than one value, each with its own
//! keys. A need that is only a row variable is written `<- N`, and an
//! empty need or service pattern is not written.

use crate::ast::{DItem, SItem, TItem, TypeKind};
use crate::span::Span;
use crate::{Code, Diagnostic};

/// The errors of the items of the need written at `open`.
pub fn check(items: &[TItem], open: Span) -> Vec<Diagnostic> {
    let mut out = Vec::new();
    if items.is_empty() {
        let msg = "an empty need `<- ()` is not written: leave the `<-` part out";
        out.push(Diagnostic::new(Code::Unexpected, open, msg));
    }
    for item in items {
        if let TItem::Label(label, _) = item {
            let msg = "a need has no label: a service is keyed by its own type";
            out.push(Diagnostic::new(Code::Unexpected, label.span.0, msg));
        }
    }
    let rows: Vec<_> = items
        .iter()
        .filter_map(|i| match i {
            TItem::Spread(t) => Some(t),
            _ => None,
        })
        .collect();
    match rows.as_slice() {
        [row] if items.len() == 1 => {
            let name = match &row.kind {
                TypeKind::Named { name, .. } => name.name.as_str(),
                _ => "N",
            };
            let msg = format!(
                "a need that is only a row variable is written `<- {name}`, not `<- (..{name})`"
            );
            out.push(Diagnostic::new(Code::BadSpread, open, msg));
        }
        [_, _, ..] => {
            let msg = "a need has at most one row variable `..N`";
            out.push(Diagnostic::new(Code::BadSpread, open, msg));
        }
        _ => {}
    }
    out
}

/// The errors of a service pattern `<- (name : T, ..env : N)` written at
/// `open`.
pub fn check_services(items: &[SItem], open: Span) -> Vec<Diagnostic> {
    let mut out = Vec::new();
    if items.is_empty() {
        let msg = "an empty service pattern `<- ()` is not written: leave the `<-` part out";
        out.push(Diagnostic::new(Code::BadPattern, open, msg));
    }
    if let Some(second) = items.iter().filter(|i| i.rest).nth(1) {
        let msg = "a service pattern has at most one rest `..name: N`";
        out.push(Diagnostic::new(Code::BadSpread, second.name.span.0, msg));
    }
    out
}

/// The errors of the provided data `e <- ( … )`. Two spreads with one
/// key are found by the checker, which knows their types.
pub fn check_provided(items: &[DItem]) -> Vec<Diagnostic> {
    items
        .iter()
        .filter_map(|item| match item {
            DItem::Label(label, _) => Some(Diagnostic::new(
                Code::Unexpected,
                label.span.0,
                "provided services have no labels: each is keyed by its own type",
            )),
            _ => None,
        })
        .collect()
}
