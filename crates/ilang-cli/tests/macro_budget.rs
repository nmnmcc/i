//! Resource accounting is a property of the macro language, not Wasm fuel.
#[path = "common/test_project.rs"]
mod test_project;
use ilang_host::macro_budget::{Limit, Limits, MacroBudget, Usage};
use ilang_host::{HostImports, HostOptions, Outcome, Program};

fn compile(source: &str, optimize: bool) -> Vec<u8> {
    compile_project(
        source,
        "name = \"app\"\n",
        optimize,
        ilang_wasm::Target::Native,
    )
}

fn compile_project(
    source: &str,
    manifest: &str,
    optimize: bool,
    target: ilang_wasm::Target,
) -> Vec<u8> {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("i.toml"), manifest).unwrap();
    test_project::depend_on_library(dir.path());
    std::fs::create_dir_all(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.i"), source).unwrap();
    let (graph, diags) = ilang_package::load(dir.path());
    assert!(diags.is_empty(), "{diags:?}");
    let checked = ilang_check::check(&graph);
    let errors: Vec<_> = checked.diags.iter().filter(|d| d.is_error()).collect();
    assert!(errors.is_empty(), "{errors:?}");
    let (wasm, _) = ilang_wasm::compile_macro(
        &graph,
        checked.outcome.program().unwrap(),
        checked.outcome.types().unwrap(),
        ilang_wasm::Options {
            target,
            ..Default::default()
        },
    )
    .unwrap();
    if optimize {
        ilang_cli::optimize(&wasm, ilang_binaryen::Level::O2).unwrap()
    } else {
        wasm
    }
}

fn call(wasm: &[u8], n: i64) -> (Outcome, Usage) {
    let budget = MacroBudget::default();
    let mut imports = HostImports::default();
    imports.set_macro_budget(budget.clone());
    let program = Program::from_bytes(wasm).unwrap();
    let mut instance = program.instantiate(HostOptions::new(imports)).unwrap();
    let outcome = instance
        .call("app/main.measure", &[ilang_host::Value::Int(n.into())])
        .unwrap();
    (outcome, budget.usage())
}

fn run(wasm: &[u8], limits: Limits) -> (Result<Outcome, anyhow::Error>, MacroBudget) {
    let budget = MacroBudget::new(limits);
    let mut imports = HostImports::default();
    imports.set_macro_budget(budget.clone());
    let outcome = Program::from_bytes(wasm)
        .unwrap()
        .run_entry(HostOptions::new(imports));
    (outcome, budget)
}

#[test]
fn charges_are_identical_before_and_after_optimization() {
    let source = "f = (n) { n |> (0) { [\"end\"] } & (_) { [\"x\", ..f(n - 1)] } }\n\nmain = () {\n\tf(5)\n\t()\n}\n";
    let a = compile(source, false);
    let b = compile(source, true);
    let (out_a, count_a) = run(&a, Limits::default());
    let (out_b, count_b) = run(&b, Limits::default());
    assert!(matches!(out_a.unwrap(), Outcome::Ok(_)));
    assert!(matches!(out_b.unwrap(), Outcome::Ok(_)));
    assert_eq!(count_a.usage(), count_b.usage());
    assert!(count_a.usage().work > 0 && count_a.usage().allocation > 0);
    assert_eq!(count_a.usage().frames, 0);
}

#[test]
fn the_same_export_counts_longer_paths_and_ignores_the_program_target() {
    let source = "(\n\tmeasure\n)\nmeasure = (n : Int) -> Int { n |> (0) { 0 } & (_) { measure(n - 1) + 1 } }\n";
    let manifest = "name = \"app\"\n[wasm]\nexports = [\"app/main.measure\"]\n";
    let native = compile_project(source, manifest, false, ilang_wasm::Target::Native);
    let wasi = compile_project(source, manifest, false, ilang_wasm::Target::Wasi);
    assert_eq!(native, wasi);
    let optimized = compile_project(source, manifest, true, ilang_wasm::Target::Wasi);
    let (short, short_usage) = call(&native, 1);
    let (long, long_usage) = call(&native, 30);
    let (long_optimized, optimized_usage) = call(&optimized, 30);
    assert!(matches!(short, Outcome::Ok(_)));
    assert!(matches!(long, Outcome::Ok(_)));
    assert!(matches!(long_optimized, Outcome::Ok(_)));
    assert!(long_usage.work > short_usage.work);
    assert_eq!(long_usage, optimized_usage);
    assert_eq!(long_usage.frames, 0);
}

#[test]
fn work_and_allocation_stop_before_crossing_the_limit() {
    let wasm = compile("\nmain = () { [1, 2, 3]\n() }\n", false);
    let (_, work) = run(
        &wasm,
        Limits {
            work: 0,
            ..Limits::default()
        },
    );
    assert_eq!(work.exceeded(), Some(Limit::Work));
    assert_eq!(work.usage(), Usage::default());
    let (_, memory) = run(
        &wasm,
        Limits {
            allocation: 0,
            ..Limits::default()
        },
    );
    assert_eq!(memory.exceeded(), Some(Limit::Allocation));
    assert_eq!(memory.usage().allocation, 0);
}

#[test]
fn tail_frames_leave_before_call_and_non_tail_frames_accumulate() {
    let tail_source = "f = (n) { n |> (0) { () } & (_) { f(n - 1) } }\n\nmain = () { f(40) }\n";
    let baseline = compile(&tail_source.replace("f(40)", "f(0)"), false);
    let tail = compile(tail_source, false);
    let non_tail = compile(
        "f = (n) { n |> (0) { 0 } & (_) { f(n - 1) + 1 } }\n\nmain = () {\n\tf(40)\n\t()\n}\n",
        false,
    );
    // Entries include ordinary library catch/provider frames. Find the
    // exact zero-recursion peak instead of assuming their old constant cost.
    // Recursion must fit that same tight budget; it gets no extra frame units.
    let mut low = 0;
    let mut high = Limits::default().frames;
    let (base, _) = run(&baseline, Limits::default());
    assert!(matches!(base.unwrap(), Outcome::Ok(_)));
    while low < high {
        let mid = u64::midpoint(low, high);
        let (outcome, budget) = run(
            &baseline,
            Limits {
                frames: mid,
                ..Limits::default()
            },
        );
        match budget.exceeded() {
            Some(Limit::Frames) => low = mid + 1,
            None => {
                assert!(matches!(outcome.unwrap(), Outcome::Ok(_)));
                high = mid;
            }
            other => panic!("unexpected baseline limit: {other:?}"),
        }
    }
    eprintln!("zero-recursion entry frame peak: {low}");
    let limits = Limits {
        frames: low,
        ..Limits::default()
    };
    let (ok, tail_budget) = run(&tail, limits);
    assert!(matches!(ok.unwrap(), Outcome::Ok(_)));
    assert_eq!(tail_budget.usage().frames, 0);
    let deeper = compile(&tail_source.replace("f(40)", "f(400)"), false);
    let (ok, deeper_budget) = run(&deeper, limits);
    assert!(matches!(ok.unwrap(), Outcome::Ok(_)));
    assert_eq!(deeper_budget.usage().frames, 0);
    let (_, nested) = run(&non_tail, limits);
    assert_eq!(nested.exceeded(), Some(Limit::Frames));
}

#[test]
fn data_dependent_work_and_allocation_grow_with_values() {
    let program =
        |content: &str| format!("f = (s) {{ s <> s }}\n\nmain = () {{ f(\"{content}\")\n() }}\n");
    let small = compile(&program("a"), false);
    let large = compile(&program(&"a".repeat(512)), false);
    let (a, small_budget) = run(&small, Limits::default());
    let (b, large_budget) = run(&large, Limits::default());
    assert!(matches!(a.unwrap(), Outcome::Ok(_)));
    assert!(matches!(b.unwrap(), Outcome::Ok(_)));
    assert!(large_budget.usage().work > small_budget.usage().work);
    assert!(large_budget.usage().allocation > small_budget.usage().allocation);
}

#[test]
fn frame_accounting_restores_after_errors_and_continuation_resume() {
    let source = "(\n\ti/fail\n\ti/control\n)\ninner = (n) { n |> (0) { fail.raise(\"err\") } & (_) { inner(n - 1) + 1 } }\n\nmain = () {\n\tfail.catch(() { inner(5) })\n\tcontrol.boundary((b) { control.suspend(b, (k) { control.resume(k, 1) }) })\n\t()\n}\n";
    for optimized in [false, true] {
        let wasm = compile(source, optimized);
        let (outcome, budget) = run(&wasm, Limits::default());
        assert!(matches!(outcome.unwrap(), Outcome::Ok(_)));
        assert_eq!(budget.exceeded(), None);
        assert_eq!(budget.usage().frames, 0);
    }
}

#[test]
fn control_and_error_handlers_preserve_frame_accounting() {
    let source = include_str!("../../../tests/spec/9/control.i");
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("i.toml"), test_project::manifest("app")).unwrap();
    std::fs::create_dir_all(dir.path().join("test")).unwrap();
    std::fs::write(dir.path().join("test/main.i"), source).unwrap();
    let selected = test_project::selected(dir.path(), false);
    let graph = selected.graph;
    let checked = selected.checked;
    let (wasm, _) = ilang_wasm::compile_macro_tests(
        &graph,
        checked.outcome.program().unwrap(),
        checked.outcome.types().unwrap(),
        ilang_wasm::Options {
            tests: true,
            ..Default::default()
        },
        &selected.exports,
    )
    .unwrap();
    let optimized = ilang_cli::optimize(&wasm, ilang_binaryen::Level::O2).unwrap();
    let programs = [
        Program::from_bytes(&wasm).unwrap(),
        Program::from_bytes(&optimized).unwrap(),
    ];
    for name in [
        "generator",
        "values",
        "again",
        "nested_boundaries",
        "cancel",
        "cancel_runs_final_functions",
        "environment",
        "errors",
        "pulled",
        "paused_again",
        "through_inner_boundaries",
    ] {
        let mut counts = Vec::new();
        for program in &programs {
            let budget = MacroBudget::default();
            let mut imports = HostImports::default();
            imports.set_macro_budget(budget.clone());
            let result =
                program.run_test_with(&format!("app/main.{name}"), HostOptions::new(imports));
            assert!(
                matches!(result, ilang_host::TestResult::Passed),
                "{name}: {result:?}"
            );
            assert_eq!(budget.exceeded(), None, "{name}");
            assert_eq!(budget.usage().frames, 0, "{name}");
            counts.push(budget.usage());
        }
        assert_eq!(counts[0], counts[1], "{name}");
    }
}

#[test]
fn guest_and_syntax_host_share_one_size_sensitive_budget() {
    use ilang_syntax::lisp::{
        parse,
        syntax::{Scope, Syntax},
    };
    use std::collections::BTreeSet;
    let source = r#"
      (
	testlib = (test) = i/test
	syntax = i/syntax)
      @external("test:syntax", "source")
      source : () -> syntax.Syntax

      test("exercise", () {
        x = source()
        assert(syntax.same_code(x, x))
        assert(syntax.show(x) != "")
        ()
      })
    "#;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("i.toml"), test_project::manifest("app")).unwrap();
    std::fs::create_dir_all(dir.path().join("test")).unwrap();
    std::fs::write(dir.path().join("test/main.i"), source).unwrap();
    let selected = test_project::selected(dir.path(), false);
    let graph = selected.graph;
    let checked = selected.checked;
    let (wasm, _) = ilang_wasm::compile_macro_tests(
        &graph,
        checked.outcome.program().unwrap(),
        checked.outcome.types().unwrap(),
        ilang_wasm::Options {
            tests: true,
            ..Default::default()
        },
        &selected.exports,
    )
    .unwrap();
    let optimized = ilang_cli::optimize(&wasm, ilang_binaryen::Level::O2).unwrap();
    let programs = [
        Program::from_bytes(&wasm).unwrap(),
        Program::from_bytes(&optimized).unwrap(),
    ];
    let mut counts = Vec::new();
    for content in ["a".to_owned(), "a".repeat(512)] {
        let datum = parse(&format!("({content})")).unwrap();
        let value = Syntax::from_datum(
            &datum[0],
            &Scope {
                module: 1,
                marks: BTreeSet::new(),
            },
        );
        let mut per_target = Vec::new();
        for program in &programs {
            let budget = MacroBudget::default();
            let mut imports = HostImports::default();
            ilang_host::syntax::install_metered(&mut imports, budget.clone()).unwrap();
            let value = value.clone();
            imports
                .external("test:syntax", "source", move |_| {
                    Ok(ilang_host::syntax::encode(value.clone()))
                })
                .unwrap();
            let result = program.run_test_with("app/main.exercise", HostOptions::new(imports));
            assert!(
                matches!(result, ilang_host::TestResult::Passed),
                "{result:?}"
            );
            assert_eq!(budget.usage().frames, 0);
            per_target.push(budget.usage());
        }
        assert_eq!(per_target[0], per_target[1]);
        counts.push(per_target[0]);
    }
    assert!(counts[1].work > counts[0].work);
    assert!(counts[1].allocation > counts[0].allocation);
}

#[test]
fn logical_frame_limit_precedes_native_stack_exhaustion_for_large_expressions() {
    // All these argument values have to survive the recursive call.  They
    // are expression temporaries, not written local bindings.
    let parameters = std::iter::repeat_n("_ : Int", 900)
        .collect::<Vec<_>>()
        .join(", ");
    let arguments = (1..=900)
        .map(|i| format!("n + {i}"))
        .collect::<Vec<_>>()
        .join(", ");
    let source = format!(
        "many = ({parameters}, last : Int) -> Int {{ last }}\nf = (n : Int) -> Int {{ n |> (0) {{ 0 }} & (_) {{ many({arguments}, f(n - 1)) }} }}\nmain = () {{ f(3300)\n() }}\n"
    );
    let mut usage = Vec::new();
    for optimized in [false, true] {
        let wasm = compile(&source, optimized);
        let (outcome, budget) = run(&wasm, Limits::default());
        assert_eq!(budget.exceeded(), Some(Limit::Frames), "{outcome:?}");
        usage.push(budget.usage());
    }
    assert_eq!(usage[0], usage[1]);
}
