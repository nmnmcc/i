//! Lossless syntax-to-AST conversion for expanded code.
//!
//! Each occurrence gets a distinct, sliceable span in an in-memory suffix of
//! the caller's source file. The side table retains the real scoped syntax and
//! the calls that made it, including when several occurrences share an
//! original span.
use super::syntax::{Node, Syntax};
use super::{Datum, DatumKind};
use crate::span::Span;
use std::collections::HashMap;
use std::sync::Arc;

#[derive(Clone, Debug)]
pub struct Origin {
    pub syntax: Syntax,
    /// Original definition head that contains this occurrence, if any.
    pub definition_head: Option<u64>,
    /// Outer-to-inner calls that produced this occurrence. It is never
    /// empty: the last is the call whose result holds the occurrence.
    pub call_chain: Arc<[Invocation]>,
}

impl Origin {
    /// The call whose result holds this occurrence.
    pub fn call_site(&self) -> &Syntax {
        &self
            .call_chain
            .last()
            .expect("an expanded occurrence has a call")
            .syntax
    }
}

#[derive(Clone, Debug)]
pub struct Invocation {
    pub syntax: Syntax,
    pub macro_name: String,
}

/// One macro call whose result is written into the virtual suffix.
#[derive(Clone, Copy, Debug)]
pub struct Call<'a> {
    pub syntax: &'a Syntax,
    /// The place of the call in this file: written, or in the virtual suffix
    /// when an earlier expansion made the call.
    pub at: Span,
    pub macro_name: &'a str,
}

/// The written place of a generated occurrence: see [`ScopedSource::place`].
pub struct Place<'a> {
    pub module: u32,
    pub span: Span,
    /// The module and span of the template, for an occurrence that a
    /// template made.
    pub template: Option<(u32, Span)>,
    pub origin: &'a Origin,
}

#[derive(Clone, Debug)]
pub struct ScopedError {
    pub code: crate::Code,
    pub message: String,
    /// The failing occurrence in the virtual suffix; [`ScopedSource::origin`]
    /// gives the template and the calls that made it.
    pub span: Span,
}

/// A metered conversion distinguishes source syntax errors from compiler
/// resource exhaustion; the latter cannot be caught by guest code.
#[derive(Debug)]
pub enum MeteredError {
    Syntax(ScopedError),
    Resource(Box<dyn std::error::Error + Send + Sync>),
}

pub type ChargeResult = Result<(), Box<dyn std::error::Error + Send + Sync>>;

/// Source text with a virtual, append-only suffix for expanded occurrences.
#[derive(Clone, Debug)]
pub struct ScopedSource {
    text: String,
    original_len: u32,
    facts: crate::facts::SourceFacts,
    spans: HashMap<Span, Origin>,
    starts: HashMap<u32, Origin>,
    children: HashMap<Span, Vec<Span>>,
    item_overrides: HashMap<Span, (Syntax, Span)>,
}

impl ScopedSource {
    pub fn new(source: String) -> Self {
        let original_len = u32::try_from(source.len()).expect("source is too large for spans");
        Self {
            text: source,
            original_len,
            facts: Default::default(),
            spans: HashMap::new(),
            starts: HashMap::new(),
            children: HashMap::new(),
            item_overrides: HashMap::new(),
        }
    }
    pub fn text(&self) -> &str {
        &self.text
    }
    pub fn facts(&self) -> &crate::facts::SourceFacts {
        &self.facts
    }
    pub fn original_len(&self) -> u32 {
        self.original_len
    }
    /// Locate a generated node, including a derived span that begins at one.
    pub fn origin(&self, span: Span) -> Option<&Origin> {
        self.spans
            .get(&span)
            .or_else(|| self.starts.get(&span.start))
            .or_else(|| {
                self.spans
                    .iter()
                    .filter(|(s, _)| s.start <= span.start && span.end <= s.end)
                    .min_by_key(|(s, _)| s.end - s.start)
                    .map(|(_, origin)| origin)
            })
    }
    /// Where an error at `span` of this file, the file of module `module`,
    /// is shown. `None` is written text, shown where it is. A generated
    /// occurrence that came unchanged from this file's written code is shown
    /// there. Any other occurrence is shown at the outermost written call,
    /// with its template.
    pub fn place(&self, module: u32, span: Span) -> Option<Place<'_>> {
        if !self.is_generated(span) {
            return None;
        }
        let origin = self
            .origin(span)
            .expect("a generated span has a recorded origin");
        let syntax = &origin.syntax;
        let template = syntax.scope().module != module || !syntax.scope().marks.is_empty();
        let primary = if template {
            &origin.call_chain[0].syntax
        } else {
            syntax
        };
        Some(Place {
            module: primary.scope().module,
            span: primary.span(),
            template: template.then(|| (syntax.scope().module, syntax.span())),
            origin,
        })
    }
    pub fn set_item_override(&mut self, item: Span, syntax: Syntax, root: Span) {
        self.item_overrides.insert(item, (syntax, root));
    }
    pub fn item_override(&self, item: Span) -> Option<&(Syntax, Span)> {
        self.item_overrides.get(&item)
    }

    /// The complete generated definition that owns a constructor name.
    /// Sum members are absorbed into the sum item, but every virtual
    /// occurrence still has its original scoped datum.
    pub fn definition_origin(&self, at: Span, name: &str) -> Option<(Syntax, Span)> {
        fn head_name(syntax: &Syntax) -> Option<&str> {
            let mut syntax = syntax;
            loop {
                let Node::Round(parts) = syntax.node() else {
                    return None;
                };
                match parts.as_slice() {
                    [at, _, inner] if matches!(at.node(), Node::Symbol(s) if s == "@") => {
                        syntax = inner
                    }
                    [eq, head, _] if matches!(eq.node(), Node::Symbol(s) if s == "=") => {
                        return match head.node() {
                            Node::Up(name) => Some(name),
                            Node::Round(parts) => match parts.first()?.node() {
                                Node::Up(name) => Some(name),
                                _ => None,
                            },
                            _ => None,
                        };
                    }
                    _ => return None,
                }
            }
        }
        self.spans
            .iter()
            .filter(|(span, origin)| {
                span.start <= at.start
                    && at.end <= span.end
                    && head_name(&origin.syntax) == Some(name)
            })
            .max_by_key(|(span, _)| span.end - span.start)
            .map(|(span, origin)| {
                self.item_overrides
                    .get(span)
                    .cloned()
                    .unwrap_or_else(|| (origin.syntax.clone(), *span))
            })
    }
    pub fn child_span(&self, parent: Span, index: usize) -> Option<Span> {
        self.children
            .get(&parent)
            .and_then(|children| children.get(index))
            .copied()
    }
    pub fn is_generated(&self, span: Span) -> bool {
        span.start > self.original_len
    }

    /// Rebuild a previously encoded item after type expansions. Replacement
    /// spans are occurrence spans, not the original nodes' source spans: two
    /// splices of one Syntax may expand independently. Each replacement target
    /// names the virtual root produced by the corresponding expansion.
    pub fn rewrite_occurrences(
        &self,
        root: &Syntax,
        root_span: Span,
        replacements: &[(Span, Span)],
    ) -> Syntax {
        enum Task {
            Enter(Syntax, Span),
            Finish(Syntax, usize, bool),
        }
        let replacements: HashMap<Span, Span> = replacements.iter().copied().collect();
        let mut tasks = vec![Task::Enter(root.clone(), root_span)];
        let mut values: Vec<(Syntax, bool)> = Vec::new();
        while let Some(task) = tasks.pop() {
            match task {
                Task::Enter(mut node, mut span) => {
                    let mut replaced = false;
                    let mut transitions = 0;
                    while let Some(&target) = replacements.get(&span) {
                        transitions += 1;
                        assert!(
                            transitions <= replacements.len(),
                            "cyclic type expansion replacements"
                        );
                        span = target;
                        node = self
                            .origin(span)
                            .expect("expanded type has an origin")
                            .syntax
                            .clone();
                        replaced = true;
                    }
                    let nodes: Vec<Syntax> = match node.node() {
                        Node::Round(xs) | Node::Square(xs) | Node::Curly(xs) | Node::Bits(xs) => {
                            xs.clone()
                        }
                        Node::Quote(x) | Node::Unquote(x) | Node::Splice(x) => vec![x.clone()],
                        _ => Vec::new(),
                    };
                    if nodes.is_empty() {
                        values.push((node, replaced));
                        continue;
                    }
                    let spans = self
                        .children
                        .get(&span)
                        .cloned()
                        .unwrap_or_else(|| nodes.iter().map(Syntax::span).collect());
                    assert_eq!(nodes.len(), spans.len(), "origin children match syntax");
                    tasks.push(Task::Finish(node, nodes.len(), replaced));
                    for (child, span) in nodes.into_iter().zip(spans).rev() {
                        tasks.push(Task::Enter(child, span));
                    }
                }
                Task::Finish(node, count, replaced) => {
                    let children = values.split_off(values.len() - count);
                    let changed = children.iter().any(|(_, changed)| *changed);
                    let result = if changed {
                        node.replace_children(
                            children.into_iter().map(|(child, _)| child).collect(),
                        )
                    } else {
                        node
                    };
                    values.push((result, changed || replaced));
                }
            }
        }
        values.pop().expect("one rewritten syntax root").0
    }

    /// The calls that make the result of `call`: the calls that made the call
    /// itself, then the call.
    fn call_chain(&self, call: &Call<'_>) -> Arc<[Invocation]> {
        let mut chain = if self.is_generated(call.at) {
            self.origin(call.at)
                .map_or_else(Vec::new, |origin| origin.call_chain.to_vec())
        } else {
            Vec::new()
        };
        chain.push(Invocation {
            syntax: call.syntax.clone(),
            macro_name: call.macro_name.to_owned(),
        });
        chain.into()
    }

    fn position(&self) -> u32 {
        u32::try_from(self.text.len()).expect("expanded source exceeds span space")
    }
    /// Charge every occurrence before serializing or allocating its AST.
    /// The bound includes the virtual text, both origin maps, traversal stacks,
    /// Datum and AST nodes, and worst-case escaping of string data.
    fn preflight(
        &self,
        root: &Syntax,
        charge: &mut impl FnMut(u64, u64) -> ChargeResult,
    ) -> ChargeResult {
        charge(1, 1)?;
        let mut pending = vec![root];
        while let Some(syntax) = pending.pop() {
            charge(1, 64)?;
            match syntax.node() {
                Node::Round(xs) | Node::Square(xs) | Node::Curly(xs) | Node::Bits(xs) => {
                    let n = xs.len() as u64;
                    charge(n, n.saturating_mul(8))?;
                    pending.extend(xs.iter().rev());
                }
                Node::Quote(x) | Node::Unquote(x) | Node::Splice(x) => {
                    charge(1, 8)?;
                    pending.push(x);
                }
                Node::Name(text)
                | Node::Discard(text)
                | Node::Up(text)
                | Node::Symbol(text)
                | Node::Text(text) => {
                    let bytes = (text.len() as u64).saturating_mul(24).saturating_add(16);
                    charge(bytes, 4 + bytes.div_ceil(8))?;
                }
                Node::Int(n) => {
                    let limbs = n.bits().div_ceil(32);
                    let bytes = n.bits().saturating_add(1);
                    charge(
                        limbs.saturating_mul(limbs).saturating_add(bytes),
                        4 + bytes.div_ceil(8),
                    )?;
                }
                Node::Float(_) | Node::TypeView(_) => charge(32, 8)?,
            }
        }
        Ok(())
    }

    fn append(&mut self, syntax: &Syntax, call: &Call<'_>) -> Datum {
        let chain = self.call_chain(call);
        enum Task<'a> {
            Enter(&'a Syntax, Option<u64>),
            Separator,
            Finish {
                syntax: &'a Syntax,
                start: u32,
                owner: Option<u64>,
                count: usize,
                close: &'static str,
            },
        }
        self.text.push('\n');
        let mut tasks = vec![Task::Enter(syntax, None)];
        let mut built = Vec::<Datum>::new();
        while let Some(task) = tasks.pop() {
            match task {
                Task::Separator => self.text.push(' '),
                Task::Enter(current, owner) => {
                    let start = self.position();
                    let child_owner = current.definition_head().or(owner);
                    match current.node() {
                        Node::Round(xs) | Node::Square(xs) | Node::Curly(xs) | Node::Bits(xs) => {
                            let bits = matches!(current.node(), Node::Bits(_));
                            let (open, close) = match current.node() {
                                Node::Round(_) => ("(", ")"),
                                Node::Square(_) => ("[", "]"),
                                Node::Curly(_) => ("{", "}"),
                                Node::Bits(_) if xs.is_empty() => ("<<", ">>"),
                                Node::Bits(_) => ("<<", " >>"),
                                _ => unreachable!(),
                            };
                            self.text.push_str(open);
                            tasks.push(Task::Finish {
                                syntax: current,
                                start,
                                owner,
                                count: xs.len(),
                                close,
                            });
                            for (index, child) in xs.iter().enumerate().rev() {
                                tasks.push(Task::Enter(child, child_owner));
                                if index != 0 || bits {
                                    tasks.push(Task::Separator);
                                }
                            }
                        }
                        Node::Quote(child) | Node::Unquote(child) | Node::Splice(child) => {
                            self.text.push_str(match current.node() {
                                Node::Quote(_) => "`",
                                Node::Unquote(_) => "~",
                                Node::Splice(_) => "~..",
                                _ => unreachable!(),
                            });
                            tasks.push(Task::Finish {
                                syntax: current,
                                start,
                                owner,
                                count: 1,
                                close: "",
                            });
                            tasks.push(Task::Enter(child, child_owner));
                        }
                        _ => {
                            let mut datum = current.to_datum();
                            self.text.push_str(&super::show(&datum));
                            let span = Span::new(start, self.position());
                            self.record(span, current, &chain, owner);
                            datum.span = span;
                            built.push(datum);
                        }
                    }
                }
                Task::Finish {
                    syntax: current,
                    start,
                    owner,
                    count,
                    close,
                } => {
                    self.text.push_str(close);
                    let children = built.split_off(built.len() - count);
                    let child_spans = children.iter().map(|child| child.span).collect();
                    let kind = match current.node() {
                        Node::Round(_) => DatumKind::Round(children),
                        Node::Square(_) => DatumKind::Square(children),
                        Node::Curly(_) => DatumKind::Curly(children),
                        Node::Bits(_) => DatumKind::Bits(children),
                        Node::Quote(_) | Node::Unquote(_) | Node::Splice(_) => {
                            let [child] =
                                <[Datum; 1]>::try_from(children).expect("quote has one child");
                            match current.node() {
                                Node::Quote(_) => DatumKind::Quote(Box::new(child)),
                                Node::Unquote(_) => DatumKind::Unquote(Box::new(child)),
                                Node::Splice(_) => DatumKind::Splice(Box::new(child)),
                                _ => unreachable!(),
                            }
                        }
                        _ => unreachable!("only compound syntax has a finish task"),
                    };
                    let span = Span::new(start, self.position());
                    self.record(span, current, &chain, owner);
                    self.children.insert(span, child_spans);
                    built.push(Datum {
                        kind,
                        span,
                        docs: Vec::new(),
                    });
                }
            }
        }
        let [datum] = <[Datum; 1]>::try_from(built).expect("one expanded root was built");
        datum
    }

    fn record(
        &mut self,
        span: Span,
        syntax: &Syntax,
        call_chain: &Arc<[Invocation]>,
        definition_head: Option<u64>,
    ) {
        let origin = Origin {
            syntax: syntax.clone(),
            definition_head,
            call_chain: call_chain.clone(),
        };
        assert!(
            self.spans.insert(span, origin.clone()).is_none(),
            "generated syntax spans must be unique"
        );
        assert!(
            self.starts.insert(span.start, origin).is_none(),
            "generated syntax starts must be unique"
        );
    }
    fn error(&self, error: crate::Diagnostic) -> ScopedError {
        ScopedError {
            code: error.code,
            message: error.message,
            span: error.span,
        }
    }

    // ---- Conversions to the source tree ----
    //
    // The datum is read in the source rows by plain
    // recursive readers: the caller is on a deep stack (`crate::deep`).

    pub fn expression_metered(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
        mut charge: impl FnMut(u64, u64) -> ChargeResult,
    ) -> Result<crate::ast::Expr, MeteredError> {
        self.preflight(syntax, &mut charge)
            .map_err(MeteredError::Resource)?;
        self.expression(syntax, call).map_err(MeteredError::Syntax)
    }
    pub fn pattern_metered(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
        mut charge: impl FnMut(u64, u64) -> ChargeResult,
    ) -> Result<crate::ast::Pattern, MeteredError> {
        self.preflight(syntax, &mut charge)
            .map_err(MeteredError::Resource)?;
        self.pattern(syntax, call).map_err(MeteredError::Syntax)
    }
    pub fn ty_metered(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
        mut charge: impl FnMut(u64, u64) -> ChargeResult,
    ) -> Result<crate::ast::Type, MeteredError> {
        self.preflight(syntax, &mut charge)
            .map_err(MeteredError::Resource)?;
        self.ty(syntax, call).map_err(MeteredError::Syntax)
    }
    pub fn items_metered(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
        mut charge: impl FnMut(u64, u64) -> ChargeResult,
    ) -> Result<Vec<crate::ast::Item>, MeteredError> {
        self.preflight(syntax, &mut charge)
            .map_err(MeteredError::Resource)?;
        self.items(syntax, call).map_err(MeteredError::Syntax)
    }
    pub fn expression(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
    ) -> Result<crate::ast::Expr, ScopedError> {
        let datum = self.append(syntax, call);
        let tree = crate::deep::deep(|| crate::rows::expr_from_datum(&datum))
            .map_err(|error| self.error(error))?;
        self.facts
            .capture_expression(&tree)
            .map_err(|error| self.error(error))?;
        Ok(tree)
    }
    pub fn pattern(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
    ) -> Result<crate::ast::Pattern, ScopedError> {
        let datum = self.append(syntax, call);
        let tree = crate::deep::deep(|| crate::rows::pattern_from_datum(&datum))
            .map_err(|error| self.error(error))?;
        self.facts
            .capture_pattern(&tree)
            .map_err(|error| self.error(error))?;
        Ok(tree)
    }
    pub fn ty(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
    ) -> Result<crate::ast::Type, ScopedError> {
        let datum = self.append(syntax, call);
        let tree = crate::deep::deep(|| crate::rows::type_from_datum(&datum))
            .map_err(|error| self.error(error))?;
        crate::facts::SourceFacts::validate_type(&tree).map_err(|error| self.error(error))?;
        self.facts.ty(tree.span.0);
        Ok(tree)
    }
    pub fn items(
        &mut self,
        syntax: &Syntax,
        call: &Call<'_>,
    ) -> Result<Vec<crate::ast::Item>, ScopedError> {
        let datum = self.append(syntax, call);
        let tree = crate::deep::deep(|| crate::rows::items_from_datum(&datum))
            .map_err(|error| self.error(error))?;
        self.facts
            .capture_items(&tree)
            .map_err(|error| self.error(error))?;
        Ok(tree)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lisp::syntax::{Node, Scope};
    use std::collections::BTreeSet;

    fn name(text: &str, module: u32, span: Span, mark: Option<u64>) -> Syntax {
        let datum = Datum {
            kind: DatumKind::Name(text.into()),
            span,
            docs: Vec::new(),
        };
        Syntax::from_datum(
            &datum,
            &Scope {
                module,
                marks: mark.into_iter().collect(),
            },
        )
    }

    /// A call written at the place of its own syntax.
    fn call<'a>(syntax: &'a Syntax, macro_name: &'a str) -> Call<'a> {
        Call {
            syntax,
            at: syntax.span(),
            macro_name,
        }
    }

    #[test]
    fn nested_expansions_keep_every_call_and_the_real_template() {
        let mut source = ScopedSource::new("outer(x)".into());
        let call = name("outer", 0, Span::new(0, 8), None);
        let first_template = name("inner", 1, Span::new(4, 9), Some(11));
        let first = source
            .expression(&first_template, &self::call(&call, "outer"))
            .unwrap();
        let nested_call = source.origin(first.span.0).unwrap().syntax.clone();
        let second_template = name("value", 2, Span::new(7, 12), Some(12));
        let nested = Call {
            syntax: &nested_call,
            at: first.span.0,
            macro_name: "inner",
        };
        let second = source.expression(&second_template, &nested).unwrap();
        let origin = source.origin(second.span.0).unwrap();
        assert_eq!(origin.syntax.scope().module, 2);
        assert_eq!(origin.syntax.span(), Span::new(7, 12));
        assert_eq!(origin.call_chain.len(), 2);
        assert_eq!(origin.call_chain[0].macro_name, "outer");
        assert_eq!(origin.call_chain[0].syntax.span(), Span::new(0, 8));
        assert_eq!(origin.call_chain[1].macro_name, "inner");
        assert_eq!(origin.call_chain[1].syntax.scope().module, 1);
        assert!(origin.call_site().identical(&nested_call));
    }

    #[test]
    fn deep_virtual_source_builds_and_releases_without_recursive_stack() {
        std::thread::Builder::new()
            .stack_size(256 * 1024)
            .spawn(|| {
                let scope = Scope {
                    module: 0,
                    marks: BTreeSet::new(),
                };
                let parsed = crate::lisp::parse("x").unwrap();
                let mut syntax = Syntax::from_datum(&parsed[0], &scope);
                for _ in 0..20_000 {
                    syntax = Syntax::make(Node::Round(vec![syntax.clone()]), &syntax).unwrap();
                }
                let mut source = ScopedSource::new("source".into());
                let datum = source.append(&syntax, &call(&syntax, "m"));
                drop(datum);
                drop(source);
                drop(syntax);
            })
            .unwrap()
            .join()
            .unwrap();
    }

    #[test]
    fn rewriting_one_duplicate_occurrence_preserves_the_other() {
        let scope = Scope {
            module: 0,
            marks: BTreeSet::new(),
        };
        let parsed = crate::lisp::parse("(Pair X X)").unwrap();
        let original = Syntax::from_datum(&parsed[0], &scope);
        let Node::Round(parts) = original.node() else {
            panic!("round");
        };
        let shared = parts[1].clone();
        let root =
            original.replace_children(vec![parts[0].clone(), shared.clone(), shared.clone()]);
        let replacement = Syntax::from_datum(&crate::lisp::parse("Int").unwrap()[0], &scope);
        let mut source = ScopedSource::new(String::new());
        let datum = source.append(&root, &call(&root, "m"));
        let DatumKind::Round(children) = &datum.kind else {
            panic!("round");
        };
        let old = children[1].span;
        let target = source.append(&replacement, &call(&root, "m")).span;
        let rewritten = source.rewrite_occurrences(&root, datum.span, &[(old, target)]);
        assert_eq!(rewritten.show(), "(Pair Int X)");
        let Node::Round(parts) = rewritten.node() else {
            panic!("round");
        };
        assert!(parts[2].identical(&shared));
    }

    /// A result that fails to convert already has every call that made it,
    /// so its error is shown at the outermost written call.
    #[test]
    fn conversion_error_names_the_bad_occurrence_and_all_its_calls() {
        let mut source = ScopedSource::new("outer(x)".into());
        let outer = name("outer", 0, Span::new(0, 8), None);
        let template = name("inner", 1, Span::new(4, 9), Some(11));
        let first = source
            .expression(&template, &self::call(&outer, "outer"))
            .unwrap();
        let inner = source.origin(first.span.0).unwrap().syntax.clone();
        let scope = Scope {
            module: 1,
            marks: BTreeSet::new(),
        };
        let bad = Syntax::from_datum(&crate::lisp::parse("(f ())").unwrap()[0], &scope);
        let nested = Call {
            syntax: &inner,
            at: first.span.0,
            macro_name: "inner",
        };
        let error = source.expression(&bad, &nested).unwrap_err();
        assert!(source.is_generated(error.span));
        let origin = source.origin(error.span).unwrap();
        assert_eq!(origin.syntax.show(), "()");
        assert!(origin.call_site().identical(&inner));
        let place = source.place(0, error.span).unwrap();
        assert_eq!((place.module, place.span), (0, Span::new(0, 8)));
    }

    #[test]
    fn metered_conversion_failure_does_not_modify_virtual_source() {
        let scope = Scope {
            module: 0,
            marks: BTreeSet::new(),
        };
        let parsed = crate::lisp::parse("(+ a b)").unwrap();
        let syntax = Syntax::from_datum(&parsed[0], &scope);
        let mut source = ScopedSource::new("original".into());
        let mut remaining = 2;
        let result = source.expression_metered(&syntax, &call(&syntax, "m"), |_, _| {
            if remaining == 0 {
                return Err(Box::new(std::io::Error::other("resource limit")));
            }
            remaining -= 1;
            Ok(())
        });
        assert!(matches!(result, Err(MeteredError::Resource(_))));
        assert_eq!(source.text(), "original");
        assert!(source.spans.is_empty());
    }
}
