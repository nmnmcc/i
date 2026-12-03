//! The one rule for the items of a written need `<- ( … )`, for the two
//! readers of the tree: the parser of the normal surface and the reader of
//! the Lisp surface (§3, §9.2). A need lists named service types and at most
//! one row variable `..N`; it has no labels. A need that is only a row
//! variable is written `<- N`, and an empty need is not written.

use crate::ast::{TItem, TypeKind};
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
