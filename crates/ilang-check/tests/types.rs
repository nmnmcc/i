//! Golden type tests. Each `tests/types/<case>.i` is the module `app/main`
//! of a package; each `tests/types/<case>/` with an `i.toml` is a package.
//! The shown type of every top-level name, then the problems, are
//! compared with `<case>.out` or `<case>/expected.out`. `library.out` has
//! the types of the library modules, with the implicit services hidden;
//! `library.needs.out` has the same types with the implicit services
//! (`Await`, `Owner`, `Root`, `Scheduler`, `Runner`) kept, so a regression
//! in their inference shows (host-boundary 5.5 (5)).
//! `UPDATE=1` writes the files.
//! Every package has the standard library `i` (`stdlib/`) as a path
//! dependency.

mod common;

use ilang_check::hir::{DefId, DefKind, ModuleId, Program, TypeRef};
use ilang_check::identity::{PackageIdentity, TypeIdentity, type_identity};
use ilang_check::types::{ShownType, Typed};
use ilang_package::{Diagnostic, PackageGraph};
use ilang_syntax::span::LineIndex;
use std::fs;
use std::path::{Path, PathBuf};

fn output(graph: &PackageGraph, short: bool, library: bool) -> String {
    output_with(graph, short, library, false)
}

/// `output`; `keep_needs` keeps the implicit services in the library types.
fn output_with(graph: &PackageGraph, short: bool, library: bool, keep_needs: bool) -> String {
    let checked = if graph
        .packages
        .iter()
        .any(|p| p.dir.as_ref().is_some_and(|d| d.ends_with("entry_checks")))
    {
        let (program, diags) = ilang_check::resolve_program(graph);
        let p = program.as_ref().expect("entry fixture resolves");
        let selected = p
            .modules
            .iter()
            .enumerate()
            .filter(|(_, m)| m.path == "app/main_test")
            .flat_map(|(mi, m)| {
                m.defs
                    .iter()
                    .enumerate()
                    .filter(|(_, d)| matches!(d.kind, DefKind::Binding { .. }))
                    .map(move |(di, _)| {
                        (
                            DefId {
                                module: ModuleId(mi as u32),
                                index: di as u32,
                            },
                            true,
                        )
                    })
            })
            .collect::<Vec<_>>();
        ilang_check::check_resolved_selected(graph, program, diags, &selected)
    } else if library {
        // `check` parses only the library modules a program reaches; the
        // library table covers every library module.
        let (parsed, diags) = ilang_check::parse_all(graph);
        assert!(diags.is_empty(), "{diags:?}");
        if keep_needs {
            ilang_check::check_parsed_keeping_needs(graph, &parsed)
        } else {
            ilang_check::check_parsed(graph, &parsed)
        }
    } else {
        ilang_check::check(graph)
    };
    let mut out = String::new();
    if let (Some(program), Some(types)) = (&checked.program, &checked.types) {
        same_as_text(program, types);
        // Path order, not the order in which the loader happened to make
        // the modules.
        let mut modules: Vec<(usize, &ilang_check::hir::Module)> = program
            .modules
            .iter()
            .enumerate()
            .filter(|(_, m)| {
                if library {
                    // The prelude and the library `i`, a dependency.
                    graph.is_language(m.package)
                } else {
                    Some(m.package) == graph.root
                }
            })
            .collect();
        modules.sort_by(|a, b| a.1.path.cmp(&b.1.path).then(a.0.cmp(&b.0)));
        for (i, _) in modules {
            for line in types.lines_marked(program, ilang_check::hir::ModuleId(i as u32), library) {
                let line = if short {
                    line.strip_prefix("app/main.").unwrap_or(&line).to_string()
                } else {
                    line
                };
                out.push_str(&line);
                out.push('\n');
            }
        }
    }
    for d in &checked.diags {
        out.push_str(&render(graph, d, short));
        out.push('\n');
    }
    out
}

/// Each tree of `scheme_types` is written as the text of `schemes`, and
/// there is one for each exported name and each declaration that has a
/// shown type.
fn same_as_text(program: &Program, types: &Typed) {
    for (i, m) in program.modules.iter().enumerate() {
        let module = ModuleId(i as u32);
        let names = ilang_check::types::type_names(program, module);
        for (index, d) in m.defs.iter().enumerate() {
            let id = DefId {
                module,
                index: index as u32,
            };
            let wanted = d.exported || d.kind.declared().is_some();
            match (types.schemes.get(&id), types.scheme_types.get(&id)) {
                (Some(text), Some(tree)) => {
                    assert!(
                        wanted || types.entry_services.contains_key(&id),
                        "{}.{} has a tree",
                        m.path,
                        d.name
                    );
                    assert_eq!(&tree.text(&names), text, "{}.{}", m.path, d.name);
                }
                (Some(_), None) => assert!(!wanted, "{}.{} has no tree", m.path, d.name),
                (None, Some(_)) => panic!("{}.{} has a tree but no text", m.path, d.name),
                (None, None) => {}
            }
        }
    }
}

fn render(graph: &PackageGraph, d: &Diagnostic, short: bool) -> String {
    if !short {
        return graph.sources.render(d);
    }
    let pos = d.source.map_or(String::new(), |s| {
        let (line, col) = LineIndex::new(&graph.sources.get(s).text).line_col(d.span.start);
        format!("{line}:{col}: ")
    });
    format!(
        "{pos}{}[{}]: {}",
        if d.is_error() { "error" } else { "warning" },
        d.code,
        d.message
    )
}

fn compare(
    path: &Path,
    actual: &str,
    updates: &mut common::golden::Staged,
    failed: &mut Vec<String>,
) {
    if std::env::var_os("UPDATE").is_some() {
        // Keep every new file in memory; the caller publishes them only
        // after the whole run succeeded.
        updates.push(path.to_path_buf(), actual.to_string());
        return;
    }
    let expected = fs::read_to_string(path).unwrap_or_default();
    if expected != actual {
        eprintln!("=== {} ===\n{actual}", path.display());
        failed.push(path.display().to_string());
    }
}

#[test]
fn types() {
    let base = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/types");
    let mut entries: Vec<_> = fs::read_dir(&base)
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    entries.sort();
    let mut failed = Vec::new();
    let mut updates = common::golden::Staged::default();
    let mut count = 0;
    for path in &entries {
        if path.extension().is_some_and(|e| e == "i") {
            let dir = tempfile::tempdir().unwrap();
            common::write_manifest(dir.path(), "app");
            fs::create_dir_all(dir.path().join("src")).unwrap();
            fs::copy(path, dir.path().join("src/main.i")).unwrap();
            let (graph, diags) = ilang_package::load(dir.path());
            assert!(diags.is_empty());
            let actual = output(&graph, true, false);
            compare(
                &path.with_extension("out"),
                &actual,
                &mut updates,
                &mut failed,
            );
            count += 1;
        } else if path.join("i.toml").exists() {
            let (graph, diags) = ilang_package::load(path);
            assert!(diags.is_empty());
            let actual = output(&graph, false, false);
            compare(
                &path.join("expected.out"),
                &actual,
                &mut updates,
                &mut failed,
            );
            count += 1;
        }
    }
    assert!(count > 0);
    if std::env::var_os("UPDATE").is_some() {
        updates.commit(failed.is_empty()).unwrap();
    }
    assert!(
        failed.is_empty(),
        "types differ: {failed:#?} (run with UPDATE=1 to bless)"
    );
}

/// The counterexample for the atomic write: with `UPDATE=1`, a failed run
/// leaves a `.out` golden byte for byte and reports it, and a successful run
/// replaces it completely.
#[test]
fn a_failed_update_leaves_the_golden_unchanged() {
    common::golden::counterexample("a_failed_update_leaves_the_golden_unchanged");
}

/// The library graph of the snapshot: an empty app that depends on the
/// library. With `reverse_modules`, the library's modules are made again
/// from a list in the other order, as from a directory that was read in
/// another order; `Modules` puts them back in the one order of a package.
fn library_graph(reverse_modules: bool) -> PackageGraph {
    let dir = tempfile::tempdir().unwrap();
    common::write_manifest(dir.path(), "app");
    let (mut graph, _) = ilang_package::load(dir.path());
    if let Some(library) = graph.standard_library() {
        // `i/test` is a Lisp macro module, expanded before resolution.
        graph.packages[library]
            .modules
            .retain(|m| m.path != "i/test");
        if reverse_modules {
            let reversed = graph.packages[library].modules.iter().rev().cloned();
            graph.packages[library].modules = reversed.collect();
        }
    }
    graph
}

fn library_output(reverse_modules: bool, keep_needs: bool) -> String {
    let graph = library_graph(reverse_modules);
    output_with(&graph, false, true, keep_needs)
}

/// The library modules type check with no problems, their types are those of
/// the library tables, and every definition has a shown type.
/// Function types carry positional types rather than parameter binder names.
/// `display::tree_with` uses the parameter data's shape keys, not `FnTy.labels`
/// (which also holds binder names). Thus the runtime modules' `(x: Float)`
/// is shown as `(Float)`; actual data labels are still shown as `label = T`.
#[test]
fn library() {
    let actual = library_output(false, false);
    let missing: Vec<&str> = actual
        .lines()
        .filter(|l| l.ends_with(": <no type scheme>"))
        .collect();
    assert!(
        missing.is_empty(),
        "definitions have no type scheme: {missing:#?}"
    );
    let mut failed = Vec::new();
    let mut updates = common::golden::Staged::default();
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/types/library.out");
    compare(&path, &actual, &mut updates, &mut failed);
    if std::env::var_os("UPDATE").is_some() {
        updates.commit(failed.is_empty()).unwrap();
    }
    assert!(
        failed.is_empty(),
        "library types differ (run with UPDATE=1 to bless)"
    );
}

/// The library types with the implicit services kept (host-boundary
/// 5.5 (5)): `library.out` hides them, so this golden is what shows a
/// regression in the inference of `Await`, `Owner`, `Root`, `Scheduler`
/// and `Runner`.
#[test]
fn library_needs() {
    let actual = library_output(false, true);
    let missing: Vec<&str> = actual
        .lines()
        .filter(|l| l.ends_with(": <no type scheme>"))
        .collect();
    assert!(
        missing.is_empty(),
        "definitions have no type scheme: {missing:#?}"
    );
    let mut failed = Vec::new();
    let mut updates = common::golden::Staged::default();
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/types/library.needs.out");
    compare(&path, &actual, &mut updates, &mut failed);
    if std::env::var_os("UPDATE").is_some() {
        updates.commit(failed.is_empty()).unwrap();
    }
    assert!(
        failed.is_empty(),
        "library types with implicit needs differ: tests/types/library.needs.out (run with UPDATE=1 to bless)"
    );
}

/// Two runs of the same source give the same snapshot, whatever order the
/// graph's modules are in and whatever thread does the checking. Run the
/// binary with `--test-threads=1` and with the default once each: neither
/// changes the file.
#[test]
fn library_snapshot_depends_on_the_source_only() {
    let first = library_output(false, false);
    let second = std::thread::spawn(|| library_output(true, false))
        .join()
        .unwrap();
    assert_eq!(first, second);
}

/// `source` with no spaces or tabs at the start of a line, but in a line
/// that goes on from a string literal: the same tokens at other places.
fn unindented(source: &str) -> String {
    let lines = LineIndex::new(source);
    let strings: Vec<(usize, usize)> = ilang_syntax::lex(source)
        .tokens
        .iter()
        .filter(|t| {
            matches!(
                t.kind,
                ilang_syntax::token::TokenKind::Str(_)
                    | ilang_syntax::token::TokenKind::Interpolated(_)
            )
        })
        .map(|t| {
            let (first, _) = lines.line_col(t.span.start);
            let (last, _) = lines.line_col(t.span.end);
            // Lines from 0: those after the first line of the string.
            (first as usize, last as usize)
        })
        .collect();
    source
        .split_inclusive('\n')
        .enumerate()
        .map(|(n, line)| {
            if strings
                .iter()
                .any(|(first, last)| (*first..*last).contains(&n))
            {
                line
            } else {
                line.trim_start_matches([' ', '\t'])
            }
        })
        .collect()
}

/// The shown types of the modules of the root package, in path order.
fn root_types(graph: &PackageGraph) -> String {
    let checked = ilang_check::check(graph);
    let (Some(program), Some(types)) = (&checked.program, &checked.types) else {
        return String::new();
    };
    let mut modules: Vec<(usize, &ilang_check::hir::Module)> = program
        .modules
        .iter()
        .enumerate()
        .filter(|(_, m)| Some(m.package) == graph.root)
        .collect();
    modules.sort_by(|a, b| a.1.path.cmp(&b.1.path));
    modules
        .into_iter()
        .flat_map(|(i, _)| types.lines_marked(program, ModuleId(i as u32), false))
        .map(|line| line + "\n")
        .collect()
}

/// The shown types of a module are the same after `i fmt` of its source
/// (a law of docs/design/code-shape.md, item 5).
///
/// The library and the prelude are kept formatted (`i fmt --check lib
/// stdlib`), so `i fmt` of them changes nothing. Here each of their modules
/// is first unindented: `i fmt` must give back the file as it was, and the
/// types of the unindented library must be those of `library.out`. Every
/// token is then at another column, so a type that hangs on a position, not
/// on the source, shows. Then every 20th spec case that `i fmt` changes is
/// checked before and after it is formatted.
#[test]
fn shown_types_are_the_same_after_fmt() {
    let formatted = library_output(false, false);
    let mut graph = library_graph(false);
    let sources: Vec<_> = graph
        .packages
        .iter()
        .flat_map(|p| p.modules.iter().map(|m| (m.path.clone(), m.source)))
        .collect();
    assert!(sources.len() > 50, "library modules: {}", sources.len());
    for (path, source) in sources {
        let text = graph.sources.get(source).text.clone();
        let unformatted = unindented(&text);
        assert_ne!(unformatted, text, "{path}: unindenting changes nothing");
        let again = ilang_syntax::format::format(&unformatted)
            .unwrap_or_else(|d| panic!("{path}: unindented text does not format: {d:?}"));
        assert!(again == text, "{path}: i fmt does not give the file back");
        graph.sources.set_text(source, unformatted);
    }
    let unformatted = output_with(&graph, false, true, false);
    assert!(
        unformatted == formatted,
        "the types of the unindented library are not those of library.out"
    );

    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/spec");
    let mut cases = Vec::new();
    for section in fs::read_dir(&root).unwrap() {
        let section = section.unwrap().path();
        if !section.is_dir() {
            continue;
        }
        for case in fs::read_dir(section).unwrap() {
            let path = case.unwrap().path();
            if path.extension().is_some_and(|e| e == "i") {
                cases.push(path);
            }
        }
    }
    cases.sort();
    let changed: Vec<(PathBuf, String, String)> = cases
        .into_iter()
        .filter_map(|path| {
            let text = fs::read_to_string(&path).unwrap();
            let formatted = ilang_syntax::format::format(&text).ok()?;
            (formatted != text).then_some((path, text, formatted))
        })
        .collect();
    let sample: Vec<_> = changed.iter().step_by(20).collect();
    assert!(
        sample.len() >= 5,
        "spec cases that i fmt changes: {}",
        changed.len()
    );
    let mut typed = 0;
    for (path, text, formatted) in sample {
        let types = |text: &str| {
            let dir = tempfile::tempdir().unwrap();
            common::write_manifest(dir.path(), "spec");
            fs::create_dir_all(dir.path().join("src")).unwrap();
            fs::write(dir.path().join("src/main.i"), text).unwrap();
            let (graph, _) = ilang_package::load(dir.path());
            root_types(&graph)
        };
        let before = types(text);
        typed += usize::from(!before.is_empty());
        assert!(
            before == types(formatted),
            "{}: the shown types change under i fmt",
            path.display()
        );
    }
    eprintln!(
        "{typed} sampled spec cases have types, of {} that i fmt changes",
        changed.len()
    );
    assert!(typed >= 3, "only {typed} sampled spec cases have types");
}

/// A parameter used at many calls, each giving it an upper bound with one
/// type constructor (`many_uses.i`), checks in a time that grows slowly
/// with the number of calls: 200 calls took minutes when each two bounds
/// were made equal.
#[test]
fn many_uses_of_a_parameter() {
    // About: checking a function whose parameter is used by many `suspend`
    // points must not
    // blow up. The bound is a growth ratio, not a wall-clock limit, so a busy
    // machine does not
    // fail it: from 50 to 200 uses the work may grow by far less than 1000
    // times (polynomial),
    // an exponential would grow by far more.
    let source_for = |n: usize| {
        let mut source = String::from(
            " (i/control)\ns = (b, v) { control.suspend(b, (k) { control.resume(k, v) }) }\nf = (b, x) {\n  a0 = x\n",
        );
        for i in 1..=n {
            let p = i - 1;
            source.push_str(&format!(
                "  a{i} = {{ a{p} % 3 }} |> (0) {{ s(b, a{p} + 1) }} & (_) {{ a{p} + 2 }}\n"
            ));
        }
        source.push_str(&format!("  a{n}\n}}\n"));
        source
    };
    let mut smallest = None;
    for n in [50, 100, 200] {
        let dir = tempfile::tempdir().unwrap();
        common::write_manifest(dir.path(), "app");
        fs::create_dir_all(dir.path().join("src")).unwrap();
        fs::write(dir.path().join("src/main.i"), source_for(n)).unwrap();
        let (graph, diags) = ilang_package::load(dir.path());
        assert!(diags.is_empty());
        let start = std::time::Instant::now();
        let out = output(&graph, true, false);
        let elapsed = start.elapsed();
        eprintln!("{n} uses: {elapsed:?}");
        assert!(
            out.contains("f : (Boundary(A, B), Int) -> Int\n") && !out.contains("error"),
            "{out}"
        );
        let base = *smallest.get_or_insert(elapsed.max(std::time::Duration::from_millis(50)));
        assert!(
            elapsed < base * 1000,
            "{n} uses took {elapsed:?}, 50 uses took {base:?}"
        );
    }
}

#[test]
fn shown_names_skip_types_and_ignore_written_variable_names() {
    // First-use names skip unqualified types and never keep the
    // spelling of a declared variable. Need rows keep N; There is no
    // independent error channel on an unknown callback.
    let dir = tempfile::tempdir().unwrap();
    common::write_manifest(dir.path(), "app");
    fs::create_dir(dir.path().join("src")).unwrap();
    fs::write(
        dir.path().join("src/main.i"),
        "A = ()\nE = ()\nN = ()\nkeep = <Z>(v : Z) -> Z { v }\nagain = <K>(v : K) -> K { v }\neffect = <X, Z>(f : () <- Z -> X) { f() }\n",
    )
    .unwrap();
    let (graph, diags) = ilang_package::load(dir.path());
    assert!(diags.is_empty());
    let out = output(&graph, true, false);
    assert!(out.contains("keep : (B) -> B\n"), "{out}");
    assert!(out.contains("again : (B) -> B\n"), "{out}");
    assert!(
        out.contains("effect : (() <- N2 -> B) <- N2 -> B\n"),
        "{out}"
    );
    assert!(!out.contains("error"), "{out}");
}

/// The tree of a type scheme names each custom type by its `TypeId`, whose
/// identity is its package, its module, and its name, though two modules
/// show it alike.
#[test]
fn scheme_types_know_each_type_by_what_it_is() {
    let tmp = tempfile::tempdir().unwrap();
    let write = |path: &str, text: &str| {
        let p = tmp.path().join(path);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, text).unwrap();
    };
    write("dep/i.toml", "name = \"dep\"\n");
    write("dep/src/u.i", "(\n\tT(..)\n)\nT = (String)\n");
    write(
        "app/i.toml",
        &format!(
            "name = \"app\"\n[dependencies]\ndep = {{ path = \"../dep\" }}\n{}",
            common::stdlib_dependency()
        ),
    );
    write("app/src/geo/u.i", "(\n\tT(..)\n)\nT = (Int)\n");
    write(
        "app/src/main.i",
        "(\n\tapp/geo/u\n\td = dep/u\n)\n\n(\n\tf\n\tg\n\text\n)\n@external(\"env\", \"now\")\nnow : () -> Int\n@external(\"env\", \"ext\")\next : (Int) -> Int\nf = <A>(x : u.T, y : d.T, z : A) -> A { z }\ng = (o : Result(u.T, Int)) { o }\nhidden = (x : u.T) { x }\n",
    );
    let (graph, diags) = ilang_package::load(&tmp.path().join("app"));
    assert!(diags.is_empty(), "{diags:?}");
    let checked = ilang_check::check(&graph);
    assert_eq!(checked.diags.len(), 1, "{:?}", checked.diags);
    assert_eq!(checked.diags[0].code, ilang_check::code::UNUSED_BINDING);
    assert_eq!(
        checked.diags[0].message,
        "top-level binding `hidden` is not used"
    );
    let (program, types) = (checked.program.unwrap(), checked.types.unwrap());
    let main = program
        .modules
        .iter()
        .position(|m| m.path == "app/main")
        .unwrap();
    let def = |name: &str| {
        let m = program.module(ModuleId(main as u32));
        let index = m.defs.iter().position(|d| d.name == name).unwrap();
        DefId {
            module: ModuleId(main as u32),
            index: index as u32,
        }
    };
    let custom = |t: &ShownType| match t {
        ShownType::Named(TypeRef::Custom(id), _) => type_identity(&graph, &program, *id),
        other => panic!("not a custom type: {other:?}"),
    };
    let int = |t: &ShownType| matches!(t, ShownType::Named(TypeRef::Builtin(b), a) if b.name() == "Int" && a.is_empty());

    // `f`: both `T`s are named `T` in no module, but they are two types.
    let ShownType::Fn(f) = &types.scheme_types[&def("f")] else {
        panic!("f is not a function");
    };
    let labels: Vec<_> = f.params.iter().map(|p| p.0.as_deref()).collect();
    // Positional binder names are hints, not keys in the parameter data.
    assert_eq!(labels, [None, None, None]);
    assert_eq!(
        custom(&f.params[0].1),
        TypeIdentity {
            package: PackageIdentity::Root,
            module: "geo/u".into(),
            name: "T".into(),
        }
    );
    let dep = graph.packages[graph.packages[graph.root.unwrap()].dependencies[0]
        .1
        .unwrap()]
    .dir
    .clone()
    .unwrap();
    assert_eq!(
        custom(&f.params[1].1),
        TypeIdentity {
            package: PackageIdentity::Path(dep),
            module: "u".into(),
            name: "T".into(),
        }
    );
    assert_eq!(f.params[2].1, ShownType::Var("A".into()));
    assert_eq!(f.ret, ShownType::Var("A".into()));
    assert_eq!((&f.err, &f.env), (&None, &None));

    // `g`: a type of the library.
    let ShownType::Fn(g) = &types.scheme_types[&def("g")] else {
        panic!("g is not a function");
    };
    let ShownType::Named(_, args) = &g.params[0].1 else {
        panic!("{:?}", g.params[0].1);
    };
    assert_eq!(custom(&g.params[0].1).package, PackageIdentity::Library);
    assert_eq!(custom(&g.params[0].1).name, "Result");
    assert_eq!(custom(&args[0]).module, "geo/u");

    // Declarations are there whether exported or not; other names that
    // are not exported are not.
    let ShownType::Fn(now) = &types.scheme_types[&def("now")] else {
        panic!("now is not a function");
    };
    assert!(now.params.is_empty() && int(&now.ret));
    let ShownType::Fn(e) = &types.scheme_types[&def("ext")] else {
        panic!("ext is not a function");
    };
    assert!(int(&e.params[0].1) && int(&e.ret));
    assert!(!types.scheme_types.contains_key(&def("hidden")));
    assert!(types.schemes.contains_key(&def("hidden")));
}
