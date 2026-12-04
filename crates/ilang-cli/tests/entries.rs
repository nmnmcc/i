//! Entry lookup is package-scoped for conventional and named entries.
use ilang_cli::{BuildOptions, Level, Target, build, build_entry};
use std::path::Path;

/// The standard library `i` of this repository, which every root package
/// depends on (E0641).
fn library_dependency() -> String {
    let library = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../stdlib")
        .canonicalize()
        .unwrap();
    format!("i = {{ path = {:?} }}\n", library.to_str().unwrap())
}

/// A package with `manifest`, which has no `[dependencies]` table, and the
/// standard library as its dependency.
fn project(manifest: &str, files: &[(&str, &str)]) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("i.toml"),
        format!("{manifest}[dependencies]\n{}", library_dependency()),
    )
    .unwrap();
    for (path, source) in files {
        let file = dir.path().join(path);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, source).unwrap();
    }
    dir
}
fn options() -> BuildOptions {
    BuildOptions {
        tests: false,
        opt: Level::O0,
        offline: true,
        target: Target::Native,
    }
}
fn entry(path: &Path, name: Option<&str>) -> Option<String> {
    let built = build_entry(path, options(), name).unwrap_or_else(|e| panic!("{e}"));
    built
        .host_program()
        .unwrap()
        .abi()
        .entry
        .as_ref()
        .map(|e| e.name.clone())
}
#[test]
fn default_and_private_named_function_keep_the_existing_metadata_shape() {
    // Only src/main.main is the default;
    // named entries may point at an unexported function in another module.
    let dir = project(
        "name = \"app\"\n[entries]\nworker = \"tools.work\"\n",
        &[
            ("src/main.i", "main = () { () }"),
            ("src/tools.i", "work = () { () }\nmain = (x) { x }"),
        ],
    );
    assert_eq!(entry(dir.path(), None).as_deref(), Some("app/main.main"));
    assert_eq!(
        entry(dir.path(), Some("worker")).as_deref(),
        Some("app/tools.work")
    );
}
#[test]
fn dotted_entry_path_is_relative_to_the_package() {
    let dir = project(
        "name = \"app\"\n[entries]\nworker = \"tools.jobs.work\"\n",
        &[("src/tools/jobs.i", "work = () { () }")],
    );
    assert_eq!(
        entry(dir.path(), Some("worker")).as_deref(),
        Some("app/tools/jobs.work")
    );
}
#[test]
fn missing_default_and_other_module_main_have_no_entry() {
    // main has no special meaning in other modules.
    let dir = project("name = \"app\"\n", &[("src/tools.i", "main = (x) { x }")]);
    assert_eq!(entry(dir.path(), None), None);
}
#[test]
fn every_declared_target_is_checked_and_selection_must_exist() {
    // Value parameters are an error, even for an unselected target.
    let dir = project(
        "name = \"app\"\n[entries]\nbad = \"tools.work\"\n",
        &[
            ("src/main.i", "main = () { () }"),
            ("src/tools.i", "work = (x) { x }"),
        ],
    );
    assert!(
        build(dir.path(), options())
            .err()
            .unwrap()
            .to_string()
            .contains("no parameters")
    );
    let dir = project("name = \"app\"\n", &[("src/main.i", "main = () { () }")]);
    assert!(
        build_entry(dir.path(), options(), Some("missing"))
            .err()
            .unwrap()
            .to_string()
            .contains("unknown entry")
    );
}
#[test]
fn dependency_conventions_and_entry_tables_have_no_effect() {
    // Dependency package entries and main functions are ignored.
    let root = tempfile::tempdir().unwrap();
    let dep = root.path().join("dep");
    std::fs::create_dir_all(dep.join("src")).unwrap();
    std::fs::write(dep.join("i.toml"), "name = \"dep\"\nentries = 42\n").unwrap();
    std::fs::write(dep.join("src/main.i"), "main = (x) { x }\n").unwrap();
    let app = root.path().join("app");
    std::fs::create_dir_all(app.join("src")).unwrap();
    std::fs::write(
        app.join("i.toml"),
        format!(
            "name = \"app\"\n[dependencies]\ndep = {{ path = \"../dep\" }}\n{}",
            library_dependency()
        ),
    )
    .unwrap();
    std::fs::write(app.join("src/main.i"), "main = () { () }\n").unwrap();
    assert_eq!(entry(&app, None).as_deref(), Some("app/main.main"));
}

#[test]
fn a_bare_bar_is_not_a_pipe() {
    // A bare `|` is not a pipe; the pipe remains `|>`.
    let source = /* old-syntax-check: E0101 */ "main = () { False | True }";
    let dir = project("name = \"app\"\n", &[("src/main.i", source)]);
    let (graph, diagnostics) = ilang_cli::load(dir.path(), false, true);
    assert!(diagnostics.is_empty());
    let checked = ilang_check::check(&graph);
    let diagnostic = checked
        .diags
        .iter()
        .find(|d| d.is_error())
        .expect("bare pipe error");
    assert_eq!(diagnostic.span.start as usize, source.find('|').unwrap());
    // A function that returns Bool is an ordinary valid pipe target.
    let dir = project(
        "name = \"app\"\n",
        &[("src/main.i", "main = () { True() |> (value) { value } }")],
    );
    assert!(build(dir.path(), options()).is_ok());
}

#[test]
fn cli_selects_entries_and_passes_arguments() {
    let dir = project(
        "name = \"app\"\n[entries]\ntool = \"tools.work\"\nother = \"tools.plain\"\n",
        &[
            (
                "src/main.i",
                "(\n\t(Io) = i/io\n)\nmain = () <- (io : Io) { io.print(\"default ok\") }\n",
            ),
            (
                "src/tools.i",
                "(\n\t(Io) = i/io\n\ti/process\n)\nwork = () <- (io : Io) {\n\tassert(process.args() == [\"alpha\", \"--beta\"])\n\tio.print(\"tool ok\")\n}\nplain = () <- (io : Io) { io.print(\"plain ok\") }\n",
            ),
        ],
    );
    let run = |args: &[&str]| {
        std::process::Command::new(env!("CARGO_BIN_EXE_i"))
            .current_dir(dir.path())
            .args(args)
            .output()
            .unwrap()
    };
    let default = run(&["run", "--opt", "0"]);
    assert!(
        default.status.success(),
        "{}",
        String::from_utf8_lossy(&default.stderr)
    );
    assert_eq!(default.stdout, b"default ok\n");
    assert!(
        default.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&default.stderr)
    );
    let plain = run(&["run", "--opt", "0", "other"]);
    assert!(
        plain.status.success(),
        "{}",
        String::from_utf8_lossy(&plain.stderr)
    );
    assert_eq!(plain.stdout, b"plain ok\n");
    assert!(
        plain.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&plain.stderr)
    );
    let named = run(&["run", "--opt", "0", "tool", "--", "alpha", "--beta"]);
    assert!(
        named.status.success(),
        "{}",
        String::from_utf8_lossy(&named.stderr)
    );
    assert_eq!(named.stdout, b"tool ok\n");
    for name in ["missing", "tools.i", "src/tools.i"] {
        let unknown = run(&["run", name]);
        let error = String::from_utf8_lossy(&unknown.stderr);
        assert!(!unknown.status.success());
        assert!(
            error.contains("unknown entry") && error.contains("tool") && error.contains("other"),
            "{error}"
        );
    }
    let old_option = run(&["run", "--entry", "tool"]);
    assert!(!old_option.status.success());
    assert!(String::from_utf8_lossy(&old_option.stderr).contains("unexpected argument '--entry'"));
    let build = run(&["build", "--opt", "0", "tool"]);
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stderr)
    );
    // A native executable named after the entry.
    assert!(dir.path().join("build/tool").exists());
}

#[test]
fn entries_call_initialized_aliases_and_computed_function_values() {
    for value in ["worker", "make(42)"] {
        let source = format!(
            "worker = () {{ panic(\"target invoked\") }}\nmake = (n) {{ () {{ assert(n == 42) }} }}\nmain = {value}\n"
        );
        let dir = project(
            "name = \"app\"\n[entries]\nother = \"main.main\"\n",
            &[("src/main.i", &source)],
        );
        for opt in [Level::O0, Level::O2] {
            for selected in [None, Some("other")] {
                let built =
                    build_entry(dir.path(), BuildOptions { opt, ..options() }, selected).unwrap();
                let program = built.host_program().unwrap();
                let mut instance = program.instantiate(built.host_options()).unwrap();
                let outcome = instance.run_entry().unwrap();
                if value == "worker" {
                    assert!(
                        matches!(outcome, ilang_host::Outcome::Stop(_)),
                        "{outcome:?}"
                    );
                    assert!(format!("{outcome:?}").contains("target invoked"));
                } else {
                    assert!(matches!(outcome, ilang_host::Outcome::Ok(_)), "{outcome:?}");
                }
            }
        }
    }
}

#[test]
fn unselected_computed_entry_types_are_still_validated() {
    let dir = project(
        "name = \"app\"\n[entries]\nbad = \"tools.target\"\n",
        &[
            ("src/main.i", "main = () { () }\n"),
            ("src/tools.i", "make = () { (x) { x } }\ntarget = make()\n"),
        ],
    );
    let err = build(dir.path(), options()).err().unwrap().to_string();
    assert!(err.contains("no parameters"), "{err}");
}

/// An entry that starts tasks runs inside `task.run`, so it waits for the
/// host. `i deps` says what the built module says: both come from the one
/// stub of the entry.
#[test]
fn deps_and_the_built_entry_agree_that_tasks_make_an_entry_async() {
    let dir = project(
        "name = \"app\"\n",
        &[(
            "src/main.i",
            "(\n\ti/task\n)\n\nmain = () {\n\ttask.scope((s) { task.join(task.go(s, () { 1 })) })\n\t()\n}\n",
        )],
    );
    let built = build_entry(dir.path(), options(), None).unwrap_or_else(|e| panic!("{e}"));
    let program = built.host_program().unwrap();
    let entry = program.abi().entry.as_ref().unwrap();
    assert_eq!(entry.name, "app/main.main");
    assert!(entry.is_async, "the built entry runs inside task.run");
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["deps", "--project"])
        .arg(dir.path())
        .output()
        .unwrap();
    let stdout = String::from_utf8(out.stdout).unwrap();
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        stdout.contains("entry app/main.main (native, async)"),
        "{stdout}"
    );
}
