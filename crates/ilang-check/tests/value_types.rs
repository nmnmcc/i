//! Requirements of value-types V/R/P/O/K/X, independent of generated goldens.
mod common;
use ilang_check::{Checked, check, code, hir::*, order, query, types};
use ilang_package::{Diagnostic, PackageGraph};

fn checked(files: &[(&str, &str)]) -> (PackageGraph, Checked) {
    let (g, _, _) = common::check_files(files);
    let c = check(&g);
    (g, c)
}
fn good(src: &str) -> (PackageGraph, Checked) {
    let (g, c) = checked(&[("src/main.i", src)]);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    (g, c)
}
fn bad(src: &str, code: &str) {
    let (g, c) = checked(&[("src/main.i", src)]);
    assert!(
        c.diags.iter().any(|d| d.code == code),
        "{src}: expected {code}: {:?}",
        g.sources.render_all(&c.diags)
    );
}
fn alias(c: &Checked, name: &str) -> String {
    let p = c.outcome.program().unwrap();
    let (i, t) = p
        .types
        .iter()
        .enumerate()
        // The library has types of these names too (`i/syntax.Item`).
        .find(|(_, t)| {
            t.name == name && p.module(t.module).package != p.module(p.prelude.unwrap()).package
        })
        .unwrap();
    c.outcome.types().unwrap().alias_types[&TypeId(i as u32)].text(&types::type_names(p, t.module))
}

fn recovery_order_invariant(files: &[(&str, &str)]) {
    let (g, _) = checked(files);
    let (p, ds) = ilang_check::resolve_program(&g);
    assert!(!ds.iter().any(Diagnostic::is_error), "{:?}", ds);
    let mut p = p.unwrap();
    let (normal, ds) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    order::reverse_type_ties(&mut p);
    let (reverse, rs) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    let diagnostics = |ds: Vec<Diagnostic>| {
        let mut ds = ds.into_iter().map(|d| format!("{d:?}")).collect::<Vec<_>>();
        ds.sort();
        ds
    };
    assert_eq!(diagnostics(ds), diagnostics(rs));
    assert_eq!(normal.alias_types, reverse.alias_types);
    assert_eq!(normal.schemes, reverse.schemes);
}

#[test]
fn annotation_instances_and_local_sharing() {
    // each completed generalized source occurrence is a fresh instance.
    good(
        "id = (x) { x }\ntwice = (f : id, n : Int) { f(f(n)) }\nuse = () { (twice(id, 3), twice(id, 4)) }",
    );
    // a source parameter's one stored monotype is shared in its body.
    good(
        "f = (xs : List(Int)) { acc : xs = []  acc }\nfitted = (s : String) { [x = \"a\"] = [s]  y : x = \"b\"  y }",
    );
    bad("f = (x : Int) { y : x = \"s\"  y }", code::TYPE_MISMATCH);
    bad("id = (x) { x }\nSame = id", code::VALUE_TYPE_OPEN);
    bad(
        "id = (x) { x }\ng = id(id)\nG = g",
        code::VALUE_TYPE_NOT_FIXED,
    );
}

#[test]
fn pending_scopes_and_identity_shadowing() {
    // V3 reserves the entire header and pattern, even when an outer exists.
    for src in [
        "x = 1\nf = (x, y : x) { y }",
        "f = (x) -> x { x }",
        "f = (g : f) { g }",
        "f = (x) { (a, b : a) = (1, 2)  b }",
    ] {
        bad(src, code::VALUE_TYPE_OWN_SCOPE);
    }
    good("f = () { inner = (f : Int) { y : f = f  y }  inner(1) }");
    bad(
        "f = () { f = (x : f) { x }  f }",
        code::VALUE_TYPE_OWN_SCOPE,
    );
    bad(
        "(m = i/core)\nf = (m, x : m.inspect) { x }",
        code::NOT_A_MODULE,
    );
    bad("(i/core)\nT = core", code::MODULE_AS_VALUE);
    bad("(i/core)\nT = core.missing", code::NO_MEMBER);
}

#[test]
fn closed_aliases_and_patterns_complete_eagerly() {
    // a closed scalar is read exactly; permanent binders are aliases.
    let (_, c) = good(
        "value : Int = 1\nRead = value\nPair(A, B) = { (A, B) }\np : (Int, String) = (1, \"a\")\nPair(Left, Right) = p\nComposite(A) = { (A, value) }\nuse = (x : Read, y : Left) { x + y }",
    );
    assert_eq!(alias(&c, "Read"), "Int");
    assert_eq!(alias(&c, "Left"), "Int");
    assert_eq!(alias(&c, "Right"), "String");
    assert_eq!(alias(&c, "Composite"), "(A, Int)");
    // P5 checks even a pattern binding nothing.
    bad(
        "Box(A) = (A)\nv : Int = 1\nBox(_) = v",
        code::TYPE_PATTERN_MISMATCH,
    );
    bad(
        "Box(A) = (A)\nv : Box(Int) = Box(1)\nBox(Int) = v",
        code::TYPE_PATTERN_BINDER_IS_TYPE,
    );
    bad(
        "Box(A) = (A)\nv = Box(1)\nBox(Foo, Foo) = v",
        code::DEFINED_TWICE,
    );
}

#[test]
fn type_edges_do_not_change_runtime_needs_or_generalization() {
    // a depends on b only for inference; b still has no runtime need a.
    let (_, c) = good("a = (x : b) { x }\nb : Int = 1");
    let p = c.outcome.program().unwrap();
    let m = common::module(p, "app/main");
    assert!(order::needs(p, m)[0].0.is_empty());
    assert_eq!(
        p.order
            .groups
            .iter()
            .filter(|g| g[0].module == m)
            .map(|g| g[0].index)
            .collect::<Vec<_>>(),
        vec![1, 0]
    );
    for src in [
        "a = (n : b) { n }\nb = a(1)",
        "A = f\nf = (x : A) { x }",
        "a = (x : b) { x }\nb = (x : a) { x }",
    ] {
        bad(src, code::VALUE_TYPE_CIRCLE);
    }
    bad("A = List(A)", code::ALIAS_CIRCLE);
}

#[test]
fn early_contexts_preserve_dependency_provenance() {
    // even a completed Int alias remains forbidden at early uses.
    for src in [
        "n : Int = 1\nA = n\nBox = (A)",
        "n : Int = 1\nA = n\n@external(\"env\",\"f\")\nf : (A) -> Int",
        "n : Int = 1\nA = n\nf = () <- (x : A) { x }",
        "n : Int = 1\nA = n\n@host(\"env\")\nService = A",
        "n : Int = 1\nA = n\nf : () <- (A) -> Int = () { 1 }",
    ] {
        bad(src, code::VALUE_TYPE_PLACE);
    }
}

#[test]
fn source_module_alias_is_the_foreign_closed_read_boundary() {
    // library completion may fix decode while leaving encode live.
    let lib = "(\n\tCodec\n\tsize\n)\nCodec(D, E) = (decode = (String) -> D, encode = (E) -> String)\nmake = <D, E>(d : (String) -> D, e : (E) -> String) {\n\tCodec(decode = d, encode = e)\n}\nid = (x) { x }\nsize = id(make((s : String) -> Int { 1 }, (n : Int) -> String { \"\" }))\nCodec(LocalSize, _) = size";
    let client = "((Codec) = app/lib)\nCodec(RemoteSize,_) = lib.size";
    recovery_order_invariant(&[("src/lib.i", lib), ("src/client.i", client)]);
    let (g, c) = checked(&[("src/lib.i", lib), ("src/client.i", client)]);
    assert!(
        c.diags.iter().any(|d| d.code == code::VALUE_TYPE_NOT_FIXED
            && d.message.contains("lib.LocalSize")
            && d.message.contains("export")),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    // later written patterns are still original completion demands.
    let own = [
        lib,
        "\nuse = (value : LocalSize) {value}\nCodec(Again,_) = size",
    ]
    .concat();
    recovery_order_invariant(&[("src/main.i", &own)]);
    let (_, c) = good(&own);
    assert_eq!(alias(&c, "LocalSize"), "Int");
    assert_eq!(alias(&c, "Again"), "Int");
    let whole = [own, "\nwhole = (value : size) {value}".into()].concat();
    recovery_order_invariant(&[("src/main.i", &whole)]);
    bad(&whole, code::VALUE_TYPE_NOT_FIXED);
    let lib = lib.replacen(
        "(\n\tCodec\n\tsize\n)",
        "(\n\tCodec\n\tsize\n\tLocalSize\n)",
        1,
    );
    recovery_order_invariant(&[("src/lib.i", &lib), ("src/client.i", client)]);
    let closed_wrapped = lib.replace("size = id", "size : Codec(Int,Int) = id");
    let (_, c) = checked(&[("src/lib.i", &closed_wrapped), ("src/client.i", client)]);
    assert!(!c.diags.iter().any(Diagnostic::is_error), "{:?}", c.diags);
    assert_eq!(alias(&c, "RemoteSize"), "Int");
    recovery_order_invariant(&[("src/lib.i", &closed_wrapped), ("src/client.i", client)]);
    let (g, c) = checked(&[
        ("src/lib.i", &lib),
        (
            "src/client.i",
            "((LocalSize) = app/lib)\nRemoteSize = LocalSize",
        ),
    ]);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    recovery_order_invariant(&[
        ("src/lib.i", &lib),
        (
            "src/client.i",
            "((LocalSize) = app/lib)\nRemoteSize = LocalSize",
        ),
    ]);
    // An ordinary alias copied from a completed alias has no new Of site.
    let p = c.outcome.program().unwrap();
    let (_, ds) = types::check(p, &g.sources);
    assert!(!ds.iter().any(Diagnostic::is_error));
    // Inference guidance should prefer an exported transitive alias over a private one.
    let lib = [
        lib.replace(
            "(\n\tCodec\n\tsize\n\tLocalSize\n)",
            "(\n\tCodec\n\tsize\n\tPublicSize\n)",
        ),
        "\nPublicSize = LocalSize".into(),
    ]
    .concat();
    let (_, c) = checked(&[("src/lib.i", &lib), ("src/client.i", client)]);
    assert!(
        c.diags.iter().any(|d| d.code == code::VALUE_TYPE_NOT_FIXED
            && d.message.contains("use lib.PublicSize")
            && !d.message.contains("; export")),
        "{:?}",
        c.diags
    );
}

#[test]
fn query_recovery_keeps_unrelated_results() {
    // Explicit recovery permits failed reads, never invented aliases.
    let (g, _) = checked(&[(
        "src/main.i",
        "a = (x : b) { x }\nb = a(1)\nanswer : Int = 42",
    )]);
    let c = query::check_for_queries(&g);
    assert!(c.types().is_some());
    assert!(c.diags.iter().any(|d| d.code == code::VALUE_TYPE_CIRCLE));
}

#[test]
fn expanded_places_and_constant_head_alias_parts() {
    // checking only each Of misses the union surrounding two local holders.
    bad(
        "pick = <A, B>(a : A, b : B, c : Bool) {\n\tresult = c |> (True()) { a } & (False()) { b }\n\t(result, a, b)\n}\nuse = (f : pick) { f }",
        code::TYPE_PLACE,
    );
    bad(
        "f = (a,b) { g = (x : List(a | b)) { x }  g }",
        code::TYPE_PLACE,
    );
    // exact constants are observations; they cannot fill a source hole.
    good("Tail(A) = { (A, Int) }\np : (String, Int) = (\"a\", 1)\nTail(Text) = p");
    bad(
        "Tail(A) = { (A, Int) }\np : (String, String) = (\"a\", \"b\")\nTail(Text) = p",
        code::TYPE_PATTERN_MISMATCH,
    );
    bad(
        "Dup(A) = { (A, A) }\np : (Int, Int) = (1, 2)\nDup(Text) = p",
        code::TYPE_PATTERN_FORM,
    );
    bad(
        "Fn(A) = (A) -> A\nf = (x : Int) {x}\nFn(Text) = f",
        code::TYPE_PATTERN_FORM,
    );
}

#[test]
fn imported_pattern_binders_are_never_reclassified() {
    // an imported User changes the collision, never the item kind.
    let files = [
        ("src/types.i", "(\n\tUser\n)\nUser = Opaque"),
        (
            "src/main.i",
            "(\n\t(User) = app/types\n)\nBox(A) = (A)\nv : Box(Int) = Box(1)\nBox(User) = v",
        ),
    ];
    let (g, c) = checked(&files);
    assert!(
        c.diags
            .iter()
            .any(|d| d.code == code::TYPE_PATTERN_BINDER_IS_TYPE),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    bad("Pair(A,_) = macro_type()", code::TYPE_PARAM_FORM);
    bad(
        "(\n\tm = i/core\n)\nf = () {\n\tm = {\n\t\tx : m.inspect = 1\n\t\tx\n\t}\n\tm\n}",
        code::NOT_A_MODULE,
    );
}

#[test]
fn eager_alias_dependencies_and_reverse_ties() {
    let src = "Wrap(A) = (A)\nComposite = List(Item)\nv : Wrap(Int) = Wrap(1)\nWrap(Item) = v\nleft : Int = 1\nright : String = \"x\"\nL = left\nR = right\nuse = (x : Composite) { x }";
    let (g, c) = good(src);
    let (mut p, first) = c.outcome.into_typed().unwrap();
    let first = first.alias_types;
    order::reverse_type_ties(&mut p);
    let (second, ds) = types::check(&p, &g.sources);
    assert!(
        !ds.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&ds)
    );
    assert_eq!(first, second.alias_types);
    let (second, ds) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    assert!(
        !ds.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&ds)
    );
    assert_eq!(first, second.alias_types);
}

#[test]
fn r7_closed_source_annotations_and_direct_roots() {
    let base = "(\n\tCodec\n\tsize\n\tLocalSize\n)\nCodec(D, E) = (decode = (String) -> D, encode = (E) -> String)\nmake = <D, E>(d : (String) -> D, e : (E) -> String) {\n\tCodec(decode = d, encode = e)\n}\nsize = make((s : String) -> Int { 1 }, (n : Int) -> String { \"\" })\nCodec(LocalSize, _) = size\nlater = () { size.encode(2) }";
    let client = "((Codec) = app/lib)\nCodec(RemoteSize,_) = lib.size";
    recovery_order_invariant(&[("src/lib.i", base), ("src/client.i", client)]);
    // R7 gates both a direct constructor-shaped root and a weak wrapped root.
    let (g, c) = checked(&[("src/lib.i", base), ("src/client.i", client)]);
    assert!(
        c.diags.iter().any(|d| d.code == code::VALUE_TYPE_NOT_FIXED),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    let closed = base.replace("size = make", "size : Codec(Int,Int) = make");
    recovery_order_invariant(&[("src/lib.i", &closed), ("src/client.i", client)]);
    let (g, c) = checked(&[("src/lib.i", &closed), ("src/client.i", client)]);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    assert_eq!(alias(&c, "RemoteSize"), "Int");
}

#[test]
fn exported_aliases_cannot_leak_private_nominal_types() {
    // the source value being public does not export a private nominal type.
    bad(
        "(\n\tAlias\n)\nSecret = ()\nvalue = Secret()\nAlias = value",
        code::EXPORT_HIDDEN_TYPE,
    );
    bad(
        "(\n\tuse\n)\nSecret = ()\nvalue = Secret()\nA = value\nuse : (A) -> A = (x) { x }",
        code::EXPORT_HIDDEN_TYPE,
    );
    good("(A)\nvalue : Int = 1\nA = value");
}

#[test]
fn query_sources_heads_binders_and_outline() {
    // each written role has a different navigation target.
    let src = "Pair(A, B) = { (A, B) }\nvalue : (Int, String) = (1, \"a\")\nPair(Left, Right) = value\nuse = (x : Left) { x }";
    let (g, c) = good(src);
    let p = c.outcome.program().unwrap();
    let m = common::module(p, "app/main");
    let q = query::Query::new(&g, p, c.outcome.types());
    let head = src.find("Pair(Left").unwrap() as u32;
    assert_eq!(q.definition_at(m, head).unwrap().span.start, 0);
    let source = src.find("= value").unwrap() as u32 + 2;
    assert_eq!(
        q.definition_at(m, source).unwrap().span.start,
        src.find("value :").unwrap() as u32
    );
    let left = src.find("Left, Right").unwrap() as u32;
    assert!(q.type_at(m, left).unwrap().code.contains("Left = Int"));
    let symbols = q.symbols(m);
    assert!(symbols.iter().any(|s| s.name == "Left"));
    assert!(symbols.iter().any(|s| s.name == "Right"));
}

#[test]
fn a_consumer_cannot_fix_the_library() {
    // adding only a consumer Of demand leaves the library interface intact.
    let lib = "(\n\tCell\n\tr\n\treset\n)\nCell(A) = (get = () -> A, set = (A) -> ())\ncell = <A>(x : A) { Cell(get = () { x }, set = (y : A) { () }) }\nr = cell(1)\nput = <A>(c : Cell(A), value : A) { c.set(value) }\nreset = () { put(r, \"s\") }";
    let (g, base) = checked(&[("src/lib.i", lib)]);
    assert!(
        !base.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&base.diags)
    );
    let (g, consumer) = checked(&[
        ("src/lib.i", lib),
        ("src/main.i", "(app/lib)\nRead = lib.r"),
    ]);
    assert!(
        consumer
            .diags
            .iter()
            .any(|d| d.code == code::VALUE_TYPE_NOT_FIXED),
        "{:?}",
        g.sources.render_all(&consumer.diags)
    );
    fn library_schemes(c: &Checked) -> Vec<(String, String)> {
        let p = c.outcome.program().unwrap();
        let m = common::module(p, "app/lib");
        p.module(m)
            .defs
            .iter()
            .enumerate()
            .map(|(i, d)| {
                (
                    d.name.clone(),
                    c.outcome.types().unwrap().schemes[&DefId {
                        module: m,
                        index: i as u32,
                    }]
                        .clone(),
                )
            })
            .collect()
    }
    assert_eq!(library_schemes(&base), library_schemes(&consumer));
}

#[test]
fn fixation_keeps_constraints_and_rejects_earlier_weak_parts() {
    // an ordinary generic helper avoids a narrowed known-field fact.
    let prefix = "Cell(A) = (get = () -> A, set = (A) -> ())\ncell = <A>(x : A) { Cell(get = () { x }, set = (y : A) { () }) }\nput = <A>(c : Cell(A), value : A) { c.set(value) }\nr = cell(1)\n";
    good(&[prefix, "later = () {put(r,\"s\")}"].concat());
    let src = [prefix, "Read = r\nlater = () {put(r,\"s\")}"].concat();
    let (g, c) = checked(&[("src/main.i", &src)]);
    assert!(
        c.diags
            .iter()
            .any(|d| d.code == code::TYPE_MISMATCH && d.message.contains("fixed here")),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    let wide = src.replace("r = cell(1)", "r : Cell(Int | String) = cell(1)");
    good(&wide);
    let earlier = [
        prefix,
        "get = () {r}\nRead = get\nlater = () {put(r,\"s\")}",
    ]
    .concat();
    let (g, c) = checked(&[("src/main.i", &earlier)]);
    assert!(
        c.diags.iter().any(|d| d.code == code::VALUE_TYPE_NOT_FIXED),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    assert!(!c.diags.iter().any(|d| d.message.contains("fixed here")));
    let mut p = c.outcome.into_program().unwrap();
    order::reverse_type_ties(&mut p);
    let (_, ds) = types::check(&p, &g.sources);
    assert!(ds.iter().any(|d| d.code == code::VALUE_TYPE_NOT_FIXED));
    assert!(!ds.iter().any(|d| d.message.contains("fixed here")));
}

#[test]
fn every_bad_dependency_component_recovers_without_publishing_aliases() {
    for cycle in [
        "A = f\nf = (x : A) {x}",
        "a = (x : b) {x}\nb = (x : a) {x}",
        "a = (x : b) {x}\nb = a(1)",
    ] {
        let src = [cycle, "\nanswer : Int = 42"].concat();
        let (g, _) = checked(&[("src/main.i", &src)]);
        let c = query::check_for_queries(&g);
        assert!(c.diags.iter().any(|d| d.code == code::VALUE_TYPE_CIRCLE));
        let typed = c.outcome.types().unwrap();
        let p = c.outcome.program().unwrap();
        let m = common::module(p, "app/main");
        let answer = p
            .module(m)
            .defs
            .iter()
            .position(|d| d.name == "answer")
            .unwrap();
        assert_eq!(
            typed.schemes[&DefId {
                module: m,
                index: answer as u32
            }],
            "Int"
        );
        for id in &p.module(m).types {
            assert!(!typed.alias_types.contains_key(id));
        }
    }
}

#[test]
fn alias_formals_and_written_holes_are_instantiated_per_use() {
    // Completion closes the Of part; ordinary written formals/holes keep their rules.
    good(
        "port : Int = 1\nT = { (port, _) }\nf = () {\n\ta : T = (1, \"s\")\n\tb : T = (2, 3)\n\t(a, b)\n}",
    );
    let prefix = "Cell(A) = (get = () -> A, set = (A) -> ())\nport : Int = 1\n";
    // A sum may not have two members of one head; a union written in place
    // still requires equal arguments of an invariant head after substitution.
    bad(
        &[prefix, "T(A) = Cell(A) | Cell(port)\nf = (x : T(Int)) {x}"].concat(),
        code::SUM_MEMBERS_SAME,
    );
    bad(
        &[prefix, "f = (x : { Cell(String) | Cell(port) }) {x}"].concat(),
        code::TYPE_INVARIANT,
    );
    good(&[prefix, "f = (x : { Cell(Int) | Cell(port) }) {x}"].concat());
}

#[test]
fn places_keep_local_declaration_identity_before_allocation() {
    bad(
        "port : Int = 1\nuse = () {\n\tg : <A, B>(A | B, port) -> Int = (x, y) { 1 }\n\tg\n}",
        code::TYPE_PLACE,
    );
}

#[test]
fn standard_library_reverse_order_and_recovery_preserve_types() {
    // Compare ordinary standard-library inference in both orders.
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../stdlib");
    let options = ilang_package::LoadOptions {
        // The schema tests deliberately exercise value-derived types; this
        // check measures the ordinary library without that feature.
        tests: false,
        write_lock: false,
        offline: true,
        ..Default::default()
    };
    let (g, ds) = ilang_package::load_with(&root, &options);
    assert!(
        !ds.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&ds)
    );
    let c = check(&g);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    // i/time uses i/clock, so the standard library now has Of sites.
    let (mut p, normal) = c.outcome.into_typed().unwrap();
    let before = p.order.groups.clone();
    let init = p.order.init.clone();
    let needs = p
        .modules
        .iter()
        .enumerate()
        .map(|(i, _)| order::needs(&p, ModuleId(i as u32)))
        .collect::<Vec<_>>();
    order::reverse_type_ties(&mut p);
    assert_ne!(before, p.order.groups);
    assert_eq!(init, p.order.init);
    assert_eq!(
        needs,
        p.modules
            .iter()
            .enumerate()
            .map(|(i, _)| order::needs(&p, ModuleId(i as u32)))
            .collect::<Vec<_>>()
    );
    let (reversed, ds) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    assert!(
        !ds.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&ds)
    );
    assert_eq!(normal.schemes, reversed.schemes);
    assert_eq!(normal.scheme_types, reversed.scheme_types);
    assert_eq!(normal.alias_types, reversed.alias_types);
}

/// Outcome of one case of the language corpus in
/// `spec_corpus_reverse_order_and_recovery`.
enum SpecCase {
    Compared,
    Rejected,
}

/// Checks one case of the language corpus (a `.i` file or a project directory)
/// in normal and
/// reversed type-tie order. Each case is loaded into its own package graph, so
/// the result does not depend on any other case.
fn spec_case_reverse_order_and_recovery(
    path: &std::path::Path,
    pending: bool,
) -> Result<SpecCase, String> {
    let options = ilang_package::LoadOptions {
        write_lock: false,
        offline: true,
        ..Default::default()
    };
    let temp = tempfile::tempdir().unwrap();
    let project = if path.is_dir() {
        path.to_path_buf()
    } else {
        common::write_manifest(temp.path(), "spec");
        std::fs::create_dir(temp.path().join("test")).unwrap();
        std::fs::copy(
            path,
            temp.path().join("test").join(path.file_name().unwrap()),
        )
        .unwrap();
        temp.path().to_path_buf()
    };
    let header = std::fs::read_to_string(if path.is_dir() {
        path.join("i.toml")
    } else {
        path.to_path_buf()
    })
    .unwrap();
    let expects_compile_error = header.lines().any(|line| {
        line.starts_with("// expect: compile-error") || line.starts_with("# expect: compile-error")
    });
    let (g, load_diags) = ilang_package::load_with(&project, &options);
    if load_diags.iter().any(Diagnostic::is_error) {
        if !expects_compile_error {
            return Err(format!("unexpected load failure: {load_diags:?}"));
        }
        return Ok(SpecCase::Rejected);
    }
    let (p, resolve_diags) = ilang_check::resolve_program(&g);
    // Parser-rejected cases have no inference graph to permute.
    let Some(mut p) = p else {
        // POLY1's intended passing case is explicitly pending in the shared
        // spec inventory. Still check its precise current refusal; do not
        // hide load failures or unrelated parser errors, or skip any case
        // that does produce an inference graph.
        let errors: Vec<_> = resolve_diags.iter().filter(|d| d.is_error()).collect();
        let pending_poly = pending
            && !errors.is_empty()
            && errors.iter().all(|d| {
                d.code == "E0101"
                    && d.message
                        == "a function type with type parameters must be the type of a binding"
            });
        if !expects_compile_error && !pending_poly {
            return Err(format!("unexpected parse failure: {resolve_diags:?}"));
        }
        return Ok(SpecCase::Rejected);
    };
    let prior_errors = resolve_diags.iter().any(Diagnostic::is_error);
    let (normal, ds) = types::check_keeping_locals_with_errors(&p, &g.sources, prior_errors);
    let init = p.order.init.clone();
    order::reverse_type_ties(&mut p);
    let (reverse, rs) = types::check_keeping_locals_with_errors(&p, &g.sources, prior_errors);
    let diagnostics = |ds: Vec<Diagnostic>| {
        let mut ds = ds
            .into_iter()
            .map(|d| format!("{:?}", d))
            .collect::<Vec<_>>();
        ds.sort();
        ds
    };
    let mut failures = Vec::new();
    if init != p.order.init {
        failures.push(format!(
            "init order changed: {:?} != {:?}",
            init, p.order.init
        ));
    }
    let (ds, rs) = (diagnostics(ds), diagnostics(rs));
    if ds != rs {
        failures.push(format!(
            "diagnostics differ:\n  normal:  {ds:?}\n  reverse: {rs:?}"
        ));
    }
    if normal.schemes != reverse.schemes {
        failures.push(format!(
            "schemes differ:\n  normal:  {:?}\n  reverse: {:?}",
            normal.schemes, reverse.schemes
        ));
    }
    if normal.alias_types != reverse.alias_types {
        failures.push(format!(
            "alias types differ:\n  normal:  {:?}\n  reverse: {:?}",
            normal.alias_types, reverse.alias_types
        ));
    }
    if failures.is_empty() {
        Ok(SpecCase::Compared)
    } else {
        Err(failures.join("\n"))
    }
}

/// The cases of the language corpus: each `.i` file and each directory in a
/// section directory of `root`, sorted by path.
fn spec_case_paths(root: &std::path::Path) -> Vec<std::path::PathBuf> {
    let mut cases = Vec::new();
    for section in std::fs::read_dir(root).unwrap() {
        let section = section.unwrap().path();
        if !section.is_dir() {
            continue;
        }
        for path in std::fs::read_dir(section).unwrap() {
            let path = path.unwrap().path();
            if path.is_dir() || path.extension().is_some_and(|x| x == "i") {
                cases.push(path);
            }
        }
    }
    cases.sort();
    cases
}

/// A case's key in the cost table: its path under `root`, as the spec suite
/// names it (`<section>/<case>`).
fn spec_case_key(root: &std::path::Path, path: &std::path::Path) -> String {
    path.strip_prefix(root)
        .unwrap()
        .to_string_lossy()
        .into_owned()
}

/// The keys of `cases`, sorted as strings (the order of the cost table).
fn spec_case_keys(root: &std::path::Path, cases: &[std::path::PathBuf]) -> Vec<String> {
    let mut keys: Vec<String> = cases.iter().map(|path| spec_case_key(root, path)).collect();
    keys.sort();
    keys
}

/// The plan of the case keys with the costs of the set `value-type-recovery-cases` of
/// the cost table (`CHECKS_COSTS`, or `ci/costs.json`); without the table,
/// `fallback_shards` shards of equal cases.
fn value_type_plan(keys: &[String], fallback_shards: usize) -> ilang_shard::CasePlan {
    let costs = std::env::var_os("CHECKS_COSTS")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../ci/costs.json")
        });
    ilang_shard::plan_cases(&costs, "value-type-recovery-cases", keys, fallback_shards)
}

#[test]
fn value_type_shards_cover_every_case_once_within_the_budget() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/spec");
    let keys = spec_case_keys(&root, &spec_case_paths(&root));
    let planned = value_type_plan(&keys, 1);
    let errors = planned.partition_errors(&keys);
    assert!(
        errors.is_empty(),
        "the value type shards are not a partition of the cases:\n{}",
        errors.join("\n")
    );
    let over: Vec<String> = planned
        .plan
        .over_budget
        .iter()
        .map(|unit| format!("{} costs {} s", unit.key, unit.cost))
        .collect();
    assert!(
        over.is_empty(),
        "a case alone is over the budget of {} s, so no shard can hold it within the budget:\n{}",
        planned.budget_seconds,
        over.join("\n")
    );
}

#[test]
fn spec_corpus_reverse_order_and_recovery() {
    // Checklist 9.11: compare real corpus inference, including recovery paths.
    // The property is per case (each case is its own package graph), so the
    // cases run in parallel on `available_parallelism()` scoped threads that
    // take the next case from a shared index. Every failure is collected with
    // its path and reported together at the end.
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/spec");
    let pending: Vec<_> = std::fs::read_to_string(root.join("syn3-pending.txt"))
        .unwrap()
        .lines()
        .map(|line| line.split('#').next().unwrap_or("").trim().to_owned())
        .filter(|line| !line.is_empty())
        .collect();
    let mut cases = spec_case_paths(&root);
    // `VALUE_TYPES_SHARD=k` and `VALUE_TYPES_SHARD_OF=n` keep the cases of
    // shard k (0-based) of the n that the cost table plans, for CI's jobs.
    let shard = |name: &str| {
        std::env::var(name).ok().map(|text| {
            text.parse::<usize>()
                .unwrap_or_else(|_| panic!("{name} must be a number, not {text:?}"))
        })
    };
    match (shard("VALUE_TYPES_SHARD"), shard("VALUE_TYPES_SHARD_OF")) {
        (None, None) => {}
        (Some(k), Some(n)) => {
            assert!(
                k < n,
                "VALUE_TYPES_SHARD must be below VALUE_TYPES_SHARD_OF, not {k} of {n}"
            );
            let keys = spec_case_keys(&root, &cases);
            let planned = value_type_plan(&keys, n);
            for note in planned.notes("value types") {
                eprintln!("{note}");
            }
            let kept: std::collections::BTreeSet<&str> = planned
                .shard_keys(k, n, "VALUE_TYPES_SHARD_OF")
                .iter()
                .map(String::as_str)
                .collect();
            cases.retain(|path| kept.contains(spec_case_key(&root, path).as_str()));
            eprintln!("value types: shard {k} of {n}, {} cases", cases.len());
        }
        _ => panic!("VALUE_TYPES_SHARD and VALUE_TYPES_SHARD_OF are set together or not at all"),
    }
    let discovered = cases.len();
    let workers = std::thread::available_parallelism()
        .map_or(1, |n| n.get())
        .min(discovered.max(1));
    let next = std::sync::atomic::AtomicUsize::new(0);
    let timings = std::sync::Mutex::new(Vec::new());
    let results = std::thread::scope(|scope| {
        let handles = (0..workers)
            .map(|_| {
                scope.spawn(|| {
                    let mut out = Vec::new();
                    loop {
                        let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        let Some(path) = cases.get(i) else { break };
                        let is_pending = pending.iter().any(|name| path == &root.join(name));
                        let started = std::time::Instant::now();
                        let result = std::panic::catch_unwind(|| {
                            spec_case_reverse_order_and_recovery(path, is_pending)
                        })
                        .unwrap_or_else(|panic| {
                            let message = panic
                                .downcast_ref::<String>()
                                .cloned()
                                .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
                                .unwrap_or_else(|| "non-string panic".into());
                            Err(format!("panicked: {message}"))
                        });
                        timings
                            .lock()
                            .unwrap()
                            .push((spec_case_key(&root, path), started.elapsed().as_secs_f64()));
                        out.push((path, result));
                    }
                    out
                })
            })
            .collect::<Vec<_>>();
        handles
            .into_iter()
            .flat_map(|h| h.join().unwrap())
            .collect::<Vec<_>>()
    });
    if let Some(path) = std::env::var_os("CHECKS_TIMINGS") {
        use std::io::Write;
        let path = std::path::PathBuf::from(path);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
            .unwrap();
        for (key, seconds) in timings.into_inner().unwrap() {
            writeln!(
                file,
                "{{\"set\":\"value-type-recovery-cases\",\"key\":{key:?},\"seconds\":{seconds:.3}}}"
            )
            .unwrap();
        }
    }
    let mut count = 0;
    let mut rejected = 0;
    let mut failures = Vec::new();
    for (path, result) in &results {
        match result {
            Ok(SpecCase::Compared) => count += 1,
            Ok(SpecCase::Rejected) => rejected += 1,
            Err(e) => failures.push(format!("{}: {e}", path.display())),
        }
    }
    failures.sort();
    assert!(
        failures.is_empty(),
        "{} of {} spec cases failed:\n{}",
        failures.len(),
        discovered,
        failures.join("\n")
    );
    assert!(count > 0, "no resolved spec cases");
    assert_eq!(count + rejected, discovered);
    eprintln!(
        "inventory (total, rejected, compared): {:?}",
        (discovered, rejected, count)
    );
}

#[test]
fn alias_exports_preserve_constructor_privacy() {
    // Alias(..) is the same alias export as Alias, not constructor access.
    for exports in ["(Secret, Public)", "(Secret, Public(..))"] {
        let lib = [
            exports,
            // A type and its constructor have one name, so
            // the exported type `Secret` is the labelled type itself, with
            // its constructor not exported.
            "\nSecret = (Int)\nvalue : Secret = Secret(1)\nPublic = value",
        ]
        .concat();
        let (_, c) = checked(&[
            ("src/lib.i", &lib),
            ("src/main.i", "((Public) = app/lib)\nf = (n : Public) { n }"),
        ]);
        assert!(!c.diags.iter().any(Diagnostic::is_error), "{:?}", c.diags);
        assert_eq!(alias(&c, "Public"), "Secret");
        let (_, c) = checked(&[
            ("src/lib.i", &lib),
            ("src/main.i", "((Public) = app/lib)\nx = lib.Secret(1)"),
        ]);
        assert!(
            c.diags.iter().any(|d| d.code == code::NOT_EXPORTED),
            "{:?}",
            c.diags
        );
        let (_, c) = checked(&[
            ("src/lib.i", &lib),
            ("src/main.i", "(app/lib)\nPrivate = lib.value"),
        ]);
        assert!(
            c.diags.iter().any(|d| d.code == code::NOT_EXPORTED),
            "{:?}",
            c.diags
        );
    }
}

#[test]
fn invalid_components_fail_dependents_without_cascading_diagnostics() {
    // downstream annotations/aliases propagate Failed, never infer Never.
    let src = "a = (x : b) {x}\nb = a(1)\nc : b = 1\nD = c\nanswer : Int = 42";
    let (g, _) = checked(&[("src/main.i", src)]);
    let c = query::check_for_queries(&g);
    assert!(c.diags.iter().any(|d| d.code == code::VALUE_TYPE_CIRCLE));
    assert!(
        c.diags
            .iter()
            .all(|d| !d.is_error() || d.code == code::VALUE_TYPE_CIRCLE),
        "{:?}",
        c.diags
    );
    let (p, types) = c.outcome.into_typed().unwrap();
    let m = common::module(&p, "app/main");
    assert_eq!(p.failed_type_groups.len(), 3);
    assert!(types.alias_types.is_empty());
    assert_eq!(p.module(m).bindings.len(), 4);
}

#[test]
fn skipped_quantifiers_and_constant_parts_do_not_choose_instances() {
    // a skip can leave a quantified part alone only at own completion.
    let (_, c) = good(
        "id = (x) { x }\nPair(A, B) = { (A, B) }\none : Int = 1\nv = (id, one)\nPair(_, Number) = v",
    );
    assert_eq!(alias(&c, "Number"), "Int");
    let lib = "(v)\nid = (x) {x}\nv = (id,1)";
    let (_, c) = checked(&[
        ("src/lib.i", lib),
        (
            "src/main.i",
            "(\n\tapp/lib\n)\nPair(A, B) = { (A, B) }\nPair(_, Number) = lib.v",
        ),
    ]);
    assert!(c.diags.iter().any(|d| d.code == code::VALUE_TYPE_OPEN));
    let (_, c) = checked(&[
        ("src/lib.i", lib),
        (
            "src/main.i",
            "(\n\tapp/lib\n)\nPair(A, B) = { (A, B) }\nPair(_, _) = lib.v",
        ),
    ]);
    assert!(c.diags.iter().any(|d| d.code == code::VALUE_TYPE_OPEN));
    // Completion cannot discard the () alternative to find a convenient named head.
    bad(
        "Box(A) = (A)\nv : { Box(Int) | () } = Box(1)\nBox(_) = v",
        code::TYPE_PATTERN_MISMATCH,
    );
    // A constant part introduced by a head alias compares after closing.
    bad(
        "Tagged(A) = { (Int, A) }\nv : (String, Int) = (\"s\", 1)\nTagged(_) = v",
        code::TYPE_PATTERN_MISMATCH,
    );
    bad(
        "id = (x) { x }\nTagged(A) = { (Int, A) }\nv = id((id(id), 1))\nTagged(_) = v",
        code::VALUE_TYPE_NOT_FIXED,
    );
    // A closed function constant is permitted inside an otherwise linear head.
    let (_, c) = good(
        "Fixed(A) = { (() -> Int, A) }\nv : (() -> Int, String) = (() { 1 }, \"s\")\nFixed(Text) = v",
    );
    assert_eq!(alias(&c, "Text"), "String");
}

#[test]
fn dependency_diagnostics_keep_reader_span_alias_chain_and_return_path() {
    // preserve the annotation and a real dependency path through aliases.
    let src = "Alias = b\na = (x : Alias) {x}\nb = a(1)";
    let (_, c) = checked(&[("src/main.i", src)]);
    let d = c
        .diags
        .iter()
        .find(|d| d.code == code::VALUE_TYPE_CIRCLE)
        .unwrap();
    assert_eq!(
        d.span.start as usize,
        src.find("x : Alias").unwrap() + "x : ".len()
    );
    assert!(d.message.contains("through Alias"), "{}", d.message);
    assert!(d.message.contains("a -> b -> a"), "{}", d.message);
}

#[test]
fn independent_review_reproducers() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/value_type_review");
    let cases = std::fs::read_to_string(root.join("cases.tsv")).unwrap();
    for case in cases.lines() {
        let (name, wanted) = case.split_once('\t').unwrap();
        let (g, ds) = ilang_package::load_with(
            &root.join(name),
            &ilang_package::LoadOptions {
                tests: false,
                write_lock: false,
                offline: true,
                ..Default::default()
            },
        );
        assert!(!ds.iter().any(Diagnostic::is_error), "{name}: {:?}", ds);
        let c = check(&g);
        if wanted.is_empty() {
            assert!(
                !c.diags.iter().any(Diagnostic::is_error),
                "{name}: {:?}",
                g.sources.render_all(&c.diags)
            );
        } else {
            for code in wanted.split(',') {
                assert!(
                    c.diags.iter().any(|d| d.code == code),
                    "{name}: {:?}",
                    g.sources.render_all(&c.diags)
                );
            }
        }
        if name == "same_type_explicit" {
            assert_eq!(alias(&c, "Item"), "Int");
        }
        if name == "fix_location" {
            let d = c
                .diags
                .iter()
                .find(|d| d.code == code::TYPE_MISMATCH)
                .unwrap();
            assert!(d.message.contains("review/main:6:"), "{}", d.message);
        }
        let q = query::check_for_queries(&g);
        assert!(q.program().is_some(), "{name}");
    }
}

#[test]
fn normalized_shapes_preserve_skips_and_nested_heads() {
    let (_, c) = good(
        "Box(A) = (A)\nleft : Int = 1\nright : Int = 2\nv = True() |> (True()) { Box(left) } & (False()) { Box(right) }\nBox(Item) = v",
    );
    assert_eq!(alias(&c, "Item"), "Int");
    let (_, c) = good(
        "Outer(A) = (A)\nBox(A) = (A)\nleft : Int = 1\nright : Int = 2\nv = True() |> (True()) { Outer(Box(left)) } & (False()) { Outer(Box(right)) }\nOuter(Box(Item)) = v",
    );
    assert_eq!(alias(&c, "Item"), "Int");
    good(
        "Cell(A) = (get = () -> A, set = (A) -> ())\ncell = <A>(x : A) { Cell(get = () { x }, set = (y : A) { () }) }\nput = <A>(c : Cell(A), x : A) { c.set(x) }\nPair(A, B) = { (A, B) }\npack = <A>(a : Cell(A), b : Bool) {\n\t(a, b |> (True()) { (1, a) } & (False()) { (2, a) })\n}\n(a, v) = pack(cell(1), True())\nPair(Item, _) = v\nlater = () { put(a, \"s\") }",
    );
}

#[test]
fn cached_templates_preserve_hole_sharing_and_deferred_constraints() {
    let prefix = "Cell(A) = (get = () -> A, set = (A) -> ())\nci : Cell(Int) = Cell(get = () { 1 }, set = (x : Int) { () })\ncs : Cell(String) = Cell(get = () { \"s\" }, set = (x : String) { () })\nport : Int = 1\nDuo(A) = { (Cell(A), Cell(A)) }\nT = { (Duo(_), port) }\n";
    bad(&[prefix, "a : T=((ci,cs),2)"].concat(), code::TYPE_MISMATCH);
    good(&[prefix, "a : T=((ci,ci),3)\nb : T=((cs,cs),4)"].concat());
    bad(
        "Cell(A) = (get = () -> A, set = (A) -> ())\nport : Int = 1\nf = (x : { Cell(String) | Cell(port) }) { x }",
        code::TYPE_INVARIANT,
    );
}

#[test]
fn nested_pattern_heads_have_hover_and_definition_targets() {
    let src = "Pair(A, B) = { (A, B) }\nBox(A) = (A)\nv = (Box(1), \"s\")\nPair(Box(Item), _) = v\nx : Item = 1";
    let (g, c) = good(src);
    let p = c.outcome.program().unwrap();
    let m = common::module(p, "app/main");
    let q = query::Query::new(&g, p, c.outcome.types());
    let pos = src.find("Box(Item)").unwrap() as u32;
    let hover = q.type_at(m, pos).unwrap();
    assert!(hover.code.contains("Box"));
    let target = q.definition_at(m, pos).unwrap();
    assert_eq!(target.span.start as usize, src.find("Box(A)").unwrap());
    for bad_src in [
        src.replace("v = (Box(1), \"s\")", "v = 1"),
        src.replace("= v\nx : Item", "= missing\nx : Item"),
    ] {
        let (g, _) = checked(&[("src/main.i", &bad_src)]);
        let c = query::check_for_queries(&g);
        let p = c.outcome.program().unwrap();
        let q = query::Query::new(&g, p, c.outcome.types());
        let m = common::module(p, "app/main");
        let pos = bad_src.find("Box(Item)").unwrap() as u32;
        assert!(q.type_at(m, pos).unwrap().code.contains("Box"));
        assert_eq!(
            q.definition_at(m, pos).unwrap().span.start as usize,
            bad_src.find("Box(A)").unwrap()
        );
    }
}

#[test]
fn annotation_demands_fix_weak_sources_and_keep_generalized_instances() {
    good("id=(x){x}\nv=id(1)\nx : v=1");
    good("id=(x){x}\nv : Int=id(1)\nx : v=2");
    bad("id=(x){x}\nv=id(1)\nx : v=\"s\"", code::TYPE_MISMATCH);
    good("id=(x){x}\nx : id=(n : Int){n}\ny : id=(s : String){s}");
    recovery_order_invariant(&[("src/main.i", "id=(x){x}\nv=id(1)\nx : v=1")]);
}

#[test]
fn qualified_exact_heads_expand_through_named_and_tuple_aliases() {
    let main = "(\n\tapp/lib\n)\nBox(A) = (A)\nv : Box(Int) = Box(1)\nBox(lib.Scalar) = v\nw : (Int, String) = (1, \"s\")\nPair(A, B) = { (A, B) }\nPair(lib.Scalar, lib.Text) = w\np : Box((Int, String)) = Box((1, \"s\"))\nBox(lib.Parts) = p";
    let (g, c) = checked(&[
        (
            "src/lib.i",
            "(\n\tScalar\n\tText\n\tParts\n)\nBase = Int\nScalar = Base\nText = String\nParts = { (Int, String) }",
        ),
        ("src/main.i", main),
    ]);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    good("Head(A) = { (A, () -> Int) }\nv : (Int, () -> Int) = (1, () { 2 })\nHead(Item) = v");
    for body in ["()->Int", "Int|String"] {
        let lib = "(Bad)\nBad=()->Int".replace("()->Int", body);
        let (_, c) = checked(&[
            ("src/lib.i", &lib),
            (
                "src/main.i",
                "(\n\tapp/lib\n)\nBox(A) = (A)\nv : Box(Int) = Box(1)\nBox(lib.Bad) = v",
            ),
        ]);
        assert!(
            c.diags.iter().any(|d| d.code == code::TYPE_PATTERN_FORM),
            "{:?}",
            c.diags
        );
    }
}
