//! Resolved macro trees may be much deeper than the compiler's host stack.
use ilang_check::hir::*;
use ilang_syntax::span::Span;

fn e(kind: ExprKind, n: u32) -> Expr {
    Expr {
        kind,
        span: Span::new(n, n + 1),
    }
}
fn p(kind: PatternKind, n: u32) -> Pattern {
    Pattern {
        kind,
        span: Span::new(n, n + 1),
    }
}
fn t(kind: TypeKind, n: u32) -> Type {
    Type {
        kind,
        span: Span::new(n, n + 1),
    }
}

#[test]
fn binding_type_visitor_preserves_order_across_mixed_nodes() {
    let typed = |n| {
        p(
            PatternKind::Typed {
                binder: None,
                ty: t(TypeKind::Hole, n),
            },
            n,
        )
    };
    let value = e(
        ExprKind::Fn(Box::new(Function {
            params: vec![Param::Pattern {
                pattern: typed(1),
                label: None,
            }],
            ret: Some(RetType {
                value: t(TypeKind::Hole, 2),
                err: Some(t(TypeKind::Hole, 3)),
                env: Some(t(TypeKind::Hole, 4)),
            }),
            body: Block {
                stmts: vec![Stmt::Env {
                    spread: false,
                    group: None,
                    ty: t(TypeKind::Hole, 5),
                    value: e(ExprKind::Error, 6),
                    span: Span::default(),
                }],
                span: Span::default(),
            },
            span: Span::default(),
        })),
        0,
    );
    let binding = Binding {
        pattern: typed(0),
        value,
        direct: false,
        ty_vars: vec![],
        rigid: vec![],
        span: Span::default(),
    };
    let mut got = Vec::new();
    binding_types(&binding, &mut |t| got.push(t.span.start));
    assert_eq!(got, vec![0, 1, 2, 3, 4, 5]);
}

#[test]
fn binding_type_visitor_goes_into_quote_captures() {
    let def = DefId {
        module: ModuleId(0),
        index: 0,
    };
    let pattern = p(
        PatternKind::Quote {
            template: 0,
            syntax: TypeId(0),
            functions: [def; 5],
            captures: vec![(
                false,
                p(
                    PatternKind::Typed {
                        binder: None,
                        ty: t(TypeKind::Hole, 1),
                    },
                    1,
                ),
            )],
        },
        0,
    );
    let binding = Binding {
        pattern,
        value: e(ExprKind::Error, 2),
        direct: false,
        ty_vars: vec![],
        rigid: vec![],
        span: Span::default(),
    };
    let mut got = Vec::new();
    binding_types(&binding, &mut |t| got.push(t.span.start));
    assert_eq!(got, vec![1]);
}

#[test]
fn expression_visitor_goes_into_block_binding_patterns() {
    let size = e(ExprKind::Error, 2);
    let pattern = p(
        PatternKind::BitArray(vec![Segment {
            value: p(PatternKind::Discard, 1),
            format: Some(Format {
                name: ilang_syntax::ast::resolved::Ident {
                    name: "u".into(),
                    span: Span::default(),
                },
                arg: Some(Box::new(size)),
            }),
            span: Span::default(),
        }]),
        1,
    );
    let mut block = e(
        ExprKind::Block(Block {
            stmts: vec![Stmt::Bind(Binding {
                pattern,
                value: e(ExprKind::Error, 3),
                direct: false,
                ty_vars: vec![],
                rigid: vec![],
                span: Span::default(),
            })],
            span: Span::default(),
        }),
        0,
    );
    let mut got = Vec::new();
    visit_expr_mut(&mut block, &mut |e| {
        got.push(e.span.start);
        true
    });
    assert_eq!(got, vec![0, 2, 3]);
}
