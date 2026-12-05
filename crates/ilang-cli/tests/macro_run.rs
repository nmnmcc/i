//! The compile-time runner uses the opaque Syntax ABI in a fresh sandbox.
use std::collections::BTreeSet;

use ilang_syntax::lisp::{
    parse,
    syntax::{Scope, Syntax},
};

/// The `[dependencies]` table with the standard library `i` of this
/// repository, which every root package needs (E0641).
fn library_dependencies() -> String {
    let library = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../stdlib")
        .canonicalize()
        .unwrap();
    format!(
        "[dependencies]\ni = {{ path = {:?} }}\n",
        library.to_str().unwrap()
    )
}

fn build(source: &str) -> ilang_macro::run::MacroProgram {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n[wasm]\nexports = [\"app/main.identity\"]\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::write(dir.path().join("src/main.i"), source).unwrap();
    let built = ilang_cli::build(
        dir.path(),
        ilang_cli::BuildOptions {
            tests: false,
            opt: ilang_cli::Level::O0,
            offline: true,
            target: ilang_cli::Target::Native,
        },
    )
    .unwrap();
    ilang_macro::run::MacroProgram::new(built.wasm, built.binding_plan, built.trusted_package)
}

fn input() -> Syntax {
    Syntax::from_datum(
        &parse("(f x)").unwrap()[0],
        &Scope {
            module: 7,
            marks: BTreeSet::from([42]),
        },
    )
}

#[test]
fn quote_pattern_selects_original_syntax_and_falls_through() {
    use ilang_syntax::lisp::syntax::Node;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.is"), "(, (= syntax (/ i syntax)))\n(@ macro (= choose (-> (, (: x (. syntax Syntax))) (. syntax Syntax) (|> x (& (-> (? (, `(f ~item)) (False)) _ item) (-> (, `(f ~`(g ~item))) _ item) (-> (, `(f ~item)) _ item) (-> (, `(s ~..[first .. rest])) _ first) (-> (, (| `(h ~item) `(i ~item))) _ item) (-> (, _) _ x))))))\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let source = parsed.iter().find(|m| m.path == "app/main").unwrap().source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let templates = ilang_macro::prepare::prepare(&graph, &mut parsed)
        .unwrap()
        .templates;
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/main", "choose")]).unwrap();
    let original = input();
    let Node::Round(children) = original.node() else {
        panic!("expected round syntax");
    };
    let got = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.choose",
        std::slice::from_ref(&original),
        templates.clone().into(),
    )
    .unwrap();
    assert!(got.identical(&children[1]));
    for code in ["(h a)", "(i a)"] {
        let choice = Syntax::from_datum(&parse(code).unwrap()[0], original.scope());
        let Node::Round(children) = choice.node() else {
            panic!("expected round syntax");
        };
        let got = ilang_macro::run::invoke_with_templates(
            &built,
            "app/main.choose",
            std::slice::from_ref(&choice),
            templates.clone().into(),
        )
        .unwrap();
        assert!(got.identical(&children[1]));
    }
    let empty = Syntax::from_datum(&parse("(s)").unwrap()[0], original.scope());
    let got = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.choose",
        std::slice::from_ref(&empty),
        templates.clone().into(),
    )
    .unwrap();
    assert!(got.identical(&empty));
    let nested = Syntax::from_datum(&parse("(f (g y))").unwrap()[0], original.scope());
    let Node::Round(outer) = nested.node() else {
        panic!("expected round syntax");
    };
    let Node::Round(inner) = outer[1].node() else {
        panic!("expected nested syntax");
    };
    let got = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.choose",
        std::slice::from_ref(&nested),
        templates.clone().into(),
    )
    .unwrap();
    assert!(got.identical(&inner[1]));
    let spliced = Syntax::from_datum(&parse("(s z q)").unwrap()[0], original.scope());
    let Node::Round(children) = spliced.node() else {
        panic!("expected round syntax");
    };
    let got = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.choose",
        std::slice::from_ref(&spliced),
        templates.clone().into(),
    )
    .unwrap();
    assert!(got.identical(&children[1]));
    let other = Syntax::from_datum(&parse("(g x)").unwrap()[0], original.scope());
    let got = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.choose",
        std::slice::from_ref(&other),
        templates.into(),
    )
    .unwrap();
    assert!(got.identical(&other));
}

#[test]
fn syntax_crosses_the_compiler_export_without_losing_identity() {
    let built = build("(syntax = i/syntax)\n(identity)\nidentity = (x : syntax.Syntax) { x }\n");
    let original = input();
    for _ in 0..2 {
        let result =
            ilang_macro::run::invoke(&built, "app/main.identity", std::slice::from_ref(&original))
                .unwrap();
        assert!(result.identical(&original));
        assert_eq!(result.scope(), original.scope());
    }
}

#[test]
fn untrusted_external_cannot_be_supplied_to_a_macro_instance() {
    let built = build(
        "(syntax = i/syntax)\n(identity)\n@external(\"example:outside\", \"effect\")\neffect : () -> ()\nidentity = (x : syntax.Syntax) { effect() x }\n",
    );
    let error = ilang_macro::run::invoke(&built, "app/main.identity", &[input()]).unwrap_err();
    assert!(format!("{error:#}").contains("instantiate macro program"));
}

#[test]
fn compiler_export_is_checked_and_executed_with_syntax_services() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(syntax = i/syntax)\nidentity = (x : syntax.Syntax) { syntax.node(x) x }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/main", "identity")]).unwrap();
    let value = input();
    let result =
        ilang_macro::run::invoke(&built, "app/main.identity", std::slice::from_ref(&value))
            .unwrap();
    assert!(result.identical(&value));
}

#[test]
fn expression_quote_is_compiled_and_keeps_unquote_identity() {
    use ilang_syntax::lisp::syntax::Node;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.is"), "(, (= syntax (/ i syntax)))\n(= quoted (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(f ~x)))\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (mut parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let mut templates = Vec::new();
    for (id, module) in parsed.iter_mut().enumerate() {
        ilang_syntax::lisp::quote_lower::lower_expression_quotes(
            &mut module.ast,
            id as u32,
            &mut templates,
        );
    }
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/main", "quoted")]).unwrap();
    let original = input();
    let result = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.quoted",
        std::slice::from_ref(&original),
        templates.into(),
    )
    .unwrap();
    let Node::Round(items) = result.node() else {
        panic!("quote did not return a round datum")
    };
    assert_eq!(result.show(), "(f (f x))");
    assert!(items[1].identical(&original));
}

#[test]
fn quote_splice_preserves_order_and_reuses_original_syntax() {
    use ilang_syntax::lisp::syntax::Node;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.is"), "(, (= syntax (/ i syntax)))\n(= quoted (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(f ~x ~..[x x] z)))\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (mut parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let mut templates = Vec::new();
    for (id, module) in parsed.iter_mut().enumerate() {
        ilang_syntax::lisp::quote_lower::lower_expression_quotes(
            &mut module.ast,
            id as u32,
            &mut templates,
        );
    }
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/main", "quoted")]).unwrap();
    let original = input();
    let result = ilang_macro::run::invoke_with_templates(
        &built,
        "app/main.quoted",
        std::slice::from_ref(&original),
        templates.into(),
    )
    .unwrap();
    let Node::Round(items) = result.node() else {
        panic!("quote did not return a round datum")
    };
    assert_eq!(result.show(), "(f (f x) (f x) (f x) z)");
    assert!(items[1..4].iter().all(|item| item.identical(&original)));
}

#[test]
fn prepares_and_executes_a_real_macro_binding() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, wrap)\n(@ macro (= wrap (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(wrapped ~x))))\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let macro_source = parsed
        .iter()
        .find(|module| module.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, macro_source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    assert_eq!(prepared.bindings.len(), 1);
    assert_eq!(prepared.bindings[0].name, "wrap");
    assert_eq!(prepared.bindings[0].parameters, ["x"]);
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/macros", "wrap")]).unwrap();
    let original = input();
    let result = ilang_macro::run::invoke_with_templates(
        &built,
        "app/macros.wrap",
        &[original],
        prepared.templates.into(),
    )
    .unwrap();
    assert_eq!(result.show(), "(wrapped (f x))");
    assert_eq!(result.scope().module, macro_source.0);
}

#[test]
fn compiler_program_selects_only_the_macro_import_closure() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, id)\n(@ macro (= id (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/unrelated.i"),
        "@external(\"outside\", \"effect\")\neffect : () -> Int\ninitial = effect()\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut selected = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    assert!(!selected.iter().any(|m| m.path == "app/unrelated"));
    let prepared = ilang_macro::prepare::prepare(&graph, &mut selected).unwrap();
    let built = ilang_macro::run::compile(&graph, &selected, &[("app/macros", "id")]).unwrap();
    let original = input();
    let result = ilang_macro::run::invoke_with_templates(
        &built,
        "app/macros.id",
        std::slice::from_ref(&original),
        prepared.templates.into(),
    )
    .unwrap();
    assert!(result.identical(&original));
}

#[test]
fn compiler_run_preserves_uncatchable_macro_error_position() {
    use ilang_host::syntax::{DefinitionAbort, DefinitionContext, DefinitionReply};
    use ilang_macro::run::RunOutcome;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.i"), "(syntax = i/syntax)\nreport = (x : syntax.Syntax) -> syntax.Syntax { syntax._report_error(\"bad macro\", x) }\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (mut parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    parsed
        .iter_mut()
        .find(|m| m.path == "app/main")
        .unwrap()
        .compiler_generated = true;
    let built = ilang_macro::run::compile(&graph, &parsed, &[("app/main", "report")]).unwrap();
    let original = input();
    let context = Arc::new(DefinitionContext::new(|at| DefinitionReply::CompileError {
        message: "unexpected definition".into(),
        at: at.clone(),
    }));
    let result = ilang_macro::run::invoke_with_context(
        &built,
        "app/main.report",
        std::slice::from_ref(&original),
        Arc::from([]),
        context,
    )
    .unwrap();
    let RunOutcome::Aborted(DefinitionAbort::MacroError { message, at }) = result else {
        panic!("wrong completion: {result:?}")
    };
    assert_eq!(message, "bad macro");
    assert!(at.identical(&original));
}

#[test]
fn compiler_wrapper_reports_a_macro_syntax_error_with_original_position() {
    use ilang_host::syntax::{DefinitionAbort, DefinitionContext, DefinitionReply};
    use ilang_macro::run::RunOutcome;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)) (= fail (/ i fail)))\n(, bad)\n(@ macro (= bad (-> (, (: x (. syntax Syntax))) (. syntax Syntax) ((. fail raise) ((. syntax SyntaxError) \"bad\" x)))))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Item,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let input = input();
    let context = Arc::new(DefinitionContext::new(|at| DefinitionReply::CompileError {
        message: "unexpected query".into(),
        at: at.clone(),
    }));
    let result = ilang_macro::run::invoke_with_context(
        &built,
        &format!("{path}.{name}"),
        std::slice::from_ref(&input),
        prepared.templates.into(),
        context,
    )
    .unwrap();
    let RunOutcome::Aborted(DefinitionAbort::MacroError { message, at }) = result else {
        panic!("wrong completion: {result:?}")
    };
    assert_eq!(message, "bad");
    assert!(at.identical(&input));
}

#[test]
fn compiler_wrapper_returns_a_successful_macro_value() {
    use ilang_host::syntax::{DefinitionContext, DefinitionReply};
    use ilang_macro::run::RunOutcome;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, wrap)\n(@ macro (= wrap (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(wrapped ~x))))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Item,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let context = Arc::new(DefinitionContext::new(|at| DefinitionReply::CompileError {
        message: "unexpected query".into(),
        at: at.clone(),
    }));
    let result = ilang_macro::run::invoke_with_context(
        &built,
        &format!("{path}.{name}"),
        &[input()],
        prepared.templates.clone().into(),
        context,
    )
    .unwrap();
    let RunOutcome::Returned(value) = result else {
        panic!("wrong completion: {result:?}")
    };
    assert_eq!(value.show(), "(wrapped (f x))");
    let budget = ilang_host::macro_budget::MacroBudget::new(ilang_host::macro_budget::Limits {
        work: 1,
        allocation: u64::MAX,
        frames: u64::MAX,
    });
    let context = Arc::new(DefinitionContext::new(|at| DefinitionReply::CompileError {
        message: "unexpected query".into(),
        at: at.clone(),
    }));
    let error = ilang_macro::run::invoke_with_items_budget(
        &built,
        &format!("{path}.{name}"),
        &[input()],
        prepared.templates.into(),
        context,
        None,
        budget.clone(),
    )
    .unwrap_err();
    assert_eq!(
        budget.exceeded(),
        Some(ilang_host::macro_budget::Limit::Work)
    );
    assert_eq!(
        error.downcast_ref::<ilang_host::macro_budget::Exceeded>(),
        Some(&ilang_host::macro_budget::Exceeded(
            ilang_host::macro_budget::Limit::Work
        ))
    );
}

#[test]
fn compiler_wrapper_rejects_a_macro_with_the_wrong_result_type() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, wrong)\n(@ macro (= wrong (-> (, x) _ 1)))\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Item,
    );
    let error = match ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]) {
        Ok(_) => panic!("wrong macro result accepted"),
        Err(e) => e,
    };
    assert!(
        matches!(error, ilang_macro::run::CompileError::Program(ref diags) if diags.iter().any(|d| d.is_error())),
        "{error:?}"
    );
}

#[test]
fn compiler_wrapper_buffers_items_and_notes_for_success() {
    use ilang_host::syntax::{DefinitionContext, DefinitionReply, ItemContext, ItemRequest};
    use ilang_macro::run::RunOutcome;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, keep)\n(@ macro (= keep (-> (, x) (<- _ (, (: it (. syntax Items)) (: d (. syntax Diagnostics)))) {((. d note) \"note\") ((. it expose) x) x})))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Item,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let argument = Syntax::from_datum(
        &parse("public").unwrap()[0],
        &Scope {
            module: 7,
            marks: BTreeSet::new(),
        },
    );
    let context = Arc::new(DefinitionContext::new(|at| DefinitionReply::CompileError {
        message: "unexpected query".into(),
        at: at.clone(),
    }));
    let items = Arc::new(ItemContext::new(
        Arc::from([argument.clone()]),
        argument.clone(),
    ));
    let outcome = ilang_macro::run::invoke_with_items(
        &built,
        &format!("{path}.{name}"),
        std::slice::from_ref(&argument),
        prepared.templates.into(),
        context.clone(),
        Some(items.clone()),
    )
    .unwrap();
    let RunOutcome::Returned(result) = outcome else {
        panic!("wrong completion: {outcome:?}")
    };
    assert!(result.identical(&argument));
    assert_eq!(context.take_notes(), ["note"]);
    let requests = items.take_requests();
    assert!(
        matches!(requests.as_slice(), [ItemRequest::Expose { name }] if name.identical(&argument))
    );
}

#[test]
fn expression_macro_requiring_items_is_rejected_before_execution() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, keep)\n(@ macro (= keep (-> (, x) (<- _ (, (: it (. syntax Items)))) {((. it expose) x) x})))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Expression,
    );
    let error = match ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]) {
        Ok(_) => panic!("Items was allowed in an expression macro"),
        Err(e) => e,
    };
    assert!(
        matches!(error, ilang_macro::run::CompileError::Program(ref diags) if diags.iter().any(|d| d.is_error())),
        "{error:?}"
    );
}

#[test]
fn expansion_preserves_sharing_between_output_and_item_request() {
    use ilang_host::syntax::{DefinitionReply, ItemRequest};
    use ilang_macro::session::{Expanded, Session};
    use ilang_syntax::lisp::expansion::{MacroArgument, MacroDefinition};
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, keep)\n(@ macro (= keep (-> (, x) (<- _ (, (: it (. syntax Items)))) {((. it expose) x) x})))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Item,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let argument = Syntax::from_datum(
        &parse("public").unwrap()[0],
        &Scope {
            module: 7,
            marks: BTreeSet::new(),
        },
    );
    let definition = MacroDefinition {
        signature: None,
        variants: Vec::new(),
        item: 0,
        name: "keep".into(),
        parameters: vec!["x".into()],
        labels: vec![None],
    };
    let mut session = Session::default();
    let expanded = session
        .run(
            &definition,
            &[MacroArgument {
                label: None,
                syntax: argument.clone(),
            }],
            None,
            &argument,
            ilang_macro::prepare::MacroPosition::Item,
            &built,
            &format!("{path}.{name}"),
            prepared.templates.into(),
            Arc::new(|at, _budget| DefinitionReply::CompileError {
                message: "unexpected query".into(),
                at: at.clone(),
            }),
            |_, syntax, _budget| {
                Ok(Expanded {
                    syntax,
                    transactions: Vec::new(),
                })
            },
        )
        .unwrap();
    assert_eq!(expanded.syntax.scope(), argument.scope());
    let [transaction] = expanded.transactions.as_slice() else {
        panic!("missing transaction")
    };
    assert!(
        matches!(transaction.requests.as_slice(), [ItemRequest::Expose { name }] if name.identical(&expanded.syntax))
    );
}

#[test]
fn separate_runs_get_fresh_marks_and_leave_argument_scope_unchanged() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::session::{Expanded, Session};
    use ilang_syntax::lisp::{
        expansion::{MacroArgument, MacroDefinition},
        syntax::Node,
    };
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, (= syntax (/ i syntax)))\n(, wrap)\n(@ macro (= wrap (-> (, x) _ `(wrapped ~x))))\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Expression,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let definition = MacroDefinition {
        signature: None,
        variants: Vec::new(),
        item: 0,
        name: "wrap".into(),
        parameters: vec!["x".into()],
        labels: vec![None],
    };
    let argument = input();
    let templates: Arc<[Syntax]> = prepared.templates.into();
    let resolver: Arc<ilang_macro::session::DefinitionResolver> =
        Arc::new(|at, _budget| DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        });
    let mut session = Session::default();
    let mut run = || {
        session
            .run(
                &definition,
                &[MacroArgument {
                    label: None,
                    syntax: argument.clone(),
                }],
                None,
                &argument,
                ilang_macro::prepare::MacroPosition::Expression,
                &built,
                &format!("{path}.{name}"),
                templates.clone(),
                resolver.clone(),
                |_, syntax, _budget| {
                    Ok(Expanded {
                        syntax,
                        transactions: Vec::new(),
                    })
                },
            )
            .unwrap()
            .syntax
    };
    let a = run();
    let b = run();
    assert!(a.same_code(&b));
    assert_ne!(a.scope().marks, b.scope().marks);
    let (Node::Round(a), Node::Round(b)) = (a.node(), b.node()) else {
        panic!("macro must return a round datum")
    };
    assert_eq!(a[1].scope(), argument.scope());
    assert_eq!(b[1].scope(), argument.scope());
    assert_eq!(a[0].scope().marks.len(), 1);
    assert_eq!(b[0].scope().marks.len(), 1);
}

/// An answer of `Definitions` gets the mark of the run, and the mark comes off
/// again on the way out: a macro that returns the answer gives it back with
/// its own scope and as an answer.
#[test]
fn a_returned_definition_answer_keeps_its_scope_and_provenance() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::session::{Expanded, Session};
    use ilang_syntax::lisp::expansion::{MacroArgument, MacroDefinition};
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, (= syntax (/ i syntax)))\n(, ask)\n(@ macro (= ask (-> (, x) _ ((. syntax definition) x))))\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty());
    let source = parsed
        .iter()
        .find(|m| m.path == "app/macros")
        .unwrap()
        .source;
    let mut parsed = ilang_macro::prepare::import_closure(&graph, &parsed, source).unwrap();
    let prepared = ilang_macro::prepare::prepare(&graph, &mut parsed).unwrap();
    let (path, name) = ilang_macro::prepare::add_wrapper(
        &mut graph,
        &mut parsed,
        &prepared.bindings[0],
        ilang_macro::prepare::MacroPosition::Expression,
    );
    let built = ilang_macro::run::compile(&graph, &parsed, &[(&path, &name)]).unwrap();
    let definition = MacroDefinition {
        signature: None,
        variants: Vec::new(),
        item: 0,
        name: "ask".into(),
        parameters: vec!["x".into()],
        labels: vec![None],
    };
    let scope = Scope {
        module: 7,
        marks: BTreeSet::new(),
    };
    let query = Syntax::from_datum(&parse("T").unwrap()[0], &scope);
    let answer = Syntax::from_datum(&parse("(= T Int)").unwrap()[0], &scope).as_answer();
    let reply = answer.clone();
    let resolver: Arc<ilang_macro::session::DefinitionResolver> =
        Arc::new(move |_, _budget| DefinitionReply::Answer(reply.clone()));
    let result = Session::default()
        .run(
            &definition,
            &[MacroArgument {
                label: None,
                syntax: query.clone(),
            }],
            None,
            &query,
            ilang_macro::prepare::MacroPosition::Expression,
            &built,
            &format!("{path}.{name}"),
            prepared.templates.into(),
            resolver,
            |_, syntax, _budget| {
                Ok(Expanded {
                    syntax,
                    transactions: Vec::new(),
                })
            },
        )
        .unwrap()
        .syntax;
    assert!(result.same_code(&answer));
    assert_eq!(result.scope(), answer.scope());
    assert_eq!(result.provenance(), answer.provenance());
}

#[test]
fn macro_registry_respects_imports_exports_and_scoped_shadowing() {
    use ilang_check::hygiene::Binding;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, exported)\n(@ macro (= exported (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n(@ macro (= private (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros, (exported) = app/macros)\nmain = () { () }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let caller = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let macros = parsed
        .iter()
        .find(|p| p.path == "app/macros")
        .unwrap()
        .source;
    let registry = ilang_macro::registry::Registry::new(&graph, &parsed).unwrap();
    let scope = Scope {
        module: caller.0,
        marks: BTreeSet::new(),
    };
    let atom = |name: &str| Syntax::from_datum(&parse(name).unwrap()[0], &scope);
    let alias = atom("m");
    let exported = atom("exported");
    let private = atom("private");
    assert_eq!(
        registry
            .resolve(caller, Some(&alias), &exported, &[])
            .unwrap()
            .source,
        macros
    );
    assert_eq!(
        registry
            .resolve(caller, None, &exported, &[])
            .unwrap()
            .source,
        macros
    );
    assert!(
        registry
            .resolve(caller, Some(&alias), &private, &[])
            .is_none()
    );
    let locals = [Binding {
        text: "m".into(),
        scope: scope.clone(),
        identity: None,
        target: (),
    }];
    assert!(
        registry
            .resolve(caller, Some(&alias), &exported, &locals)
            .is_none()
    );
    let locals = [Binding {
        text: "exported".into(),
        scope: scope.clone(),
        identity: None,
        target: (),
    }];
    assert!(registry.resolve(caller, None, &exported, &locals).is_none());
    let mut expanded = parsed.clone();
    let module = expanded.iter_mut().find(|p| p.source == caller).unwrap();
    let mut scoped =
        ilang_syntax::lisp::scoped::ScopedSource::new(graph.sources.get(caller).text.clone());
    let generated = Syntax::from_datum(&parse("(= exported 1)").unwrap()[0], &scope).flip_mark(99);
    module.ast.items.extend(
        scoped
            .items(
                &generated,
                &ilang_syntax::lisp::scoped::Call {
                    syntax: &exported,
                    at: ilang_syntax::span::Span::new(0, 0),
                    macro_name: "m",
                },
            )
            .unwrap(),
    );
    module.scoped = Some(scoped);
    let registry = ilang_macro::registry::Registry::new(&graph, &expanded).unwrap();
    assert!(registry.resolve(caller, None, &exported, &[]).is_some());
    assert!(
        registry
            .resolve(caller, None, &exported.flip_mark(99), &[])
            .is_none()
    );
}

#[test]
fn body_engine_expands_real_imported_macro_before_checking_arguments() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{body_engine::BodyEngine, body_walk, registry::Registry};
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n[wasm]\nexports = [\"app/main.calc\"]\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, ignore outer)\n(@ macro (= ignore (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `123)))\n(@ macro (= outer (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\n(calc)\ncalc = () { m.outer(m.ignore(unknown(1))) }\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (mut parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let mut ast = module.ast.clone();
    let source = module.source;
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    body_walk::expressions(&mut ast, &mut engine).unwrap();
    let ilang_syntax::ast::ItemKind::Bind(binding) = &ast.items[0].kind else {
        panic!("binding expected")
    };
    let ilang_syntax::ast::ExprKind::Chain(functions) = &binding.value.kind else {
        panic!("function expected")
    };
    let fun = &functions[0];
    let ilang_syntax::ast::Stmt::Expr(expr) = &fun.body.stmts[0] else {
        panic!("expression expected")
    };
    let ilang_syntax::ast::ExprKind::Int(value) = &expr.kind else {
        panic!("macro result was not an integer")
    };
    assert_eq!(value.to_string(), "123");
    assert!(engine.scoped.origin(expr.span.0).is_some());
    let scoped = engine.scoped.clone();
    drop(engine);
    graph.sources.set_text(source, scoped.text().to_owned());
    let module = parsed.iter_mut().find(|p| p.source == source).unwrap();
    module.ast = ast;
    module.scoped = Some(scoped);
    let checked = ilang_check::check_parsed(&graph, &parsed);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let wasm = ilang_wasm::compile(
        &graph,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        ilang_wasm::Options {
            tests: false,
            target: ilang_wasm::Target::Native,
        },
    )
    .unwrap();
    let program = ilang_host::Program::from_bytes(&wasm).unwrap();
    let mut instance = program
        .instantiate(ilang_host::HostOptions::default())
        .unwrap();
    let result = instance.call("app/main.calc", &[]).unwrap();
    assert!(
        matches!(result, ilang_host::Outcome::Ok(ilang_host::Value::Int(ref value)) if value.to_string() == "123"),
        "{result:?}"
    );
}

#[test]
fn body_engine_expands_type_arguments_without_evaluating_them() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{body_engine::BodyEngine, body_walk, registry::Registry};
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, use_int)\n(@ macro (= use_int (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `Int)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nx : m.use_int(Undefined)\nx = 1\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let source = module.source;
    let mut ast = module.ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    body_walk::expressions(&mut ast, &mut engine).unwrap();
    let ilang_syntax::ast::ItemKind::Decl { ty, .. } = &ast.items[0].kind else {
        panic!("declaration expected")
    };
    assert!(
        matches!(&ty.kind, ilang_syntax::ast::TypeKind::Named { name, .. } if name.name == "Int")
    );
    assert!(engine.scoped.origin(ty.span.0).is_some());
}

#[test]
fn body_engine_expands_pipe_left_operand_as_first_argument() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{body_engine::BodyEngine, body_walk, registry::Registry};
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, first)\n(@ macro (= first (-> (, (: x (. syntax Syntax)) (: ignored (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { 42 |> m.first(unknown) }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let source = module.source;
    let mut ast = module.ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    body_walk::expressions(&mut ast, &mut engine).unwrap();
    let ilang_syntax::ast::ItemKind::Bind(binding) = &ast.items[0].kind else {
        panic!("binding expected")
    };
    let ilang_syntax::ast::ExprKind::Chain(functions) = &binding.value.kind else {
        panic!("function expected")
    };
    let fun = &functions[0];
    let ilang_syntax::ast::Stmt::Expr(expr) = &fun.body.stmts[0] else {
        panic!("expression expected")
    };
    let ilang_syntax::ast::ExprKind::Int(value) = &expr.kind else {
        panic!("integer expected")
    };
    assert_eq!(value.to_string(), "42");
}

#[test]
fn body_engine_discards_notes_if_macro_result_is_not_an_expression() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::{BodyEngine, Error},
        body_walk,
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, bad)\n(@ macro (= bad (-> (, x) (<- _ (, (: d (. syntax Diagnostics)))) {((. d note) \"discard me\") `(= x 1)})))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.bad(1) }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let source = module.source;
    let mut ast = module.ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    assert!(matches!(
        body_walk::expressions(&mut ast, &mut engine),
        Err(Error::Conversion(_))
    ));
    assert!(engine.transactions.is_empty());
}

#[test]
fn body_engine_reports_invalid_macro_signature_at_its_definition() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::{BodyEngine, Error},
        body_walk,
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, bad)\n(@ macro (= bad (-> (, x) _ 1)))\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.bad(1) }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let macro_source = parsed
        .iter()
        .find(|p| p.path == "app/macros")
        .unwrap()
        .source;
    let source = module.source;
    let mut ast = module.ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let Err(Error::Compile(diagnostics)) = body_walk::expressions(&mut ast, &mut engine) else {
        panic!("bad macro must fail")
    };
    assert!(
        diagnostics
            .iter()
            .any(|d| d.source == Some(macro_source) && d.message.contains("macro `bad`")),
        "{diagnostics:?}"
    );
    for d in diagnostics {
        if let Some(id) = d.source {
            let _ = graph.sources.get(id);
        }
    }
}

#[test]
fn unused_macro_definitions_are_checked_for_signature_and_capabilities() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    let path = dir.path().join("src/macros.is");
    let check = |source: &str| {
        std::fs::write(&path, source).unwrap();
        let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let (parsed, diagnostics) = ilang_check::parse(&graph);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let source = parsed
            .iter()
            .find(|m| m.path == "app/macros")
            .unwrap()
            .source;
        ilang_macro::validate::module(&graph, &parsed, source)
    };
    assert!(check("(, (= syntax (/ i syntax)))\n(@ macro (= ok (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").is_ok());
    let wrong = check("(@ macro (= wrong (-> (, x) _ 1)))\n").unwrap_err();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        checked
            .diags
            .iter()
            .any(|d| d.is_error() && d.message.contains("macro `wrong`")),
        "{:?}",
        checked.diags
    );
    assert!(
        wrong.iter().any(|d| d.message.contains("macro `wrong`")),
        "{wrong:?}"
    );
    let outside = check("(, (= syntax (/ i syntax)))\n(@ (external \"other\" \"effect\") (: effect (-> (,) (,))))\n(@ macro (= unsafe (-> (, (: x (. syntax Syntax))) (. syntax Syntax) {(effect) x})))\n").unwrap_err();
    assert!(outside.iter().any(|d| d.is_error()), "{outside:?}");
}

#[test]
fn macro_modules_expand_in_import_order_and_reject_cycles() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/a.i"), "a = 1\n").unwrap();
    std::fs::write(dir.path().join("src/b.i"), "(a = app/a)\nb = 2\n").unwrap();
    std::fs::write(dir.path().join("src/c.i"), "(b = app/b)\nc = 3\n").unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let ordered = ilang_macro::module_order::order(&graph, &parsed).unwrap();
    let index = |path: &str| {
        let source = parsed.iter().find(|p| p.path == path).unwrap().source;
        ordered.iter().position(|id| *id == source).unwrap()
    };
    assert!(index("app/a") < index("app/b"));
    assert!(index("app/b") < index("app/c"));
    std::fs::write(dir.path().join("src/a.i"), "(c = app/c)\na = 1\n").unwrap();
    let (graph, _) = ilang_cli::load(dir.path(), false, true);
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    let codes: Vec<_> = diagnostics.iter().map(|d| d.code).collect();
    assert_eq!(codes, ["E0214"; 3], "{diagnostics:?}");
    assert!(ilang_macro::module_order::order(&graph, &parsed).is_err());
}

#[test]
fn item_phase_runs_imported_calls_and_preserves_written_types() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::BodyEngine, definition_world::DefinitionWorld, item_phase::expand_items,
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, emit keep empty)
(@ macro (= emit (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(= generated ~x))))
(@ macro (= keep (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))
(@ macro (= empty (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `{})))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(\n\tm = app/macros\n)\nm.emit(42)\n@m.keep\nf = () { 1 }\n@m.empty\nT = ()\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let mut ast = parsed
        .iter()
        .find(|p| p.source == source)
        .unwrap()
        .ast
        .clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let world = Arc::new(DefinitionWorld::new(&graph, &parsed));
    let transactions = expand_items(&mut engine, &mut ast, world).unwrap();
    assert_eq!(transactions.len(), 3);
    assert_eq!(ast.items.len(), 3);
    assert!(
        matches!(&ast.items[0].kind, ilang_syntax::ast::ItemKind::Bind(b) if matches!(&b.pattern.kind, ilang_syntax::ast::PatternKind::Var(name) if name == "generated"))
    );
    assert!(
        matches!(&ast.items[1].kind, ilang_syntax::ast::ItemKind::Bind(b) if matches!(&b.pattern.kind, ilang_syntax::ast::PatternKind::Var(name) if name == "f"))
    );
    assert!(
        matches!(&ast.items[2].kind, ilang_syntax::ast::ItemKind::TypeDef(t) if t.name.name == "T")
    );
    assert!(ast.items[2].attributes.is_empty());
}

#[test]
fn item_phase_retries_definition_after_a_later_item() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::BodyEngine, definition_world::DefinitionWorld, item_phase::expand_items,
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, ask make)
(@ macro (= ask (-> (, x) _ {(= d ((. syntax definition) x)) `{}})))
(@ macro (= make (-> (, x) _ `(= ~x Int))))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.ask(T)\nm.make(T)\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let mut ast = parsed
        .iter()
        .find(|p| p.source == source)
        .unwrap()
        .ast
        .clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let world = Arc::new(DefinitionWorld::new(&graph, &parsed));
    let transactions = expand_items(&mut engine, &mut ast, world).unwrap();
    assert_eq!(transactions.len(), 2);
    assert_eq!(ast.items.len(), 1);
    assert!(
        matches!(&ast.items[0].kind, ilang_syntax::ast::ItemKind::TypeDef(t) if t.name.name == "T")
    );
}

#[test]
fn item_phase_reports_each_unresolved_waiter_and_restores_the_module() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::BodyEngine,
        definition_world::DefinitionWorld,
        item_phase::{PhaseError, expand_items},
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, ask)
(@ macro (= ask (-> (, x) _ {(= d ((. syntax definition) x)) `{}})))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.ask(A)\nm.ask(B)\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let mut ast = parsed
        .iter()
        .find(|p| p.source == source)
        .unwrap()
        .ast
        .clone();
    let original = ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let world = Arc::new(DefinitionWorld::new(&graph, &parsed));
    let error = expand_items(&mut engine, &mut ast, world)
        .err()
        .expect("both runs must wait");
    let PhaseError::Waiting(waiting) = error else {
        panic!("unexpected {error:?}")
    };
    assert_eq!(waiting.len(), 2);
    assert!(matches!(waiting[0].node(), ilang_syntax::lisp::syntax::Node::Up(name) if name == "A"));
    assert!(matches!(waiting[1].node(), ilang_syntax::lisp::syntax::Node::Up(name) if name == "B"));
    assert_eq!(ast, original);
    assert_eq!(engine.scoped.text(), graph.sources.get(source).text);
}

#[test]
fn item_phase_rechecks_an_early_builtin_answer() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{
        body_engine::BodyEngine,
        definition_world::DefinitionWorld,
        item_phase::{PhaseError, expand_items},
        registry::Registry,
    };
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, replace)
(@ macro (= replace (-> (,) _ {(= d ((. syntax definition) `Result)) `(= Result Int)})))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.replace()\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let mut ast = parsed
        .iter()
        .find(|p| p.source == source)
        .unwrap()
        .ast
        .clone();
    let original = ast.clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let world = Arc::new(DefinitionWorld::new(&graph, &parsed));
    assert!(matches!(
        expand_items(&mut engine, &mut ast, world),
        Err(PhaseError::Changed { .. })
    ));
    assert_eq!(ast, original);
}

#[test]
fn item_phase_queries_the_expanded_generated_type() {
    use ilang_host::{macro_budget::MacroBudget, syntax::DefinitionReply};
    use ilang_macro::{
        body_engine::BodyEngine,
        definition_world::DefinitionWorld,
        item_phase::{Definitions, Resolution, Snapshot, expand_items},
        registry::Registry,
    };
    use ilang_syntax::lisp::{definition_schedule::Mode, scoped::ScopedSource};
    use std::sync::{Arc, Mutex};
    struct Recording {
        world: DefinitionWorld,
        answers: Mutex<Vec<Syntax>>,
    }
    impl Definitions for Recording {
        fn fresh_answer(&self) -> u64 {
            self.world.fresh_answer()
        }
        fn prepare(&self, snapshot: &Snapshot) {
            self.world.prepare(snapshot);
        }
        fn resolve(
            &self,
            snapshot: &Snapshot,
            in_run: &Syntax,
            result: &Syntax,
            mode: Mode,
            mark: u64,
            budget: &MacroBudget,
        ) -> Resolution {
            let resolution = self
                .world
                .resolve(snapshot, in_run, result, mode, mark, budget);
            if let DefinitionReply::Answer(answer) = &resolution.reply {
                self.answers.lock().unwrap().push(answer.clone());
            }
            resolution
        }
    }
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, ask make)
(@ macro (= typ (-> (,) _ `Int)))
(@ macro (= ask (-> (, x) _ {(= d ((. syntax definition) x)) `{}})))
(@ macro (= make (-> (, x) _ `(= ~x (typ)))))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.make(T)\nm.ask(T)\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let mut ast = parsed
        .iter()
        .find(|p| p.source == source)
        .unwrap()
        .ast
        .clone();
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(
        |at: &Syntax, _: &MacroBudget| DefinitionReply::CompileError {
            message: "unexpected query".into(),
            at: at.clone(),
        },
    );
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    let world = Arc::new(Recording {
        world: DefinitionWorld::new(&graph, &parsed),
        answers: Mutex::new(Vec::new()),
    });
    expand_items(&mut engine, &mut ast, world.clone()).unwrap();
    let answers = world.answers.lock().unwrap();
    assert_eq!(answers.len(), 1);
    let shown = ilang_syntax::lisp::show(&answers[0].to_datum());
    assert!(shown.contains("Int") && !shown.contains("typ"), "{shown}");
}

#[test]
fn project_expands_imported_macro_and_runs_generated_program() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n[wasm]\nexports = [\"app/main.value\"]\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, twice)\n(@ macro (= twice (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(+ ~x ~x))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\n(value)\nvalue = () { m.twice(21) }\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let expanded = ilang_macro::project::expand(&mut graph).unwrap();
    let checked = ilang_check::check_parsed(&graph, &expanded.parsed);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let wasm = ilang_wasm::compile(
        &graph,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        ilang_wasm::Options {
            tests: false,
            target: ilang_wasm::Target::Native,
        },
    )
    .unwrap();
    let program = ilang_host::Program::from_bytes(&wasm).unwrap();
    let mut instance = program
        .instantiate(ilang_host::HostOptions::default())
        .unwrap();
    let result = instance.call("app/main.value", &[]).unwrap();
    assert!(
        matches!(result, ilang_host::Outcome::Ok(ilang_host::Value::Int(ref value)) if value.to_string() == "42"),
        "{result:?}"
    );
    let built = ilang_cli::build(
        dir.path(),
        ilang_cli::BuildOptions {
            tests: false,
            opt: ilang_cli::Level::O0,
            offline: true,
            target: ilang_cli::Target::Native,
        },
    )
    .unwrap();
    let program = ilang_host::Program::from_bytes(&built.wasm).unwrap();
    let mut instance = program.instantiate(built.host_options()).unwrap();
    let result = instance.call("app/main.value", &[]).unwrap();
    assert!(
        matches!(result, ilang_host::Outcome::Ok(ilang_host::Value::Int(ref value)) if value.to_string() == "42"),
        "{result:?}"
    );
}

#[test]
fn successful_macro_note_is_a_compiler_note_not_a_warning() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, mark)\n(@ macro (= mark (-> (, x) (<- _ (, (: d (. syntax Diagnostics)))) {((. d note) \"hello\") x})))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.mark(1) }\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let notes = checked
        .diags
        .iter()
        .filter(|d| d.severity == ilang_package::Severity::Note)
        .collect::<Vec<_>>();
    assert_eq!(notes.len(), 1);
    assert_eq!(notes[0].message, "hello");
}

#[test]
fn cli_check_and_run_expand_imported_macros() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, twice)\n(@ macro (= twice (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(+ ~x ~x))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.twice(21) }\n",
    )
    .unwrap();
    for command in ["check", "run"] {
        let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
            .args([command, "--offline", "--project"])
            .arg(dir.path())
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{command}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

#[test]
fn cli_expands_imported_macro_with_standard_service() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, twice)\n(@ macro (= twice (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(+ ~x ~x))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros, i/stdio)\nmain = () { assert(m.twice(21) == 42) stdio.print(\"macro ok\") }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--opt", "0", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "macro ok");
}

#[test]
fn cli_expands_attribute_macros_before_checking() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, keep)\n(@ macro (= keep (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\n@m.keep\nvalue = () { 42 }\nmain = () { value() }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_runs_item_macro_with_exposed_caller_name() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, emit)\n(@ macro (= emit (-> (, x) (<- _ (, (: it (. syntax Items)))) {((. it expose) x) `(= ~x 42)})))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.emit(value)\nmain = () { value }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn a_later_macro_failure_keeps_an_earlier_committed_note() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, mark bad)\n(@ macro (= mark (-> (, x) (<- _ (, (: d (. syntax Diagnostics)))) {((. d note) \"earlier\") x})))\n(@ macro (= bad (-> (, x) _ `(= x 1))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.mark(1) m.bad(2) }\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    assert!(
        checked
            .diags
            .iter()
            .any(|d| d.severity == ilang_package::Severity::Note && d.message == "earlier"),
        "{:?}",
        checked.diags
    );
}

#[test]
fn checked_collection_validates_targets_and_duplicates() {
    use ilang_host::syntax::ItemRequest;
    use ilang_macro::{
        collections,
        session::{ItemOrigin, Transaction},
    };
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(anchor)\nanchor = ()\ngood = () { 42 }\nbad = (x : Int) { x }\nalias = good\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let checked = ilang_check::check_parsed(&graph, &parsed);
    assert!(
        checked.diags.iter().all(|d| !d.is_error()),
        "{:?}",
        checked.diags
    );
    let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
    let atom = |name: &str| {
        Syntax::from_datum(
            &parse(name).unwrap()[0],
            &Scope {
                module: source.0,
                marks: BTreeSet::new(),
            },
        )
    };
    let request = |target: &str| ItemRequest::Add {
        collection: atom("anchor"),
        target: atom(target),
        data: vec![("name".into(), "example".into())],
        at: atom("good"),
    };
    let transaction = |requests| Transaction {
        trace: "synthetic collection".into(),
        notes: vec![],
        requests,
        item_origin: Some(ItemOrigin {
            source: source.0,
            call: ilang_syntax::span::Span::new(0, 1),
            path: vec![0],
        }),
        mark: 0,
        location: None,
    };
    let program = checked.program.as_ref().unwrap();
    let typed = checked.types.as_ref().unwrap();
    let good = collections::resolve(
        &parsed,
        program,
        typed,
        &[transaction(vec![request("good")])],
    )
    .unwrap();
    assert_eq!(good.len(), 1);
    assert_eq!(program.def(good[0].target).name, "good");
    assert_eq!(good[0].data[0].1, "example");
    // The initialized value is called, so an alias is a valid
    // target. Keep scalar, nonempty-parameter and duplicate targets invalid.
    let alias = collections::resolve(
        &parsed,
        program,
        typed,
        &[transaction(vec![request("alias")])],
    )
    .unwrap();
    assert_eq!(alias.len(), 1);
    assert_eq!(program.def(alias[0].target).name, "alias");
    assert_eq!(alias[0].data[0].1, "example");
    for requests in [
        vec![request("bad")],
        vec![request("anchor")],
        vec![request("good"), request("good")],
    ] {
        assert!(collections::resolve(&parsed, program, typed, &[transaction(requests)]).is_err());
    }
}

#[test]
fn cli_retries_definition_queries_after_later_item_macros() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, ask make)\n(@ macro (= ask (-> (, x) _ {(= d ((. syntax definition) x)) `{}})))\n(@ macro (= make (-> (, x) _ `(= ~x Int))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.ask(T)\nm.make(T)\nmain = () { 1 }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_macro_stop_reports_call_site_and_template() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, bomb)\n(@ macro (= bomb (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `(panic \"boom\"))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.bomb(1) }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("boom")
            && stderr.contains("app/main:2:13")
            && stderr.contains("expanded from app/macros:3:"),
        "{stderr}"
    );
}

#[test]
fn cli_nested_macro_stop_preserves_outer_call_and_templates() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, outer)\n(@ macro (= inner (-> (, x) _ `(panic \"boom\"))))\n(@ macro (= outer (-> (, x) _ `(inner ~x))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.outer(1) }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("panic: boom")
            && stderr.contains("app/main:2:13")
            && stderr.contains("app/macros:3:"),
        "{stderr}"
    );
}

#[test]
fn collection_manifest_from_a_real_item_macro() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, emit)\n(@ macro (= emit (-> (, c x) (<- _ (, (: it (. syntax Items)))) {((. it add) c x [] x) `(= ~x (-> (,) _ {42}))})))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\n(anchor)\nanchor = ()\nm.emit(anchor, generated)\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let expanded = ilang_macro::project::expand(&mut graph).unwrap_or_else(|d| panic!("{d:?}"));
    let checked = ilang_check::check_parsed(&graph, &expanded.parsed);
    assert!(
        checked.diags.iter().all(|d| !d.is_error()),
        "{:?}",
        checked.diags
    );
    let entries = ilang_macro::collections::resolve(
        &expanded.parsed,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        &expanded.transactions,
    )
    .unwrap();
    assert_eq!(entries.len(), 1);
    assert_eq!(
        checked
            .program
            .as_ref()
            .unwrap()
            .def(entries[0].target)
            .name,
        "generated"
    );
}

#[test]
fn project_check_rejects_a_private_collection_binding() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, emit)\n(@ macro (= emit (-> (, c x) (<- _ (, (: it (. syntax Items)))) {((. it add) c x [] x) `(= ~x (-> (,) _ {42}))})))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nanchor = ()\nm.emit(anchor, generated)\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        checked
            .diags
            .iter()
            .any(|d| d.is_error() && d.message.contains("collection must resolve")),
        "{:?}",
        checked.diags
    );
}

#[test]
fn definition_query_reads_expanded_type_from_dependency() {
    use ilang_host::{macro_budget::MacroBudget, syntax::DefinitionReply};
    use ilang_macro::{
        definition_world::DefinitionWorld,
        item_phase::{Definitions, Snapshot},
    };
    use ilang_syntax::lisp::definition_schedule::Mode;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, make)\n(@ macro (= typ (-> (,) _ `Int)))\n(@ macro (= make (-> (, x) _ `(= ~x (typ)))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/types.i"),
        "(m = app/macros)\n(T)\nm.make(T)\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "((T) = app/types)\nvalue = 1\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let expanded = ilang_macro::project::expand(&mut graph).unwrap_or_else(|d| panic!("{d:?}"));
    let module = expanded
        .parsed
        .iter()
        .find(|p| p.path == "app/main")
        .unwrap();
    let snapshot = Snapshot {
        module: module.ast.clone(),
        ready: vec![true; module.ast.items.len()],
        scoped: module.scoped.clone().unwrap(),
        source: module.source.0,
        other_runs: false,
        active: None,
        epoch: 0,
        item_overrides: Default::default(),
    };
    let world = DefinitionWorld::new(&graph, &expanded.parsed);
    world.prepare(&snapshot);
    let query = Syntax::from_datum(
        &parse("T").unwrap()[0],
        &Scope {
            module: module.source.0,
            marks: BTreeSet::new(),
        },
    );
    let answer = world.resolve(
        &snapshot,
        &query,
        &query,
        Mode::Normal,
        999,
        &MacroBudget::default(),
    );
    let DefinitionReply::Answer(answer) = answer.reply else {
        panic!("expected a definition answer")
    };
    let shown = ilang_syntax::lisp::show(&answer.to_datum());
    assert!(shown.contains("Int") && !shown.contains("typ"), "{shown}");
}

#[test]
fn shared_macro_code_reads_each_callers_definition_context() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, (= syntax (/ i syntax)))\n(, read)\n(@ macro (= read (-> (, x) _ (|> ((. syntax definition) x) (& (-> (, `(= ~name ~value)) _ value) (-> (, _) _ (panic \"expected binding\")))))))\n",
    )
    .unwrap();
    for (module, ty, value) in [("a", "Int", "20"), ("b", "String", "\"b\"")] {
        std::fs::write(
            dir.path().join(format!("src/{module}.i")),
            format!("(m = app/macros)\n(result)\nT = {ty}\nresult : m.read(T) = {value}\n"),
        )
        .unwrap();
    }
    std::fs::write(
        dir.path().join("src/main.i"),
        "(app/a, app/b)\nmain = () { assert(a.result == 20) assert(b.result == \"b\") }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_queries_a_dependency_type_after_its_type_macro_expands() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, make check)\n(@ macro (= typ (-> (,) _ `Int)))\n(@ macro (= make (-> (, x) _ `(= ~x (typ)))))\n(@ macro (= check (-> (, x) _ (|> ((. syntax definition) x) (& (-> (, `(= T Int)) _ `{}) (-> (, _) _ (panic \"wrong definition\")))))))\n").unwrap();
    std::fs::write(
        dir.path().join("src/types.i"),
        "(m = app/macros)\n(T)\nm.make(T)\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros, (T) = app/types)\nm.check(T)\nmain = () { 1 }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn collection_error_from_template_points_at_call() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, emit)\n(@ macro (= emit (-> (, x) (<- _ (, (: it (. syntax Items)))) {((. it add) `missing x [] x) `(= ~x (-> (,) _ {42}))})))\n").unwrap();
    let source_text = "(m = app/macros)\nm.emit(generated)\n";
    std::fs::write(dir.path().join("src/main.i"), source_text).unwrap();
    let (mut graph, _) = ilang_cli::load(dir.path(), false, true);
    let expanded = ilang_macro::project::expand(&mut graph).unwrap_or_else(|d| panic!("{d:?}"));
    let checked = ilang_check::check_parsed(&graph, &expanded.parsed);
    let errors = ilang_macro::collections::resolve(
        &expanded.parsed,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        &expanded.transactions,
    )
    .unwrap_err();
    let main = expanded
        .parsed
        .iter()
        .find(|p| p.path == "app/main")
        .unwrap();
    assert_eq!(errors[0].source, Some(main.source));
    assert_eq!(
        errors[0].span.start as usize,
        source_text.find("m.emit").unwrap()
    );
}

#[test]
fn item_collection_resolves_qualified_import() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, emit)\n(@ macro (= emit (-> (, c x) (<- _ (, (: it (. syntax Items)))) {((. it add) c x [] x) `(= ~x (-> (,) _ {42}))})))\n").unwrap();
    std::fs::write(dir.path().join("src/anchors.i"), "(anchor)\nanchor = ()\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros, a = app/anchors)\nm.emit(a.anchor, generated)\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let expanded = ilang_macro::project::expand(&mut graph).unwrap_or_else(|d| panic!("{d:?}"));
    let checked = ilang_check::check_parsed(&graph, &expanded.parsed);
    assert!(
        checked.diags.iter().all(|d| !d.is_error()),
        "{:?}",
        checked.diags
    );
    let entries = ilang_macro::collections::resolve(
        &expanded.parsed,
        checked.program.as_ref().unwrap(),
        checked.types.as_ref().unwrap(),
        &expanded.transactions,
    )
    .unwrap();
    assert_eq!(entries.len(), 1);
    assert_eq!(
        checked
            .program
            .as_ref()
            .unwrap()
            .module(entries[0].collection.module)
            .path,
        "app/anchors"
    );
}

#[test]
fn a_macro_cannot_be_used_in_its_defining_module() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(@ macro (= id (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n(= f (-> (,) _ (id 1)))\n").unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        checked
            .diags
            .iter()
            .any(|d| d.is_error() && d.message.contains("cannot be used in the module")),
        "{:?}",
        checked.diags
    );
}

/// The error of a macro result whose template is in `macros.is`: it is
/// reported at the written call `call` of `main.i`, with a note at
/// `template` in `macros.is`. The template comes after a long
/// comment, so its position is past the end of the caller's text.
fn template_error_is_at_the_call(
    macros: &str,
    main: &str,
    message: &str,
    call: &str,
    template: &str,
) {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    let template_text = format!("// {}\n{macros}", "padding ".repeat(40));
    std::fs::write(dir.path().join("src/macros.is"), &template_text).unwrap();
    std::fs::write(dir.path().join("src/main.i"), main).unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, _) = ilang_check::parse(&graph);
    let source_of = |path: &str| parsed.iter().find(|p| p.path == path).unwrap().source;
    let (main_id, macros_id) = (source_of("app/main"), source_of("app/macros"));
    let checked = ilang_macro::project::check(&mut graph);
    let error = checked
        .diags
        .iter()
        .find(|d| d.is_error() && d.message.contains(message))
        .unwrap_or_else(|| panic!("{:?}", checked.diags));
    assert_eq!(error.source, Some(main_id), "{error:?}");
    assert_eq!(
        error.span.start as usize,
        main.find(call).unwrap(),
        "{error:?}"
    );
    assert!((error.span.end as usize) <= main.len(), "{error:?}");
    let note = error
        .related
        .iter()
        .find(|n| n.message.contains("template"))
        .unwrap_or_else(|| panic!("{error:?}"));
    assert_eq!(note.source, macros_id, "{note:?}");
    assert_eq!(
        note.span.start as usize,
        template_text.find(template).unwrap(),
        "{note:?}"
    );
    assert!(
        error
            .related
            .iter()
            .all(|n| !n.message.contains("not recorded")),
        "{error:?}"
    );
}

/// An item macro whose output defines a macro is a form error.
#[test]
fn macro_defined_by_an_expansion_is_reported_at_the_call_site() {
    template_error_is_at_the_call(
        "(, gen)\n(@ macro (= gen (-> (,) _ `(@ macro (= inner (-> (,) _ 1))))))\n",
        "((gen) = app/macros)\ngen()\n",
        "cannot define a macro",
        "gen()",
        "(@ macro (= inner",
    );
}

/// A call in a template that does not fit the parameters of its macro is
/// reported at the written call, not at the template's position read in the
/// caller's file.
#[test]
fn a_template_call_with_the_wrong_arguments_is_reported_at_the_call_site() {
    template_error_is_at_the_call(
        "(, outer inner)\n(@ macro (= inner (-> (, x) _ x)))\n(@ macro (= outer (-> (,) _ `(inner 1 2))))\n",
        "(m = app/macros)\nmain = () { m.outer() }\n",
        "does not match its parameters",
        "m.outer()",
        "(inner 1 2)",
    );
}

/// A result of the wrong form for its position is reported at the call.
#[test]
fn a_template_of_the_wrong_form_is_reported_at_the_call_site() {
    template_error_is_at_the_call(
        "(, bad)\n(@ macro (= bad (-> (,) _ `(= x 1))))\n",
        "(m = app/macros)\nmain = () { m.bad() }\n",
        "is not an expression form",
        "m.bad()",
        "(= x 1)",
    );
}

/// A result of the wrong form from a call that a template made is reported
/// at the outermost written call, as every other error of that call is.
#[test]
fn a_nested_template_of_the_wrong_form_is_reported_at_the_written_call() {
    template_error_is_at_the_call(
        "(, outer bad)\n(@ macro (= bad (-> (,) _ `(= x 1))))\n(@ macro (= outer (-> (,) _ `(bad))))\n",
        "(m = app/macros)\nmain = () { m.outer() }\n",
        "is not an expression form",
        "m.outer()",
        "(= x 1)",
    );
}

/// Nested expansion stops at depth 256, at the written call.
#[test]
fn expansion_past_depth_256_is_reported_at_the_written_call() {
    template_error_is_at_the_call(
        "(, again)\n(@ macro (= again (-> (,) _ `(again))))\n",
        "(m = app/macros)\nmain = () { m.again() }\n",
        "exceeds depth 256",
        "m.again()",
        "(again)",
    );
}

/// An export request for a name that the template made is reported at the
/// call.
#[test]
fn a_template_name_in_an_export_request_is_reported_at_the_call_site() {
    template_error_is_at_the_call(
        "(, (= syntax (/ i syntax)))\n(, publish)\n(@ macro (= publish (-> (, item) (<- _ (, (: items (. syntax Items)))) {((. items expose) `hidden) item})))\n",
        "(m = app/macros)\n@m.publish\nx = 1\nmain = () { () }\n",
        "an export request needs",
        "@m.publish",
        "hidden",
    );
}

#[test]
fn direct_value_detection_handles_deep_macro_output_on_a_small_stack() {
    std::thread::Builder::new()
        .stack_size(256 * 1024)
        .spawn(|| {
            use ilang_macro::{body_engine::BodyEngine, body_walk::Hook, registry::Registry};
            use ilang_syntax::{
                ast::{DItem, Expr, ExprKind},
                lisp::scoped::ScopedSource,
                span::Span,
            };
            use std::sync::Arc;
            let dir = tempfile::tempdir().unwrap();
            std::fs::write(
                dir.path().join("i.toml"),
                format!(
                    "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
                    library_dependencies()
                ),
            )
            .unwrap();
            std::fs::create_dir(dir.path().join("src")).unwrap();
            std::fs::write(dir.path().join("src/main.i"), "main = () { () }\n").unwrap();
            let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
            assert!(diagnostics.is_empty());
            let (parsed, diagnostics) = ilang_check::parse(&graph);
            assert!(diagnostics.is_empty());
            let registry = Registry::new(&graph, &parsed).unwrap();
            let source = parsed.iter().find(|p| p.path == "app/main").unwrap().source;
            let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
            let mut session = ilang_macro::session::Session::default();
            let mut engine = BodyEngine::new(
                &graph,
                &parsed,
                &registry,
                source,
                scoped,
                Arc::new(|_, _| panic!("not invoked")),
                &mut session,
            );
            let span = Span::new(0, 1);
            let mut expr = Expr {
                kind: ExprKind::Int(1u32.into()),
                span: span.into(),
            };
            for _ in 0..20_000 {
                expr = Expr {
                    kind: ExprKind::Data(vec![DItem::Pos(expr)]),
                    span: span.into(),
                };
            }
            assert!(engine.is_direct(&expr, &[], 0));
        })
        .unwrap()
        .join()
        .unwrap();
}

#[test]
fn unused_compile_time_helper_does_not_break_a_normal_program() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/helpers.is"),
        "(= quoted (-> (,) _ `hello))\n",
    )
    .unwrap();
    std::fs::write(dir.path().join("src/main.i"), "main = () { 1 }\n").unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_runs_task_scope_inside_expanded_macro_argument() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, id)\n(@ macro (= id (-> (, (: x (. syntax Syntax))) (. syntax Syntax) x)))\n").unwrap();
    std::fs::write(dir.path().join("src/main.i"), "(i/task, m = app/macros)\nmain = () {\n  result = m.id(task.scope((s) {\n    t = task.go(s, () { 7 })\n    task.join(t)\n  }))\n  assert(result == 7)\n}\n").unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn body_engine_expands_real_macro_under_deep_mixed_body() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{body_engine::BodyEngine, body_walk, registry::Registry};
    use ilang_syntax::{
        ast::{Block, DItem, Expr, ExprKind, ItemKind, Stmt},
        lisp::scoped::ScopedSource,
        span::Span,
    };
    use std::sync::Arc;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, outer)\n(@ macro (= outer (-> (, (: x (. syntax Syntax))) (. syntax Syntax) `123)))\n").unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nf = () { m.outer(unknown()) }\n",
    )
    .unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let registry = Registry::new(&graph, &parsed).unwrap();
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let source = module.source;
    let mut ast = module.ast.clone();
    let ItemKind::Bind(binding) = &mut ast.items[0].kind else {
        panic!()
    };
    let ExprKind::Chain(functions) = &mut binding.value.kind else {
        panic!()
    };
    let function = &mut functions[0];
    let Stmt::Expr(value) = &mut function.body.stmts[0] else {
        panic!()
    };
    let mut tree = std::mem::replace(
        value,
        Expr {
            kind: ExprKind::Data(vec![]),
            span: Span::default().into(),
        },
    );
    for index in 0..10_000 {
        let span = tree.span;
        tree = Expr {
            span,
            kind: if index % 2 == 0 {
                ExprKind::Data(vec![DItem::Pos(tree)])
            } else {
                ExprKind::Block(Block {
                    stmts: vec![Stmt::Expr(tree)],
                    span,
                })
            },
        };
    }
    *value = tree;
    let scoped = ScopedSource::new(graph.sources.get(source).text.clone());
    let resolver = Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
        DefinitionReply::CompileError {
            message: "unexpected definition".into(),
            at: at.clone(),
        }
    });
    let mut session = ilang_macro::session::Session::default();
    let mut engine = BodyEngine::new(
        &graph,
        &parsed,
        &registry,
        source,
        scoped,
        resolver,
        &mut session,
    );
    body_walk::expressions(&mut ast, &mut engine).unwrap();
    let ItemKind::Bind(binding) = &ast.items[0].kind else {
        panic!()
    };
    let ExprKind::Chain(functions) = &binding.value.kind else {
        panic!()
    };
    let function = &functions[0];
    let mut value = match &function.body.stmts[0] {
        Stmt::Expr(value) => value,
        _ => panic!(),
    };
    for index in (0..10_000).rev() {
        value = if index % 2 == 0 {
            let ExprKind::Data(items) = &value.kind else {
                panic!()
            };
            let DItem::Pos(child) = &items[0] else {
                panic!()
            };
            child
        } else {
            let ExprKind::Block(block) = &value.kind else {
                panic!()
            };
            let Stmt::Expr(child) = &block.stmts[0] else {
                panic!()
            };
            child
        };
    }
    assert!(matches!(&value.kind, ExprKind::Int(n) if n.to_string() == "123"));
    assert!(engine.scoped.origin(value.span.0).is_some());
}

#[test]
fn definition_query_charges_source_before_constructing_answer() {
    use ilang_host::{
        macro_budget::{Limit, Limits, MacroBudget},
        syntax::DefinitionReply,
    };
    use ilang_macro::{
        definition_world::DefinitionWorld,
        item_phase::{Definitions, Snapshot},
    };
    use ilang_syntax::lisp::{definition_schedule::Mode, scoped::ScopedSource};
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    let text = format!("T = {}\n", "X".repeat(20_000));
    std::fs::write(dir.path().join("src/main.i"), text).unwrap();
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let (parsed, diagnostics) = ilang_check::parse(&graph);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
    let snapshot = Snapshot {
        module: module.ast.clone(),
        ready: vec![true; module.ast.items.len()],
        scoped: ScopedSource::new(graph.sources.get(module.source).text.clone()),
        source: module.source.0,
        other_runs: false,
        active: None,
        epoch: 0,
        item_overrides: Default::default(),
    };
    let world = DefinitionWorld::new(&graph, &parsed);
    world.prepare(&snapshot);
    let query = Syntax::from_datum(
        &parse("T").unwrap()[0],
        &Scope {
            module: module.source.0,
            marks: BTreeSet::new(),
        },
    );
    let budget = MacroBudget::new(Limits {
        work: 100_000,
        allocation: 100_000,
        frames: 100,
    });
    let result = world.resolve(&snapshot, &query, &query, Mode::Normal, 99, &budget);
    assert!(matches!(result.reply, DefinitionReply::CompileError { .. }));
    assert!(matches!(
        budget.exceeded(),
        Some(Limit::Work | Limit::Allocation)
    ));
}

#[test]
fn real_macro_definition_query_stops_before_oversize_source_construction() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/macros.is"), "(, (= syntax (/ i syntax)))\n(, ask)\n(@ macro (= ask (-> (, x) _ {(= d ((. syntax definition) x)) `{}})))\n").unwrap();
    let source = format!(
        "(m = app/macros)\nT = {}\nm.ask(T)\n",
        "X".repeat(9_000_000)
    );
    std::fs::write(dir.path().join("src/main.i"), source).unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let errors = match ilang_macro::project::expand(&mut graph) {
        Ok(_) => panic!("oversize definition should exceed budget"),
        Err(errors) => errors,
    };
    assert!(
        errors.iter().any(|e| e.message.contains("limit exceeded")),
        "{errors:?}"
    );
}

#[test]
fn definition_budget_does_not_depend_on_unrelated_source() {
    use ilang_host::{
        macro_budget::{Limits, MacroBudget},
        syntax::DefinitionReply,
    };
    use ilang_macro::{
        definition_world::DefinitionWorld,
        item_phase::{Definitions, Snapshot},
    };
    use ilang_syntax::lisp::{definition_schedule::Mode, scoped::ScopedSource};
    let mut usages = Vec::new();
    for suffix in [String::new(), format!("// {}\n", "x".repeat(20_000))] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
                library_dependencies()
            ),
        )
        .unwrap();
        std::fs::create_dir(dir.path().join("src")).unwrap();
        std::fs::write(dir.path().join("src/main.i"), format!("T = Int\n{suffix}")).unwrap();
        let (graph, _) = ilang_cli::load(dir.path(), false, true);
        let (parsed, diagnostics) = ilang_check::parse(&graph);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
        let snapshot = Snapshot {
            module: module.ast.clone(),
            ready: vec![true; module.ast.items.len()],
            scoped: ScopedSource::new(graph.sources.get(module.source).text.clone()),
            source: module.source.0,
            other_runs: false,
            active: None,
            epoch: 0,
            item_overrides: Default::default(),
        };
        let world = DefinitionWorld::new(&graph, &parsed);
        world.prepare(&snapshot);
        let query = Syntax::from_datum(
            &parse("T").unwrap()[0],
            &Scope {
                module: module.source.0,
                marks: BTreeSet::new(),
            },
        );
        let budget = MacroBudget::new(Limits {
            work: 10_000,
            allocation: 10_000,
            frames: 100,
        });
        let result = world.resolve(&snapshot, &query, &query, Mode::Normal, 99, &budget);
        assert!(
            matches!(result.reply, DefinitionReply::Answer(_)),
            "{:?}",
            budget.exceeded()
        );
        usages.push(budget.usage());
    }
    assert_eq!(usages[0], usages[1]);
}

#[test]
fn lisp_definition_budget_excludes_unrelated_items() {
    use ilang_host::{
        macro_budget::{Limits, MacroBudget},
        syntax::DefinitionReply,
    };
    use ilang_macro::{
        definition_world::DefinitionWorld,
        item_phase::{Definitions, Snapshot},
    };
    use ilang_syntax::lisp::{definition_schedule::Mode, scoped::ScopedSource};
    let mut usages = Vec::new();
    for suffix in [
        String::new(),
        format!("(= other \"{}\")\n", "x".repeat(20_000)),
    ] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
                library_dependencies()
            ),
        )
        .unwrap();
        std::fs::create_dir(dir.path().join("src")).unwrap();
        std::fs::write(
            dir.path().join("src/main.is"),
            format!("(= T Int)\n{suffix}"),
        )
        .unwrap();
        let (graph, _) = ilang_cli::load(dir.path(), false, true);
        let (parsed, diagnostics) = ilang_check::parse(&graph);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
        let snapshot = Snapshot {
            module: module.ast.clone(),
            ready: vec![true; module.ast.items.len()],
            scoped: ScopedSource::new(graph.sources.get(module.source).text.clone()),
            source: module.source.0,
            other_runs: false,
            active: None,
            epoch: 0,
            item_overrides: Default::default(),
        };
        let world = DefinitionWorld::new(&graph, &parsed);
        world.prepare(&snapshot);
        let query = Syntax::from_datum(
            &parse("T").unwrap()[0],
            &Scope {
                module: module.source.0,
                marks: BTreeSet::new(),
            },
        );
        let budget = MacroBudget::new(Limits {
            work: 10_000,
            allocation: 10_000,
            frames: 100,
        });
        assert!(matches!(
            world
                .resolve(&snapshot, &query, &query, Mode::Normal, 99, &budget)
                .reply,
            DefinitionReply::Answer(_)
        ));
        usages.push(budget.usage());
    }
    assert_eq!(usages[0], usages[1]);
}

#[test]
fn macro_output_over_frame_budget_reports_the_limit() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, deep)
(= nest (-> (, (: n Int) (: x (. syntax Syntax))) (. syntax Syntax) (|> n (& (-> (, 0) _ x) (-> (, _) _ (nest (- n 1) ((. syntax make) ((. syntax Node) ((. syntax Square) [x])) x)))))))
(@ macro (= deep (-> (, x) _ (nest 10000 x))))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nmain = () { m.deep(1) }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["check", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("macro `deep`") && stderr.contains("frame limit exceeded"),
        "{stderr}"
    );
}

#[test]
fn definition_query_reads_a_member_exported_through_its_sum() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/types.i"),
        "(m = app/macros)\n(T(..))\nC = (m.typ())\nD = ()\nT = C | D\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, inspect typ)
(@ macro (= typ (-> (,) _ `Int)))
(@ macro (= inspect (-> (, x) _
    (|> ((. syntax definition) x)
        (& (-> (, `(= C (, Int))) _ `42)
           (-> (, _) _ (panic "expected the written member definition")))))))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros, types = app/types)\nmain = () { assert(m.inspect(types.C) == 42) }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn definition_query_reads_an_absorbed_generated_sum_member() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        r#"(, (= syntax (/ i syntax)))
(, emit check typ)
(@ macro (= typ (-> (,) _ `Int)))
(@ macro (= check (-> (, x) _
    (|> ((. syntax definition) x)
        (& (-> (, `(= C (, Int))) _ `{})
           (-> (, _) _ (panic "expected the generated member definition")))))))
(@ macro (= emit (-> (,) _
    `{(= C (, (typ))) (= D (,)) (= T (| C D)) (check C)})))
"#,
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nm.emit()\nmain = () { () }\n",
    )
    .unwrap();
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["check", "--offline", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn multi_shape_arguments_keep_the_written_tree_in_both_surfaces() {
    for (extension, source) in [
        (
            "i",
            "(m = app/macros)\nf = m.id((x) { x } & (x, y) { x + y })\nmain = () { assert(f(3) == 3) assert(f(3, 4) == 7) }\n",
        ),
        (
            "is",
            "(, (= m (/ app macros)))\n(= f ((. m id) (& (-> (, x) _ x) (-> (, x y) _ (+ x y)))))\n(= main (-> (,) _ {(assert (== (f 3) 3)) (assert (== (f 3 4) 7))}))\n",
        ),
    ] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
                library_dependencies()
            ),
        )
        .unwrap();
        std::fs::create_dir(dir.path().join("src")).unwrap();
        std::fs::write(
            dir.path().join("src/macros.is"),
            "(, id)\n(@ macro (= id (-> (, e) _ e)))\n",
        )
        .unwrap();
        std::fs::write(dir.path().join(format!("src/main.{extension}")), source).unwrap();
        let output = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
            .args(["run", "--offline", "--project"])
            .arg(dir.path())
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{extension}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

#[test]
fn type_macro_does_not_reclassify_a_written_definition_head() {
    // An alias pattern is classified before its right side expands.
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, id)\n(@ macro (= id (-> (, e) _ e)))\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("src/main.i"),
        "(m = app/macros)\nvalue = 1\nAlias(A) = m.id(value)\nmain = () { () }\n",
    )
    .unwrap();
    let (mut graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        checked
            .diags
            .iter()
            .any(|d| d.code == ilang_check::code::TYPE_PARAM_UNUSED),
        "{:?}",
        checked.diags
    );
    assert!(
        !checked
            .diags
            .iter()
            .any(|d| d.code == ilang_check::code::UNKNOWN_TYPE),
        "{:?}",
        checked.diags
    );
}

#[test]
fn type_macro_keeps_its_standalone_need_channel() {
    use ilang_host::syntax::DefinitionReply;
    use ilang_macro::{body_engine::BodyEngine, registry::Registry};
    use ilang_syntax::lisp::scoped::ScopedSource;
    use std::sync::Arc;
    // Keep the complete five answers as the independent historical oracle.
    // The production engine reads source nodes directly; its
    // standalone function-need and grouping boundaries remain asserted.
    let oracle: serde_json::Value =
        serde_json::from_str(include_str!("fixtures/type_macro_engine_boundary.json")).unwrap();
    let cases = oracle["cases"].as_array().unwrap();
    assert_eq!(cases.len(), 5);
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!(
            "name = \"app\"\nhostcall = true\nlibrary-rows = true\n{}",
            library_dependencies()
        ),
    )
    .unwrap();
    std::fs::create_dir(dir.path().join("src")).unwrap();
    std::fs::write(
        dir.path().join("src/macros.is"),
        "(, id ignore)\n(@ macro (= id (-> (, e) _ e)))\n(@ macro (= ignore (-> (, e) _ `Int)))\n",
    )
    .unwrap();
    for (case, text) in [
        "(m = app/macros)\nf = <N>(g: (Int) <- N -> Int) {\n  x: m.id((Int) <- N -> Int) = g\n  x\n}\n",
        "(m = app/macros)\nf = <N>(g) {\n  x: m.id((Int) <- N -> Int) = g\n  x\n}\n",
        "(m = app/macros)\nf = m.id((x) { x } & (x, y) { x + y })\n",
        "(m = app/macros)\nC = ()\nD = ()\nT = m.id(C | D)\n",
        "(m = app/macros)\nC = ()\nT = C\nf: m.ignore(C) = 1\n",
    ].into_iter().enumerate() {
        std::fs::write(dir.path().join("src/main.i"), text).unwrap();
        let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let (parsed, diagnostics) = ilang_check::parse(&graph);
        assert!(diagnostics.is_empty(), "{diagnostics:?}");
        let module = parsed.iter().find(|p| p.path == "app/main").unwrap();
        let registry = Registry::new(&graph, &parsed).unwrap();
            let mut session = ilang_macro::session::Session::default();
            let mut engine = BodyEngine::new(
                &graph,
                &parsed,
                &registry,
                module.source,
                ScopedSource::new(text.into()),
                Arc::new(|at: &Syntax, _: &ilang_host::macro_budget::MacroBudget| {
                    DefinitionReply::CompileError {
                        message: "unexpected definition".into(),
                        at: at.clone(),
                    }
                }),
                &mut session,
            );
        let lowered = {
                let mut tree = module.ast.clone();
                for item in &mut tree.items {
                    if let ilang_syntax::ast::ItemKind::TypeDef(def) = &mut item.kind {
                        ilang_macro::body_walk::type_definition(def, &mut engine).unwrap();
                    }
                }
                ilang_macro::body_walk::expressions(&mut tree, &mut engine).unwrap();
                let facts = ilang_syntax::facts::SourceFacts::capture_module(&module.ast, false).0;
                migration_syntax::syn3::lower::lower_with_transition(
                    &tree,
                    false,
                    Some(engine.scoped.original_len()),
                    &migration_syntax::syn3::lower::Transition::from_native(&facts),
                    Some(&migration_syntax::syn3::lower::Transition::from_native(engine.scoped.facts())),
                )
                .0
                    };
        let actual = migration_syntax::print::print_module(&lowered);
        assert_eq!(cases[case]["source"].as_str().unwrap(), text);
        // Err is removed; errors are ordinary Fail
        // entries of the one need. Project only that deleted synthetic
        // carrier from the independent historical oracle. Keep every
        // macro/standalone-type/grouping boundary byte for byte.
        let historical = cases[case]["expected_old"].as_str().unwrap();
        assert_eq!(historical.matches(", N%E").count(), usize::from(case < 2));
        let expected = historical.replace(", N%E", "").replace(" ^ N%E", "");
        assert!(!actual.contains("N%E"), "removed carrier: {actual}");
        assert_eq!(
            actual, expected,
            "expansion must retain its lowering boundary: {text}"
        );
    }
}

#[test]
fn portable_macro_hash_matches_the_specification_vectors() {
    let project = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/spec/14.9/mp09_portable_hash");
    let (mut graph, ds) = ilang_cli::load(&project, false, true);
    assert!(
        !ds.iter().any(ilang_package::Diagnostic::is_error),
        "{ds:?}"
    );
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        !checked
            .diags
            .iter()
            .any(ilang_package::Diagnostic::is_error),
        "{}",
        graph.sources.render_all(&checked.diags).join("\n")
    );
}

#[test]
fn syntax_macro_call_labels_require_explicit_parameter_labels() {
    for (case, pass) in [("mp10_positional", false), ("mp10_explicit_label", true)] {
        let project = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../tests/spec/14.5")
            .join(case);
        let (mut graph, ds) = ilang_cli::load(&project, false, true);
        assert!(
            !ds.iter().any(ilang_package::Diagnostic::is_error),
            "{ds:?}"
        );
        let checked = ilang_macro::project::check(&mut graph);
        let errors = graph.sources.render_all(&checked.diags).join("\n");
        assert_eq!(
            !checked
                .diags
                .iter()
                .any(ilang_package::Diagnostic::is_error),
            pass,
            "{errors}"
        );
        if !pass {
            assert!(errors.contains("label does not match"), "{errors}");
        }
    }
}

#[test]
fn unresolved_current_module_definitions_wait_for_item_expansion_to_settle() {
    let macros = include_str!("../../../tests/spec/14.7/mp13_forward_definition/src/macros.is");
    for items in [
        "m.inspect(T)\nm.emit(T)",
        "m.emit(T)\nm.inspect(T)",
        "m.inspect(Missing)\nm.emit(T)",
    ] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("src")).unwrap();
        std::fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"probe\"\nhostcall = true\n{}",
                library_dependencies()
            ),
        )
        .unwrap();
        std::fs::write(dir.path().join("src/macros.is"), macros).unwrap();
        std::fs::write(
            dir.path().join("src/main.i"),
            format!("(m = probe/macros)\n{items}\nmain = () {{ () }}\n"),
        )
        .unwrap();
        let (mut graph, ds) = ilang_cli::load(dir.path(), false, true);
        assert!(
            !ds.iter().any(ilang_package::Diagnostic::is_error),
            "{ds:?}"
        );
        let checked = ilang_macro::project::check(&mut graph);
        let errors = graph.sources.render_all(&checked.diags).join("\n");
        if items.contains("Missing") {
            assert!(
                checked
                    .diags
                    .iter()
                    .any(ilang_package::Diagnostic::is_error),
                "{errors}"
            );
            assert!(
                errors.contains("Missing") && errors.contains("no definition"),
                "{errors}"
            );
        } else {
            assert!(
                !checked
                    .diags
                    .iter()
                    .any(ilang_package::Diagnostic::is_error),
                "{errors}"
            );
        }
    }
}

#[test]
fn marked_local_parameter_can_shadow_a_macro_module_top_level_name() {
    let project = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/spec/14.6/mp16_local_shadowing");
    let (mut graph, ds) = ilang_cli::load(&project, false, true);
    assert!(
        !ds.iter().any(ilang_package::Diagnostic::is_error),
        "{ds:?}"
    );
    let checked = ilang_macro::project::check(&mut graph);
    assert!(
        !checked
            .diags
            .iter()
            .any(ilang_package::Diagnostic::is_error),
        "{}",
        graph.sources.render_all(&checked.diags).join("\n")
    );
}
