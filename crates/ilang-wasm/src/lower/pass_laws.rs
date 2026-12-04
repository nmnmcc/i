//! Each IR pass keeps the IR valid (a law of docs/design/code-shape.md,
//! item 5). The IR has no validator of its own; its check is that of the
//! Wasm made from it. So for every 20th spec case that checks with no
//! problems, the IR is lowered once, and for each pass the IR after the
//! passes up to it is finished with the split (which the emitter needs) and
//! made into Wasm, which `wasmparser` must take with the features of
//! [`crate::features`].
//!
//! The steps up to the passes are those of [`super::lower_tests_numeric`],
//! which gives no IR from before its passes. The IR after every pass must
//! give the WAT that it gives, so a change to it shows here.

use super::*;
use crate::{Numeric, control, emit};

/// The IR of a checked program as it is before the passes.
fn unpassed(
    graph: &PackageGraph,
    program: &hir::Program,
    typed: &Typed,
    options: Options,
    numeric: Numeric,
) -> ir::Program {
    let mut all_stubs: Vec<_> = platform::stubs(program, typed, options.target.platform())
        .into_iter()
        .collect();
    mark_later_entries(program, typed, &mut all_stubs);
    let stubs = all_stubs
        .into_iter()
        .filter(|(entry, _)| {
            program.module(entry.module).kind != ModuleKind::Test
                || options.tests && options.target != ir::Target::Wasi
        })
        .map(|(entry, stub)| (entry, stub.expect("a spec case that checks has its stubs")))
        .collect();
    let mut l = Lowerer::new(graph, program, typed, options, None);
    l.specialize_equality = numeric == Numeric::Scalars;
    l.install_stubs(stubs);
    l.run();
    assert!(l.diags.is_empty(), "{:?}", l.diags);
    l.out.numeric = numeric;
    l.out
}

/// The WAT of `ir` after the split, and the problem `wasmparser` has with
/// its Wasm, if any.
fn finished(mut ir: ir::Program, may: &[bool]) -> (String, Option<String>) {
    control::split_with_may(&mut ir, may);
    let text = emit::wat(&ir);
    let problem = match wat::parse_str(&text) {
        Ok(wasm) => crate::validate(&wasm).err(),
        Err(e) => Some(e.to_string()),
    };
    (text, problem)
}

/// A pass: it changes the IR and gives the `may_suspend` vector that the
/// split after it takes.
type Pass = fn(&mut ir::Program) -> Vec<bool>;

/// The passes of one numeric mode, in order, with their names.
fn passes(numeric: Numeric) -> Vec<(&'static str, Pass)> {
    let mut out: Vec<(&'static str, Pass)> = vec![("lower", |p| control::may_suspend(p))];
    if numeric == Numeric::Scalars {
        out.push(("specialize", |p| {
            crate::specialize::run(p);
            control::may_suspend(p)
        }));
        out.push(("numeric", crate::numeric::run));
    }
    out
}

fn spec_cases() -> Vec<std::path::PathBuf> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/spec");
    let mut cases = Vec::new();
    for section in std::fs::read_dir(&root).unwrap() {
        let section = section.unwrap().path();
        if !section.is_dir() {
            continue;
        }
        for case in std::fs::read_dir(section).unwrap() {
            let path = case.unwrap().path();
            if path.extension().is_some_and(|e| e == "i") {
                cases.push(path);
            }
        }
    }
    cases.sort();
    cases
}

#[test]
fn every_pass_keeps_the_ir_valid() {
    let library = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../stdlib")
        .canonicalize()
        .unwrap();
    let mut failures = Vec::new();
    let mut checked = 0;
    for path in spec_cases().into_iter().step_by(20) {
        let text = std::fs::read_to_string(&path).unwrap();
        if !text.contains("// expect: pass") && !text.contains("// expect: stop") {
            continue;
        }
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"spec\"\n[dependencies]\ni = {{ path = {:?} }}\n",
                library.to_str().unwrap()
            ),
        )
        .unwrap();
        std::fs::create_dir_all(dir.path().join("src")).unwrap();
        std::fs::write(dir.path().join("src/main.i"), &text).unwrap();
        let (graph, diags) = ilang_package::load(dir.path());
        if diags.iter().any(Diagnostic::is_error) {
            continue;
        }
        let result = ilang_check::check(&graph);
        let (Some(program), Some(typed)) = (&result.program, &result.types) else {
            continue;
        };
        if result.diags.iter().any(Diagnostic::is_error) {
            // A case that needs macro expansion, or one whose error is the
            // point of it.
            continue;
        }
        checked += 1;
        let options = Options {
            tests: false,
            target: ir::Target::Native,
        };
        for numeric in [Numeric::Reference, Numeric::Scalars] {
            let mut ir = unpassed(&graph, program, typed, options, numeric);
            let mut last = String::new();
            for (name, pass) in passes(numeric) {
                let may = pass(&mut ir);
                let (text, problem) = finished(ir.clone(), &may);
                if let Some(problem) = problem {
                    failures.push(format!(
                        "{} {numeric:?}: the IR after `{name}` is not valid: {problem}",
                        path.display()
                    ));
                }
                last = text;
            }
            let (whole, _) =
                lower_tests_numeric(&graph, program, typed, options, &[], numeric).unwrap();
            assert!(
                emit::wat(&whole) == last,
                "{} {numeric:?}: the passes here are not those of lower_tests_numeric",
                path.display()
            );
        }
    }
    eprintln!("{checked} spec cases lowered");
    assert!(checked >= 10, "only {checked} spec cases were lowered");
    assert!(failures.is_empty(), "{failures:#?}");
}
