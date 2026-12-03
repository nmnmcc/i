//! The one rule for the items of a group in `( )`, for the two readers of
//! the tree: the parser of the normal surface and the reader of the Lisp
//! surface. Data, a data type, a data pattern and a parameter group have
//! positions or labels, not both. A rest `..` ends only a constructor
//! pattern, and it has no name. A pipe puts its left side at position 0, so
//! the call after `|>` has no labels. (§3, §6.4, §6.9, §6.11, §7.1)

use crate::ast::{DItem, DPItem, TItem};
use crate::span::Span;
use crate::{Code, Diagnostic};

/// What the group is.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Group {
    /// Data, also the data of a call.
    Data,
    /// The data of a call after `|>`.
    PipedCall,
    DataType,
    /// A data pattern; `constructor` is set after a constructor name.
    Pattern {
        constructor: bool,
    },
    Params,
}

/// What an item of the group is.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Part {
    Pos,
    Label,
    /// `..e` in data, `..N` in a need.
    Spread,
    /// `..` or `..name` at the end of a pattern.
    Rest {
        named: bool,
    },
}

impl Group {
    fn what(self) -> &'static str {
        match self {
            Group::Data | Group::PipedCall => "data",
            Group::DataType => "a data type",
            Group::Pattern { .. } => "a data pattern",
            Group::Params => "a parameter group",
        }
    }
}

/// The first item of the group that breaks the rule, as a compile error.
pub fn check(group: Group, items: impl IntoIterator<Item = (Part, Span)>) -> Option<Diagnostic> {
    let mut first: Option<Part> = None;
    for (item, span) in items {
        match item {
            Part::Rest { named } => {
                let msg = if named {
                    "a rest `..` has no name; to keep the whole value, name the whole pattern: `whole = C(a = x, ..)`"
                } else if group != (Group::Pattern { constructor: true }) {
                    "a data pattern lists every key; only a constructor pattern `C(…, ..)` may leave keys out with `..`"
                } else {
                    continue;
                };
                return Some(Diagnostic::new(Code::BadSpread, span, msg));
            }
            Part::Spread => {}
            Part::Label if group == Group::PipedCall => {
                let msg = "a pipe puts its left side at position 0, so the call after `|>` takes positions, not labels; write the call without `|>`";
                return Some(Diagnostic::new(Code::MixedItems, span, msg));
            }
            Part::Pos | Part::Label => match first {
                None => first = Some(item),
                Some(kind) if kind != item => {
                    let msg = format!(
                        "{} has positions or labels, not both: give every item a label, as in `(a = 1, b = 2)`, or none, as in `(1, 2)`",
                        group.what()
                    );
                    return Some(Diagnostic::new(Code::MixedItems, span, msg));
                }
                Some(_) => {}
            },
        }
    }
    None
}

/// An item of data, for the rule of its group.
pub fn ditem(i: &DItem) -> (Part, Span) {
    match i {
        DItem::Pos(e) => (Part::Pos, e.span.0),
        DItem::Label(n, _) => (Part::Label, n.span.0),
        DItem::Spread(e) => (Part::Spread, e.span.0),
    }
}

/// An item of a data type, for the rule of its group.
pub fn titem(i: &TItem) -> (Part, Span) {
    match i {
        TItem::Pos(t) => (Part::Pos, t.span.0),
        TItem::Label(n, _) => (Part::Label, n.span.0),
        TItem::Spread(t) => (Part::Spread, t.span.0),
    }
}

/// An item of a data pattern, for the rule of its group. `rest` is the
/// place of a rest with no name.
pub fn dpitem(i: &DPItem, rest: Span) -> (Part, Span) {
    match i {
        DPItem::Pos(p) => (Part::Pos, p.span.0),
        DPItem::Key(k, _) => (Part::Label, k.span.0),
        DPItem::Rest(b) => (
            Part::Rest { named: b.is_some() },
            b.as_ref().map_or(rest, |b| b.span.0),
        ),
    }
}
