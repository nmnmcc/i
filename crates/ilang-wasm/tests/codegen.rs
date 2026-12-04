//! The code generator on small programs: the shape of the code it makes,
//! the binary interface metadata, and the features that are not supported
//! yet. Running programs is tested by the spec suite in `tests/spec/`.

use ilang_wasm::{Error, Options, compile, compile_wat};

#[test]
fn large_runtime_metadata_has_bounded_initializers() {
    use ilang_wasm::ir::{Program, SitePos};

    // Expanded test collections carry a note for every source site. Keep a
    // large collection here without depending on the size of std's tests.
    let count = 4097;
    let program = Program {
        site_modules: (0..130).map(|i| format!("app/module{i}")).collect(),
        constructors: (0..130).map(|i| format!("Constructor{i}")).collect(),
        shapes: (0..130).map(|i| vec![format!("field{i}")]).collect(),
        sites: (0..count)
            .map(|i| SitePos {
                module: i % 130,
                line: i + 1,
                column: 1,
            })
            .collect(),
        site_notes: (0..count).map(|i| Some(format!("\nnote {i}"))).collect(),
        ..Default::default()
    };
    let text = ilang_wasm::emit::wat(&program);
    let bytes = wat::parse_str(&text).unwrap();
    ilang_wasm::validate(&bytes).unwrap();
    let largest = wasmparser::Parser::new(0)
        .parse_all(&bytes)
        .filter_map(|payload| match payload.unwrap() {
            wasmparser::Payload::CodeSectionEntry(body) => {
                Some(body.range().end - body.range().start)
            }
            _ => None,
        })
        .max()
        .unwrap();
    // A single array.new_fixed would make a large initializer whose
    // allocating operands keep thousands of GC values live at once.
    assert!(
        largest < 8192,
        "metadata initializer grew to {largest} bytes"
    );
}

fn checked(
    source: &str,
) -> (
    ilang_package::PackageGraph,
    ilang_check::Checked,
    tempfile::TempDir,
) {
    checked_with_exports(source, &[])
}

fn checked_with_exports(
    source: &str,
    exports: &[&str],
) -> (
    ilang_package::PackageGraph,
    ilang_check::Checked,
    tempfile::TempDir,
) {
    let dir = tempfile::tempdir().unwrap();
    let mut manifest = format!(
        "name = \"app\"\n[dependencies]\ni = {{ path = {:?} }}\n",
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../stdlib")
            .canonicalize()
            .unwrap()
            .to_str()
            .unwrap()
    );
    manifest.push_str(&format!("[wasm]\n{} = {exports:?}\n", "exports"));
    std::fs::write(dir.path().join("i.toml"), manifest).unwrap();
    std::fs::create_dir_all(dir.path().join("src")).unwrap();
    std::fs::write(dir.path().join("src/main.i"), source).unwrap();
    let (graph, diags) = ilang_package::load(dir.path());
    assert!(diags.is_empty(), "{diags:?}");
    let checked = ilang_check::check(&graph);
    let errors: Vec<_> = checked.diags.iter().filter(|d| d.is_error()).collect();
    assert!(errors.is_empty(), "{errors:?}");
    (graph, checked, dir)
}

fn wat(source: &str) -> String {
    let (graph, c, _dir) = checked(source);
    compile_wat(
        &graph,
        c.outcome.program().unwrap(),
        c.outcome.types().unwrap(),
        Options::default(),
    )
    .unwrap()
}

fn wasm(source: &str) -> Result<Vec<u8>, Error> {
    let (graph, c, _dir) = checked(source);
    compile(
        &graph,
        c.outcome.program().unwrap(),
        c.outcome.types().unwrap(),
        Options::default(),
    )
}

#[test]
fn metered_macro_program_is_valid_wasm() {
    let (graph, c, _dir) = checked(
        "loop = (n) { n |> (0) { [\"x\"] } & (_) { [\"x\", ..loop(n - 1)] } }\n\nmain = () { loop(3) }\n",
    );
    let (wasm, _) = ilang_wasm::compile_macro(
        &graph,
        c.outcome.program().unwrap(),
        c.outcome.types().unwrap(),
        Options::default(),
    )
    .unwrap();
    ilang_wasm::validate(&wasm).unwrap();
    assert!(!wat("\nmain = () { () }\n").contains("ilang:macro/budget/v1"));
}

/// The text of the function with this comment line.
fn function<'a>(wat: &'a str, name: &str) -> &'a str {
    let start = wat.find(&format!(";; {name}\n")).expect("the function");
    let rest = &wat[start + 3..];
    &rest[..rest.find("\n;; ").unwrap_or(rest.len())]
}

#[test]
fn tail_calls_are_return_calls() {
    let text = wat(
        "loop = (n) { n |> (0) { 0 } & (_) { loop(n - 1) } }\nother = (n) { loop(n) + 1 }\neither = (n) { n == 0 || other(n) == 1 }\nright = (n) { n == 0 || right(n - 1) }\n\nmain = () { (either(1), right(1)) }\n",
    );
    let l = function(&text, "app/main.loop");
    assert!(l.contains("(return_call $f"), "{l}");
    let o = function(&text, "app/main.other");
    assert!(o.contains("(call $f") && !o.contains("return_call"), "{o}");
    // The right side of `||` in tail position is a tail position,
    // but a call inside it is not.
    let e = function(&text, "app/main.either");
    assert!(!e.contains("return_call"), "{e}");
    let r = function(&text, "app/main.right");
    assert!(r.contains("(return_call $f"), "{r}");
    // Every frame is left before a tail call, and the callee gets its
    // position as a tail site.
    assert!(l.contains("(call $shadow_leave_tail (i32.const -"), "{l}");
    assert!(l.contains("))\n(return_call"), "{l}");
}

#[test]
fn closures_capture_what_they_use() {
    let text = wat("make = (a, b) { (x) { x + a } }\n\nmain = () { make(1, 2)(3) }\n");
    let m = function(&text, "app/main.make");
    assert!(m.contains("(array.new_fixed $values 1"), "{m}");
    let main = function(&text, "app/main.main");
    assert!(main.contains("call_ref $fn1"), "{main}");
}

#[test]
fn metadata() {
    let bytes = wasm("\nmain = () { () }\n").unwrap();
    let mut found = None;
    for payload in wasmparser::Parser::new(0).parse_all(&bytes) {
        if let wasmparser::Payload::CustomSection(s) = payload.unwrap()
            && s.name() == "ilang.abi"
        {
            found = Some(String::from_utf8(s.data().to_vec()).unwrap());
        }
    }
    let json: serde_json::Value = serde_json::from_str(&found.unwrap()).unwrap();
    assert_eq!(
        json,
        serde_json::json!({
            "version": 5,
            "entry": { "name": "app/main.main", "async": false },
            "tests": [],
            "exports": {},
            "services": {},
            "externals": {},
        })
    );
    // Runtime exports and the program entry must coexist in one module.
    let mut exports = Vec::new();
    for payload in wasmparser::Parser::new(0).parse_all(&bytes) {
        if let wasmparser::Payload::ExportSection(s) = payload.unwrap() {
            for e in s {
                exports.push(e.unwrap().name.to_string());
            }
        }
    }
    for name in [
        "memory",
        "ilang_alloc",
        "ilang_free",
        "ilang_start",
        "app/main.main",
    ] {
        assert!(exports.iter().any(|e| e == name), "{name}: {exports:?}");
    }
}

/// An external function is a Wasm import, and the metadata
/// lists every external function, also one that is not used.
#[test]
fn externals_are_imports() {
    let external = "@external(\"app:math/v1\", \"sqrt\")\nsqrt : (Float) -> Float\n";
    for main in ["main = () { f()\n() }", "main = () { () }"] {
        let bytes = wasm(&format!("{external}f = () {{ sqrt(2.0) }}\n\n{main}\n")).unwrap();
        let mut imports = Vec::new();
        let mut abi = None;
        for payload in wasmparser::Parser::new(0).parse_all(&bytes) {
            match payload.unwrap() {
                wasmparser::Payload::ImportSection(s) => {
                    for i in s.into_imports() {
                        let i = i.unwrap();
                        imports.push(format!("{} {}", i.module, i.name));
                    }
                }
                wasmparser::Payload::CustomSection(s) if s.name() == "ilang.abi" => {
                    abi = Some(String::from_utf8(s.data().to_vec()).unwrap());
                }
                _ => {}
            }
        }
        assert!(
            imports.contains(&"app:math/v1 sqrt".to_string()),
            "{imports:?}"
        );
        let json: serde_json::Value = serde_json::from_str(&abi.unwrap()).unwrap();
        assert_eq!(
            json["externals"],
            serde_json::json!({ "app:math/v1": { "sqrt": { "params": ["float"], "result": "float", "errors": [] } } })
        );
    }
}

#[test]
fn calls_that_may_suspend_are_split() {
    let text = wat(
        " (i/control)\ntwice = (f) { f(1) + f(2) }\nlast = (f) { f(1) }\nplain = (n) { n + 1 }\nuses = (n) { plain(n) + twice((x) { x }) }\n\nmain = () {\n  control.boundary((b) { uses(1) + last((x) { x }) })\n  ()\n}\n",
    );
    // Each call of a closure that is not a tail call is in a handler that
    // adds its frame record, with a segment and a re-entry function.
    let twice = function(&text, "app/main.twice");
    assert_eq!(twice.matches("(catch_ref $capture").count(), 2, "{twice}");
    assert!(text.contains(";; app/main.twice after point"), "{text}");
    // A tail call leaves no frame, and a function that calls no closure and
    // nothing that may suspend is not split.
    let last = function(&text, "app/main.last");
    assert!(!last.contains("$capture"), "{last}");
    assert!(last.contains("return_call_ref"), "{last}");
    let plain = function(&text, "app/main.plain");
    assert!(!plain.contains("$capture"), "{plain}");
    // A known call of a function that may suspend may suspend, but not a
    // known call of one that does not.
    let uses = function(&text, "app/main.uses");
    assert_eq!(uses.matches("(catch_ref $capture").count(), 1, "{uses}");
    // `assertion.catch` is i code now.
    assert!(
        wasm(" (i/assertion)\n\nmain = () {\n  assertion.catch(() { assert(False()) })\n  ()\n}\n")
            .is_ok()
    );
}

#[test]
fn environments() {
    let text = wat(
        "Clock = (now = () -> Int)\nf = () <- (c : Clock) { c.now() }\ng = () { f() <- (Clock(now = () { 1 })) }\n\nmain = () { g() }\n",
    );
    // A service's slot is chosen from all services in the compiled program;
    // its read and the corresponding environment statement must agree.
    let f = function(&text, "app/main.f");
    let slot: u32 = f
        .split_once("(array.get $env (local.get $env) (i32.const ")
        .expect("environment parameter reads a slot")
        .1
        .split_once(')')
        .expect("slot constant closes")
        .0
        .parse()
        .expect("environment slot is an integer");
    assert_ne!(slot, 0, "Clock and Assert have different slots");
    let g = function(&text, "app/main.g");
    assert!(
        g.contains(&format!(
            "(call $env_with (local.get $env) (i32.const {slot})"
        )),
        "{g}"
    );
    assert!(g.contains("(return_call $f"), "{g}");
    // The entry point starts with the root environment, and stops for an
    // error that comes to it.
    assert!(text.contains("(global.get $root_env)"), "{text}");
    assert!(text.contains("(call $stop_error"), "{text}");
}

#[test]
fn bindings_that_may_fail_report_to_assert() {
    // `r` has the wider type `Result`: with an unknown value, `Ok(v) = r`
    // would narrow `r` to `Ok(_)` and hide the missing case.
    let text = wat(
        "f = (r : Result(Int, Int)) {\n  Ok(v) = r\n  v\n}\ng = ((a, b)) { a + b }\n\nmain = () { (f(Ok(1)), g((1, 2))) }\n",
    );
    let f = function(&text, "app/main.f");
    assert!(
        f.contains("(array.get $env (local.get $env) (i32.const 0))"),
        "{f}"
    );
    assert!(f.contains("$core_inspect"), "{f}");
    // A pattern that can not fail has no test.
    let g = function(&text, "app/main.g");
    assert!(!g.contains("array.get $env"), "{g}");
}

/// A function with `n` calls that may suspend, each in a clause of its own
/// `case`.
fn many_points(n: usize) -> String {
    let mut s = String::from(
        " (i/control)\ns = (b: Boundary(Int, Never), v: Int) -> Int {\n  control.suspend(b, (k) { control.resume(k, v) })\n}\nf = (b: Boundary(Int, Never), x: Int) -> Int {\n  a0 = x\n",
    );
    for i in 1..=n {
        let p = i - 1;
        s.push_str(&format!(
            "  a{i} = {{ a{p} % 3 }} |> (0) {{ s(b, a{p} + 1) }} & (_) {{ a{p} + 2 }}\n"
        ));
    }
    s.push_str(&format!(
        "  a{n}\n}}\n\nmain = () {{ control.boundary((b) {{ f(b, 0) }})\n() }}\n"
    ));
    assert!(ilang_syntax::parse_module(&s).1.is_empty());
    s
}

#[test]
fn segments_grow_linearly() {
    // The code after each `case` with a point is one join that the
    // segments go on with, so it is not copied into every segment.
    let size = |n| {
        let text = wat(&many_points(n));
        assert_eq!(text.matches(";; app/main.f after point").count(), n);
        assert_eq!(text.contains(";; app/main.f join"), n > 0);
        text.len()
    };
    let (small, large) = (size(50), size(200));
    let base = size(0);
    let ratio = (large - base) as f64 / (small - base) as f64;
    assert!(ratio < 5.0, "{base} {small} {large}: {ratio}");
    // The time to generate the module must not blow up either. It is a growth
    // ratio, not a
    // wall-clock bound, so a busy machine does not fail the test: from 50 to 200 points a
    // polynomial grows by far less than 500 times, an exponential by far more.
    let time = |n| {
        let source = many_points(n);
        let start = std::time::Instant::now();
        wasm(&source).unwrap();
        start.elapsed()
    };
    let small = time(50).max(std::time::Duration::from_millis(50));
    let large = time(200);
    assert!(
        large < small * 500,
        "200 points took {large:?}, 50 points took {small:?}"
    );
}

/// Opaque constructors remain distinct through a shared wire import, though
/// the binary interface describes each of them as one externref.
#[test]
fn opaque_decoders_keep_the_declared_type_on_both_targets() {
    let source = r#"(
	A
	B
	same
	repeated
	different
	same_a
	echo
)
A = Opaque
B = Opaque
Alias = A
@external("opaque", "get")
get_a : () -> A
@external("opaque", "get")
get_alias : () -> Alias
@external("opaque", "get")
get_b : () -> B
equal = (a, b) { a == b }
same = (a : A, b : B) { equal(a, b) && equal(get_a(), get_b()) }
repeated = () { equal(get_a(), get_alias()) }
different = () { equal(get_a(), get_b()) }
same_a = (a : A, b : Alias) { equal(a, b) }
echo = (a : A) { a }

main = () { () }
"#;
    let (graph, checked, _dir) = checked_with_exports(
        source,
        &[
            "app/main.same",
            "app/main.repeated",
            "app/main.different",
            "app/main.same_a",
            "app/main.echo",
        ],
    );
    for target in [ilang_wasm::Target::Native, ilang_wasm::Target::Wasi] {
        let text = compile_wat(
            &graph,
            checked.outcome.program().unwrap(),
            checked.outcome.types().unwrap(),
            Options {
                target,
                ..Options::default()
            },
        )
        .unwrap();
        assert_eq!(text.matches("(import \"opaque\" \"get\"").count(), 1);
        let decoders: Vec<_> = text
            .lines()
            .filter(|line| line.contains("(call $abi_ref_in (global.get $hr"))
            .map(|line| {
                line.split("(i32.const ")
                    .nth(1)
                    .unwrap()
                    .trim_end_matches(')')
            })
            .collect();
        assert_eq!(decoders.len(), 3, "{decoders:?}");
        let tags: std::collections::BTreeSet<_> = decoders.iter().collect();
        assert_eq!(
            tags.len(),
            2,
            "A and Alias share a constructor; B differs: {decoders:?}"
        );
        assert!(text.contains("(param externref)"));
        // Validate the generated module, including the WASI reference_id import.
        let bytes = compile(
            &graph,
            checked.outcome.program().unwrap(),
            checked.outcome.types().unwrap(),
            Options {
                target,
                ..Options::default()
            },
        )
        .unwrap();
        wasmparser::Validator::new_with_features(wasmparser::WasmFeatures::all())
            .validate_all(&bytes)
            .unwrap();
        // The driver owns initialization. Wasmtime's command preload creates
        // a fresh instance for every exported call, losing the ilang_start
        // performed by the driver. Preload the same code as a reactor while
        // still validating the original command artifact above.
        let preload = wat::parse_str(text.replace("(export \"_start\")", "")).unwrap();
        run_opaque_target(&preload);
    }
}

/// Run both generated targets with real externrefs, including their null
/// value. The preloaded host gives the same foreign value through A and B.
fn run_opaque_target(bytes: &[u8]) {
    let directory = tempfile::tempdir().unwrap();
    let guest = directory.path().join("guest.wasm");
    let host = directory.path().join("host.wasm");
    let driver = directory.path().join("driver.wasm");
    std::fs::write(&guest, bytes).unwrap();
    let driver_wat = r#"(module
        (import "opaque" "get" (func $get (result externref)))
        (import "opaque" "other" (func $other (result externref)))
        (import "guest" "ilang_start" (func $start))
        (import "guest" "app/main.same" (func $ab (param externref externref) (result i32)))
        (import "guest" "app/main.same_a" (func $aa (param externref externref) (result i32)))
        (import "guest" "app/main.echo" (func $echo (param externref) (result externref)))
        (import "guest" "app/main.repeated" (func $repeated (result i32)))
        (import "guest" "app/main.different" (func $different (result i32)))
        (func (export "_start")
          (call $start)
          (if (i32.eqz (call $repeated)) (then unreachable))
          (if (call $different) (then unreachable))
          (if (call $ab (call $get) (call $get)) (then unreachable))
          (if (i32.eqz (call $aa (call $get) (call $get))) (then unreachable))
          (if (call $aa (call $get) (call $other)) (then unreachable))
          (if (i32.eqz (call $aa (call $get) (call $echo (call $get)))) (then unreachable))
          (if (call $ab (call $get) (call $echo (call $get))) (then unreachable))))"#;
    std::fs::write(&driver, wat::parse_str(driver_wat).unwrap()).unwrap();
    for reference in [
        "(ref.null extern)",
        "(extern.convert_any (ref.i31 (i32.const 7)))",
    ] {
        let host_wat = format!(
            r#"(module
            (global $value externref {reference})
            (func (export "get") (result externref) (global.get $value))
            (func (export "other") (result externref) (extern.convert_any (ref.i31 (i32.const 8))))
            (func (export "panic") (param i32 i32) unreachable)
            (func (export "reference_id") (param $r externref) (result i64)
              (if (ref.is_null (local.get $r)) (then (return (i64.const 0))))
              (i64.extend_i32_u (i31.get_u (ref.cast (ref i31) (any.convert_extern (local.get $r)))))))"#
        );
        std::fs::write(&host, wat::parse_str(host_wat).unwrap()).unwrap();
        let wasmtime = std::env::var_os("WASMTIME").unwrap_or_else(|| "wasmtime".into());
        let output = std::process::Command::new(wasmtime)
            .args([
                "run",
                "-W",
                "gc=y",
                "-W",
                "exceptions=y",
                "-W",
                "tail-call=y",
                "--preload",
            ])
            .arg(format!("{}={}", "opaque", host.display()))
            .arg("--preload")
            .arg(format!("{}={}", "ilang:host/v1", host.display()))
            .arg("--preload")
            .arg(format!("{}={}", "guest", guest.display()))
            .arg(&driver)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{reference}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

/// Lowering with the optimized (O2/O3) numeric stage, which is where the
/// known-function-argument specialization runs.
fn wat_scalars(source: &str) -> String {
    let (graph, c, _dir) = checked(source);
    ilang_wasm::compile_wat_numeric(
        &graph,
        c.outcome.program().unwrap(),
        c.outcome.types().unwrap(),
        Options::default().numeric(ilang_wasm::Numeric::Scalars),
    )
    .unwrap()
}

/// The text of every clone whose name starts with `base#spec`. Function
/// comments start a segment; the `;; numeric:` notes do not.
fn clones<'a>(text: &'a str, base: &str) -> Vec<&'a str> {
    let needle = format!("{base}#spec");
    text.split(";; ")
        .skip(1)
        .filter_map(|seg| {
            let name_end = seg.find('\n')?;
            if seg[..name_end].starts_with(&needle) && !seg[..name_end].contains('[') {
                Some(seg)
            } else {
                None
            }
        })
        .collect()
}

#[test]
fn a_known_function_argument_becomes_a_direct_call() {
    let text = wat_scalars(
        "apply = (f, x) { f(x) }\ninc = (x) { x + 1 }\n\nmain = () { apply(inc, 1) }\n",
    );
    let c = clones(&text, "app/main.apply");
    assert_eq!(c.len(), 1, "{text}");
    assert!(c[0].contains("call $f"), "{}", c[0]);
    assert!(!c[0].contains("call_ref"), "{}", c[0]);
    // The call site reaches the clone, not the original.
    let main = function(&text, "app/main.main");
    assert!(main.contains("call $f"), "{main}");
    assert!(!main.contains("call_ref"), "{main}");
}

#[test]
fn recursion_through_the_parameter_stays_direct() {
    let text = wat_scalars(
        "go = (f, n) { n |> (0) { 0 } & (_) { f(go(f, n - 1)) } }\ninc = (x) { x + 1 }\n\nmain = () { go(inc, 2) }\n",
    );
    let c = clones(&text, "app/main.go");
    assert_eq!(c.len(), 1, "{text}");
    assert!(!c[0].contains("call_ref"), "{}", c[0]);
    // The recursive forwarding call reaches the clone itself.
    assert!(c[0].matches("call $f").count() >= 2, "{}", c[0]);
}

#[test]
fn two_known_functions_make_two_direct_clones() {
    let text = wat_scalars(
        "apply = (f, x) { f(x) }\ninc = (x) { x + 1 }\ndbl = (x) { x + x }\n\nmain = () { (apply(inc, 1), apply(dbl, 2)) }\n",
    );
    let c = clones(&text, "app/main.apply");
    assert_eq!(c.len(), 2, "{text}");
    for clone in c {
        assert!(!clone.contains("call_ref"), "{clone}");
        assert!(clone.contains("call $f"), "{clone}");
    }
}

#[test]
fn a_capturing_closure_stays_indirect() {
    let text = wat_scalars(
        "apply = (f, x) { f(x) }\nmake = (k) { (x) { x + k } }\n\nmain = () { apply(make(1), 2) }\n",
    );
    assert!(clones(&text, "app/main.apply").is_empty(), "{text}");
    let apply = function(&text, "app/main.apply");
    assert!(apply.contains("call_ref"), "{apply}");
}

#[test]
fn a_parameter_that_escapes_into_a_closure_stays_indirect() {
    let text = wat_scalars(
        "apply = (f, x) {\n  g = (y) { f(y) }\n  g(x)\n}\ninc = (x) { x + 1 }\n\nmain = () { apply(inc, 1) }\n",
    );
    assert!(clones(&text, "app/main.apply").is_empty(), "{text}");
    assert!(text.contains("call_ref"), "{text}");
}

#[test]
fn a_known_function_that_may_suspend_stays_indirect() {
    // `twice` calls a closure, so it may suspend; a direct call to it may
    // suspend too, and the known function must not be treated as pure.
    let text = wat_scalars(
        "twice = (f) { f(1) + f(2) }\ng = (x) { twice((y) { y }) }\napply = (f, x) { f(x) }\n\nmain = () { apply(g, 1) }\n",
    );
    assert!(clones(&text, "app/main.apply").is_empty(), "{text}");
    let apply = function(&text, "app/main.apply");
    assert!(apply.contains("call_ref"), "{apply}");
}

#[test]
fn a_known_function_with_another_indirect_call_stays_indirect() {
    let text = wat_scalars(
        "g = (x) {\n  h = (y) { y }\n  h(x)\n}\napply = (f, x) { f(x) }\n\nmain = () { apply(g, 1) }\n",
    );
    assert!(clones(&text, "app/main.apply").is_empty(), "{text}");
    let apply = function(&text, "app/main.apply");
    assert!(apply.contains("call_ref"), "{apply}");
}

#[test]
fn structural_equality_is_specialized_for_closed_types() {
    let text = wat_scalars("main = () { [(1, \"a\"), (2, \"b\")] == [(1, \"a\"), (2, \"b\")] }\n");
    let main = function(&text, "app/main.main");
    assert!(main.contains("call $eq_plan_"), "{main}");
    assert!(!main.contains("(call $equal "), "{main}");
    // A float plan keeps IEEE equality, which is what the generic path does
    // for finite floats.
    let floats = wat_scalars("main = () { [1.5, 0.0] == [1.5, 0.0] }\n");
    let main = function(&floats, "app/main.main");
    assert!(main.contains("call $eq_plan_"), "{main}");
    assert!(floats.contains("(f64.eq "), "{floats}");
}

#[test]
fn equality_with_a_function_inside_falls_back() {
    let text = wat_scalars("f = (x) { x }\ng = (x) { x }\n\nmain = () { [(1, f)] == [(1, f)] }\n");
    let main = function(&text, "app/main.main");
    assert!(!main.contains("$eq_plan_"), "{main}");
    assert!(main.contains("(call $equal "), "{main}");
}

#[test]
fn equality_of_a_record_falls_back() {
    let text = wat_scalars("main = () { (a = 1, b = \"x\") == (a = 1, b = \"x\") }\n");
    let main = function(&text, "app/main.main");
    assert!(!main.contains("$eq_plan_"), "{main}");
    assert!(main.contains("(call $equal "), "{main}");
}

#[test]
fn equality_beyond_the_plan_depth_falls_back() {
    let text = wat_scalars("main = () { [[[[[[[1]]]]]]] == [[[[[[[1]]]]]]] }\n");
    let main = function(&text, "app/main.main");
    assert!(!main.contains("$eq_plan_"), "{main}");
    assert!(main.contains("(call $equal "), "{main}");
}
