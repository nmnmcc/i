//! Laws of the printer and the formatter over many made programs
//! (proptest). A program is made from a small grammar of the normal surface
//! (docs/spec.md §2.2, §6.1, §7.1), with no layout of its own: every
//! statement on its own line and no indentation. For each one:
//!
//! - it parses with no problems (else the grammar here is wrong);
//! - parsing the printed tree gives the same tree: `parse(print(t)) == t`;
//! - the formatted text parses to the same tree, and formatting it again
//!   changes nothing.
//!
//! `format.rs` checks the same laws over every `.i` file of the repository;
//! this one goes to forms and mixes that no file has. The number of cases
//! is fixed, and the seed comes from the test name, so a run is the same
//! every time (`PROPTEST_CASES` gives more).

use ilang_syntax::{format::format, parse_module, print::print_module};
use proptest::prelude::*;
use proptest::test_runner::{Config, RngAlgorithm, RngSeed};

const NAMES: &[&str] = &["a", "b", "f", "xs", "count", "_rest"];
const LABELS: &[&str] = &["x", "y", "name"];
const UPNAMES: &[&str] = &["Some", "None", "Pair"];
const TYPES: &[&str] = &[
    "Int",
    "String",
    "List(Int)",
    "(Int, String)",
    "{ Int | String }",
];
const OPS: &[&str] = &[
    "||", "&&", "==", "!=", "<", "<=", ">", ">=", "<.", ">=.", "<>", "+", "-", "+.", "-.", "*",
    "/", "%", "*.", "/.",
];

/// An expression of the grammar, written by [`E::text`].
#[derive(Clone, Debug)]
enum E {
    Int(String),
    Float(String),
    Str(String),
    Interp(String, Box<E>, String),
    Name(&'static str),
    Member(&'static str, &'static str),
    Con(&'static str, Vec<Item>),
    Data(Vec<Item>),
    List(Vec<E>, Option<Box<E>>),
    Neg(&'static str, Box<E>),
    Bin(Box<E>, &'static str, Box<E>),
    Call(Box<E>, Vec<Item>),
    Field(Box<E>, &'static str),
    Index(Box<E>, u8),
    Group(Box<E>),
    Block(Vec<Stmt>, Box<E>),
    Fun(Vec<Param>, Option<&'static str>, Box<E>),
    Match(Box<E>, Vec<(P, E)>),
    Pipe(Box<E>, &'static str, Vec<Item>),
}

#[derive(Clone, Debug)]
enum Item {
    Pos(E),
    Label(&'static str, E),
    Spread(E),
}

#[derive(Clone, Debug)]
enum Stmt {
    Bind(P, E),
    Expr(E),
}

#[derive(Clone, Debug)]
struct Param(P, Option<&'static str>);

/// A pattern.
#[derive(Clone, Debug)]
enum P {
    Name(&'static str),
    Discard,
    Int(i16),
    Str(String),
    Con(&'static str, Vec<P>),
    Data(Vec<P>, Vec<(&'static str, P)>),
    List(Vec<P>, Option<&'static str>),
}

impl E {
    /// Whether the text of `self` may be the callee of a call, or have a
    /// `.f` after it, with no group.
    fn is_postfix(&self) -> bool {
        matches!(
            self,
            E::Name(_)
                | E::Member(..)
                | E::Con(..)
                | E::Data(_)
                | E::List(..)
                | E::Call(..)
                | E::Field(..)
                | E::Index(..)
                | E::Group(_)
                | E::Str(_)
                | E::Interp(..)
        )
    }

    /// The text of `self` where a postfix expression goes: in a group when
    /// it is not one.
    fn postfix(&self) -> String {
        if self.is_postfix() {
            self.text()
        } else {
            format!("{{ {} }}", self.text())
        }
    }

    /// The text of `self` as an operand of a binary operator: a pipe, a
    /// match and a binary expression go in a group, so that the made tree
    /// does not depend on the levels of the operators.
    fn operand(&self) -> String {
        match self {
            E::Pipe(..) | E::Match(..) | E::Bin(..) => format!("{{ {} }}", self.text()),
            _ => self.text(),
        }
    }

    fn text(&self) -> String {
        match self {
            E::Int(text) | E::Float(text) => text.clone(),
            E::Str(text) => format!("\"{text}\""),
            E::Interp(before, e, after) => format!("\"{before}\\({}){after}\"", e.text()),
            E::Name(name) => (*name).to_owned(),
            E::Member(module, name) => format!("{module}.{name}"),
            E::Con(name, items) => format!("{name}({})", items_text(items)),
            E::Data(items) => format!("({})", items_text(items)),
            E::List(items, rest) => {
                let mut parts: Vec<String> = items.iter().map(E::text).collect();
                if let Some(rest) = rest {
                    parts.push(format!("..{}", rest.text()));
                }
                format!("[{}]", parts.join(", "))
            }
            E::Neg(op, e) => format!("{op}{}", e.postfix()),
            E::Bin(a, op, b) => format!("{} {op} {}", a.operand(), b.operand()),
            E::Call(callee, items) => format!("{}({})", callee.postfix(), items_text(items)),
            E::Field(e, name) => format!("{}.{name}", e.postfix()),
            E::Index(e, n) => format!("{}.{n}", e.postfix()),
            E::Group(e) => format!("{{ {} }}", e.text()),
            E::Block(stmts, last) => {
                let mut text = String::from("{\n");
                for stmt in stmts {
                    match stmt {
                        Stmt::Bind(p, e) => {
                            text.push_str(&format!("{} = {}\n", p.text(), e.text()))
                        }
                        Stmt::Expr(e) => text.push_str(&format!("{}\n", e.text())),
                    }
                }
                text.push_str(&last.text());
                text.push_str("\n}");
                text
            }
            E::Fun(params, result, body) => {
                let params: Vec<String> = params.iter().map(Param::text).collect();
                let result = result.map_or(String::new(), |t| format!(" -> {t}"));
                format!("({}){result} {}", params.join(", "), body.block())
            }
            E::Match(subject, branches) => {
                let branches: Vec<String> = branches
                    .iter()
                    .map(|(p, e)| format!("({}) {}", p.text(), e.block()))
                    .collect();
                format!("{} |> {}", subject.text(), branches.join(" & "))
            }
            E::Pipe(subject, name, items) => {
                if items.is_empty() {
                    format!("{} |> {name}", subject.text())
                } else {
                    format!("{} |> {name}({})", subject.text(), items_text(items))
                }
            }
        }
    }

    /// The text of `self` as a function body: a block.
    fn block(&self) -> String {
        match self {
            E::Block(..) => self.text(),
            _ => format!("{{ {} }}", self.text()),
        }
    }
}

fn items_text(items: &[Item]) -> String {
    items
        .iter()
        .map(|item| match item {
            Item::Pos(e) => e.text(),
            Item::Label(label, e) => format!("{label} = {}", e.text()),
            Item::Spread(e) => format!("..{}", e.text()),
        })
        .collect::<Vec<_>>()
        .join(", ")
}

impl Param {
    /// `x : T` is written only for a name or a discard (§7.1).
    fn text(&self) -> String {
        match (&self.0, self.1) {
            (P::Name(_) | P::Discard, Some(t)) => format!("{} : {t}", self.0.text()),
            _ => self.0.text(),
        }
    }
}

impl P {
    fn text(&self) -> String {
        match self {
            P::Name(name) => (*name).to_owned(),
            P::Discard => "_".to_owned(),
            P::Int(n) => n.to_string(),
            P::Str(text) => format!("\"{text}\""),
            P::Con(name, items) => {
                let items: Vec<String> = items.iter().map(P::text).collect();
                format!("{name}({})", items.join(", "))
            }
            P::Data(positions, labels) => {
                let mut parts: Vec<String> = positions.iter().map(P::text).collect();
                parts.extend(labels.iter().map(|(l, p)| format!("{l} = {}", p.text())));
                format!("({})", parts.join(", "))
            }
            P::List(items, rest) => {
                let mut parts: Vec<String> = items.iter().map(P::text).collect();
                if let Some(rest) = rest {
                    parts.push(format!("..{rest}"));
                }
                format!("[{}]", parts.join(", "))
            }
        }
    }
}

fn one_of(names: &'static [&'static str]) -> impl Strategy<Value = &'static str> + Clone {
    proptest::sample::select(names)
}

fn string_text() -> impl Strategy<Value = String> + Clone {
    proptest::collection::vec(
        prop_oneof![
            "[a-z ]{1,4}",
            Just("\\n".to_owned()),
            Just("\\\"".to_owned()),
            Just("\\\\".to_owned()),
            Just("\\u{e9}".to_owned()),
        ],
        0..3,
    )
    .prop_map(|parts| parts.concat())
}

fn literal() -> impl Strategy<Value = E> + Clone {
    prop_oneof![
        (0u32..100_000).prop_map(|n| E::Int(n.to_string())),
        (1u32..1000).prop_map(|n| E::Int(format!("1_{n:03}"))),
        (0u16..u16::MAX).prop_map(|n| E::Int(format!("0x{n:x}"))),
        (0u8..u8::MAX).prop_map(|n| E::Int(format!("0b{n:b}"))),
        (0u16..1000, 0u16..1000).prop_map(|(a, b)| E::Float(format!("{a}.{b}"))),
        (1u16..10, 0u8..30).prop_map(|(a, e)| E::Float(format!("{a}.5e{e}"))),
        string_text().prop_map(E::Str),
    ]
}

fn pattern() -> impl Strategy<Value = P> + Clone {
    let leaf = prop_oneof![
        one_of(NAMES).prop_map(P::Name),
        Just(P::Discard),
        (-50i16..50).prop_map(P::Int),
        "[a-z]{0,3}".prop_map(P::Str),
    ];
    leaf.prop_recursive(3, 12, 3, |inner| {
        prop_oneof![
            (
                one_of(UPNAMES),
                proptest::collection::vec(inner.clone(), 0..3)
            )
                .prop_map(|(name, items)| P::Con(name, items)),
            // The parser takes no rest in a data pattern, and only a name
            // or a data pattern under a label (facts/pre.rs).
            (
                proptest::collection::vec(inner.clone(), 0..3),
                proptest::sample::subsequence(LABELS, 0..3),
                proptest::collection::vec(
                    prop_oneof![
                        one_of(NAMES).prop_map(P::Name),
                        Just(P::Discard),
                        proptest::collection::vec(one_of(NAMES).prop_map(P::Name), 0..3)
                            .prop_map(|items| P::Data(items, Vec::new())),
                    ],
                    3,
                ),
            )
                .prop_map(|(positions, labels, values)| {
                    P::Data(positions, labels.into_iter().zip(values).collect())
                }),
            (
                proptest::collection::vec(inner, 0..3),
                proptest::option::of(one_of(NAMES)),
            )
                .prop_map(|(items, rest)| {
                    // `[..r]` needs no item before it, but `[, ..r]` is not
                    // a pattern.
                    P::List(items, rest)
                }),
        ]
    })
}

/// The items of data or of a call: positions only, or labels with a
/// spread first or not (data with labels has no positions, §6.1).
fn items(inner: impl Strategy<Value = E> + Clone) -> impl Strategy<Value = Vec<Item>> + Clone {
    prop_oneof![
        proptest::collection::vec(inner.clone(), 0..3)
            .prop_map(|positions| positions.into_iter().map(Item::Pos).collect()),
        (
            proptest::option::of(inner.clone()),
            proptest::sample::subsequence(LABELS, 1..3),
            proptest::collection::vec(inner, 3),
        )
            .prop_map(|(spread, labels, values)| {
                spread
                    .map(Item::Spread)
                    .into_iter()
                    .chain(
                        labels
                            .into_iter()
                            .zip(values)
                            .map(|(label, value)| Item::Label(label, value)),
                    )
                    .collect()
            }),
    ]
}

fn expression() -> impl Strategy<Value = E> {
    let leaf = prop_oneof![
        literal(),
        one_of(NAMES).prop_map(E::Name),
        (one_of(NAMES), one_of(NAMES)).prop_map(|(m, n)| E::Member(m, n)),
    ];
    leaf.prop_recursive(4, 40, 3, |inner| {
        let boxed = inner.clone().prop_map(Box::new);
        prop_oneof![
            (string_text(), boxed.clone(), string_text()).prop_map(|(a, e, b)| E::Interp(a, e, b)),
            (one_of(UPNAMES), items(inner.clone())).prop_map(|(c, items)| E::Con(c, items)),
            items(inner.clone()).prop_map(E::Data),
            (
                proptest::collection::vec(inner.clone(), 0..3),
                proptest::option::of(boxed.clone()),
            )
                .prop_map(|(items, rest)| {
                    // A rest needs an item before it.
                    let rest = rest.filter(|_| !items.is_empty());
                    E::List(items, rest)
                }),
            (prop_oneof![Just("-"), Just("-.")], boxed.clone()).prop_map(|(op, e)| E::Neg(op, e)),
            (boxed.clone(), one_of(OPS), boxed.clone()).prop_map(|(a, op, b)| E::Bin(a, op, b)),
            (boxed.clone(), items(inner.clone())).prop_map(|(f, items)| E::Call(f, items)),
            (boxed.clone(), one_of(LABELS)).prop_map(|(e, name)| E::Field(e, name)),
            (boxed.clone(), 0u8..3).prop_map(|(e, n)| E::Index(e, n)),
            boxed.clone().prop_map(E::Group),
            (
                proptest::collection::vec(
                    prop_oneof![
                        (pattern(), inner.clone()).prop_map(|(p, e)| Stmt::Bind(p, e)),
                        inner.clone().prop_map(Stmt::Expr),
                    ],
                    1..3,
                ),
                boxed.clone(),
            )
                .prop_map(|(stmts, last)| E::Block(stmts, last)),
            (
                proptest::collection::vec(
                    (pattern(), proptest::option::of(one_of(TYPES))).prop_map(|(p, t)| Param(p, t)),
                    0..3,
                ),
                proptest::option::of(one_of(&["Int", "String", "List(Int)"])),
                boxed.clone(),
            )
                .prop_map(|(params, result, body)| E::Fun(params, result, body)),
            (
                boxed.clone(),
                proptest::collection::vec((pattern(), inner.clone()), 1..3),
            )
                .prop_map(|(subject, branches)| E::Match(subject, branches)),
            (boxed, one_of(NAMES), items(inner))
                .prop_map(|(subject, name, items)| E::Pipe(subject, name, items)),
        ]
    })
}

/// A module of top-level bindings, as text.
fn module() -> impl Strategy<Value = String> {
    proptest::collection::vec((one_of(NAMES), expression()), 1..4).prop_map(|items| {
        items
            .iter()
            .map(|(name, value)| format!("{name} = {}\n", value.text()))
            .collect()
    })
}

fn config() -> Config {
    Config {
        cases: std::env::var("PROPTEST_CASES")
            .ok()
            .and_then(|cases| cases.parse().ok())
            .unwrap_or(256),
        rng_algorithm: RngAlgorithm::ChaCha,
        rng_seed: RngSeed::Fixed(0x1_5eed),
        failure_persistence: None,
        ..Config::default()
    }
}

proptest! {
    #![proptest_config(config())]

    #[test]
    fn printing_and_formatting_keep_the_tree(source in module()) {
        let (tree, problems) = parse_module(&source);
        prop_assert!(problems.is_empty(), "the made program does not parse: {problems:?}\n{source}");
        let printed = print_module(&tree);
        let (again, problems) = parse_module(&printed);
        prop_assert!(problems.is_empty(), "the printed tree does not parse: {problems:?}\n{printed}");
        prop_assert!(again == tree, "parse(print(t)) is not t:\n--- source ---\n{source}--- printed ---\n{printed}");
        let formatted = format(&source).map_err(|d| TestCaseError::fail(format!("{d:?}")))?;
        let (again, problems) = parse_module(&formatted);
        prop_assert!(problems.is_empty(), "the formatted text does not parse: {problems:?}\n{formatted}");
        prop_assert!(again == tree, "the formatted text has another tree:\n--- source ---\n{source}--- formatted ---\n{formatted}");
        let twice = format(&formatted).map_err(|d| TestCaseError::fail(format!("{d:?}")))?;
        prop_assert_eq!(twice, formatted, "formatting twice changes the text");
    }
}
