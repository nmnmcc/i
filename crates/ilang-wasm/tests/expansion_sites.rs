//! Stop sites in expanded code point to the call and the template.
use ilang_syntax::lisp::{
    Datum, DatumKind,
    scoped::{Call, ScopedSource},
    syntax::{Scope, Syntax},
};
use std::collections::BTreeSet;

fn shift(d: &mut Datum, n: u32) {
    d.span.start += n;
    d.span.end += n;
    match &mut d.kind {
        DatumKind::Round(xs)
        | DatumKind::Square(xs)
        | DatumKind::Curly(xs)
        | DatumKind::Bits(xs) => {
            for child in xs {
                shift(child, n);
            }
        }
        DatumKind::Quote(x) | DatumKind::Unquote(x) | DatumKind::Splice(x) => shift(x, n),
        _ => {}
    }
}

#[test]
fn template_sites_keep_call_and_template_locations() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\n[dependencies]\ni = {{ path = {:?} }}\n",
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../stdlib")
                .canonicalize()
                .unwrap()
                .to_str()
                .unwrap()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    let main = "\nmain = () { fake() }\n";
    let template = "// (assert False)\nhelper = 1\n";
    std::fs::write(dir.path().join("src/main.i"), main).unwrap();
    std::fs::write(dir.path().join("src/template.i"), template).unwrap();
    let (mut graph, load) = ilang_package::load(dir.path());
    assert!(load.is_empty(), "{load:?}");
    let (mut parsed, errors) = ilang_check::parse(&graph);
    assert!(errors.is_empty(), "{errors:?}");
    let ts = parsed
        .iter()
        .find(|p| p.path == "app/template")
        .unwrap()
        .source;
    let module = parsed.iter_mut().find(|p| p.path == "app/main").unwrap();
    let ms = module.source;
    let ilang_syntax::ast::ItemKind::Bind(binding) = &mut module.ast.items[0].kind else {
        panic!()
    };
    let ilang_syntax::ast::ExprKind::Chain(functions) = &mut binding.value.kind else {
        panic!()
    };
    let function = &mut functions[0];
    let Some(ilang_syntax::ast::Stmt::Expr(last)) = function.body.stmts.last_mut() else {
        panic!()
    };
    let call_span = last.span.0;
    let call = Syntax::from_datum(
        &Datum {
            kind: DatumKind::Name("fake".into()),
            span: call_span,
            docs: vec![],
        },
        &Scope {
            module: ms.0,
            marks: BTreeSet::new(),
        },
    );
    let mut datum = ilang_syntax::lisp::parse("(assert (False))")
        .unwrap()
        .datums
        .remove(0);
    shift(&mut datum, 3);
    let generated = Syntax::from_datum(
        &datum,
        &Scope {
            module: ts.0,
            marks: [11].into_iter().collect(),
        },
    );
    let mut scoped = ScopedSource::new(main.into());
    let made_by = Call {
        syntax: &call,
        at: call_span,
        macro_name: "fake",
    };
    let expanded = scoped.expression(&generated, &made_by).unwrap();
    *last = expanded;
    graph.sources.set_text(ms, scoped.text().into());
    module.scoped = Some(scoped);
    let checked = ilang_check::check_parsed(&graph, &parsed);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let ir = ilang_wasm::lower::lower(
        &graph,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        Default::default(),
    )
    .unwrap();
    let i = ir
        .site_notes
        .iter()
        .position(|note| {
            note.as_deref()
                .is_some_and(|n| n.contains("expanded from app/template:1:"))
        })
        .unwrap();
    let site = ir.sites[i];
    assert_eq!(ir.site_modules[site.module as usize], "app/main");
    assert_eq!(site.line, 2);
}

#[test]
fn ordinary_sites_keep_the_same_wat_without_expansion_notes() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\n[dependencies]\ni = {{ path = {:?} }}\n",
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../stdlib")
                .canonicalize()
                .unwrap()
                .to_str()
                .unwrap()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "\nmain = () { assert(True()) }\n",
    )
    .unwrap();
    let (graph, _) = ilang_package::load(dir.path());
    let checked = ilang_check::check(&graph);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let ir = ilang_wasm::lower::lower(
        &graph,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        Default::default(),
    )
    .unwrap();
    assert!(!ir.sites.is_empty());
    assert!(ir.site_notes.iter().all(Option::is_none));
    let mut without_notes = ir.clone();
    without_notes.site_notes.clear();
    assert_eq!(
        ilang_wasm::emit::wat(&ir),
        ilang_wasm::emit::wat(&without_notes)
    );
}
