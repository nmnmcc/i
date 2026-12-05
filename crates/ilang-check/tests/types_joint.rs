//! Contracts of joint inference over groups of bindings.
mod common;
use ilang_check::{Checked, check, code, hir::*, order, query, types};
use ilang_package::{Diagnostic, PackageGraph};

fn checked(files: &[(&str, &str)]) -> (PackageGraph, Checked) {
    let (g, _, _) = common::check_files(files);
    let c = check(&g);
    (g, c)
}
fn good(source: &str) -> (PackageGraph, Checked) {
    let (g, c) = checked(&[("src/main.i", source)]);
    assert!(
        !c.diags.iter().any(Diagnostic::is_error),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
    (g, c)
}
fn bad(source: &str, code: &str) {
    let (g, c) = checked(&[("src/main.i", source)]);
    assert!(
        c.diags.iter().any(|d| d.code == code),
        "{:?}",
        g.sources.render_all(&c.diags)
    );
}
fn alias(c: &Checked, name: &str) -> String {
    let p = c.program.as_ref().unwrap();
    let (i, t) = p
        .types
        .iter()
        .enumerate()
        .find(|(_, t)| t.name == name)
        .unwrap();
    c.types.as_ref().unwrap().alias_types[&TypeId(i as u32)].text(&types::type_names(p, t.module))
}

#[test]
fn j1_value_reads_and_block_bindings_preserve_exact_literal_sets() {
    // No reconstruction defaults an existing Con's set to All.
    let (_, c) = good(
        "v = \"GET\"\nx : v = \"GET\"\nMethod = v\nBox(A) = (value = A)\nboxed = Box(value = 8080)\nport = {\n\tBox(value = p) = boxed\n\tp\n}\nPort = port\nparts = (\"GET\", 8080)\nverb = {\n\t(x, _) = parts\n\tx\n}\nVerb = verb\nnumber = {\n\t(_, n) = parts\n\tn\n}\nNumber = number\nchoice = True() |> (True()) { Box(value = 1) } & (False()) { Box(value = 2) }\nChoice = choice\nConfig(A, B) = (method = A, port = B)\nconfig = Config(method = \"GET\", port = 8080)\nConfigType = config\nagain : ConfigType = Config(method = \"GET\", port = 8080)",
    );
    for (name, want) in [
        ("Method", "\"GET\""),
        ("Port", "8080"),
        ("Verb", "\"GET\""),
        ("Number", "8080"),
        ("Choice", "Box(1 | 2)"),
        ("ConfigType", "Config(\"GET\", 8080)"),
    ] {
        assert_eq!(alias(&c, name), want);
    }
    let (_, c) = good("v = (8080, \"GET\")\nport = {\n\t(p, _) = v\n\tp\n}\nPort = port");
    assert_eq!(alias(&c, "Port"), "8080");
    bad("v=\"GET\"\nx : v=\"POST\"", code::TYPE_MISMATCH);
    bad(
        "Box(A) = (A)\nv = Box(1)\nitem = {\n\tBox(i) = v\n\ti\n}\nItem = item\nx : Item = 2",
        code::TYPE_MISMATCH,
    );
    bad(
        "Box(A) = (A)\nv = True() |> (True()) { Box(1) } & (False()) { Box(2) }\nitem = {\n\tBox(i) = v\n\ti\n}\nItem = item\nx : Item = 3",
        code::TYPE_MISMATCH,
    );
    let (_, c) = good("v : Int - 0=1\nNonzero=v\nx : Nonzero=2");
    assert_eq!(alias(&c, "Nonzero"), "Int - 0");
    bad("v : Int-0=1\nNonzero=v\nx : Nonzero=0", code::TYPE_MISMATCH);
}

#[test]
fn j1_j2_flow_facts_do_not_become_value_reads_through_access_or_calls() {
    // inferred access parts come from the bound forms, known parts separately.
    good(
        "Box(A) = (value = A)\ncopy = (s : String) {\n\t[x = \"a\"] = [s]\n\tp = (Box(value = x), 0).0.value\n\tq : p = \"b\"\n\tq\n}\nanswer = () { copy(\"a\") }",
    );
    good(
        "apply = <A, B>(x : A, f : (A) -> B) { f(x) }\nf = () {\n\tapply(\"a\", (x) {\n\t\ty : x = \"b\"\n\t\ty\n\t})\n}",
    );
    bad(
        "Sink(A) = (put = (A) -> ())\nsink : Sink(\"GET\" | \"POST\") = Sink(put = (x : { \"GET\" | \"POST\" }) { () })\nbad = () { sink.put(\"DELETE\") }",
        code::TYPE_MISMATCH,
    );
}

#[test]
fn j1_j5_new_narrowed_binders_have_literal_types_original_subjects_do_not() {
    let source = "read = (s : String) {\n\ts |> (other : String - \"a\") { 0 } & (key) {\n\t\tsame : key = \"a\"\n\t\t1\n\t}\n}";
    good(source);
    let (g, _) = good(source);
    let c = query::check_for_queries(&g);
    let p = c.program.as_ref().unwrap();
    let q = query::Query::new(&g, p, c.types.as_ref());
    assert!(
        q.type_at(
            common::module(p, "app/main"),
            source.find("key = \"a\"").unwrap() as u32
        )
        .unwrap()
        .code
        .ends_with("\"a\"")
    );
    bad(
        "only = (x : \"a\") -> \"a\" { x }\nread = (s : String) {\n\ts |> (other : String - \"a\") { 0 } & (key) {\n\t\tv = only(key)\n\t\tsame : v = \"b\"\n\t\t1\n\t}\n}",
        code::TYPE_MISMATCH,
    );
    good(
        "read = (s : String) {\n\ts |> (other : String - \"a\") { 0 } & (key) {\n\t\tsame : s = \"b\"\n\t\t1\n\t}\n}",
    );
}

#[test]
fn j4_literal_fixation_orders_completion_and_rejects_later_widening() {
    let source = "Cell(A) = (get = () -> A, set = (A) -> ())\nmake = <A>(x : A) { Cell(get = () { x }, set = (y : A) { () }) }\nr=make(1)\nRead=r\nlater=(){r.set(2)}";
    bad(source, code::TYPE_MISMATCH);
    good(&source.replace("r=make(1)", "r : Cell(Int)=make(1)"));
    // An annotation demand must survive completion even for a known literal.
    good("id=(x){x}\nv=id(1)\nx : v=1");
    bad("id=(x){x}\nv=id(1)\nx : v=2", code::TYPE_MISMATCH);
    let source = "Box(A) = (A)\nid=(x){x}\nx : Both=(1,Box(2))\nBoth={(First,Second)}\nSecond=b\nb=id(Box(2))\nFirst=a\na=id(1)";
    let (g, c) = good(source);
    assert_eq!(alias(&c, "Both"), "(1, Box(2))");
    let (p, ds) = ilang_check::resolve_program(&g);
    assert!(!ds.iter().any(Diagnostic::is_error));
    let mut p = p.unwrap();
    let (normal, ds) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    order::reverse_type_ties(&mut p);
    let (reverse, rs) = types::check_keeping_locals_with_errors(&p, &g.sources, true);
    assert!(ds.is_empty() && rs.is_empty());
    assert_eq!(normal.alias_types, reverse.alias_types);
    assert_eq!(normal.schemes, reverse.schemes);
}

#[test]
fn j5_completed_literal_aliases_produce_exact_runtime_tests() {
    let source = "source : { \"GET\"|\"POST\" }=\"GET\"\nMethods=source\nf=(x : { Int|String }){ x |> (m : Methods) { 1 } & (_) { 0 } }";
    let (_, c) = good(source);
    let p = c.program.as_ref().unwrap();
    let module = common::module(p, "app/main");
    let t = c.types.as_ref().unwrap();
    let tests = t
        .type_tests
        .iter()
        .find(|((m, _), _)| *m == module)
        .unwrap()
        .1;
    assert_eq!(tests.len(), 1);
    assert_eq!(
        tests[0].head,
        types::Head::Named(TypeRef::Builtin(BuiltinType::String))
    );
    assert_eq!(
        tests[0].values,
        types::TestValues::Only(vec![
            types::LitValue::Str("GET".into()),
            types::LitValue::Str("POST".into()),
        ])
    );
    bad(
        "source : { \"GET\"|\"POST\" }=\"GET\"\nMethods=source\nf=(x : Methods){ x |> (\"GET\" ? True()) { 1 } }",
        code::CASE_NOT_COVERED,
    );
}

#[test]
fn j6_early_context_provenance_wins_over_literal_boundary_checks() {
    bad(
        "v=1\nA=v\n@external(\"env\",\"f\")\nf : ()->A",
        code::VALUE_TYPE_PLACE,
    );
    bad("v = 1\nA = v\nT = (A)", code::VALUE_TYPE_PLACE);
    bad(
        "v=1\nA=v\nf : () <- (A) -> () = () { () }",
        code::VALUE_TYPE_PLACE,
    );
    // A scheme that already needs an environment can still be read normally.
    good("Env = (value = Int)\nf = () <- (e : Env) { e }\ng : f = () <- (e : Env) { e }");
}

#[test]
fn j7_invariant_scheme_reads_keep_fresh_instances_and_weak_sharing() {
    good(
        "Cell(A) = (run = (A) -> A)\nmake = () { Cell(run = (x) { x }) }\nf : make = () { Cell(run = (x : Int) { x }) }\ng : make = () { Cell(run = (x : String) { x }) }\na : Cell(Int)=make()\nb : Cell(String)=make()",
    );
    bad(
        "Cell(A) = (run = (A) -> A)\nmake = () { Cell(run = (x) { x }) }\nSame = make",
        code::VALUE_TYPE_OPEN,
    );
    bad(
        "Cell(A) = (run = (A) -> A)\nwrong=(c : Cell(Int))->Cell(Never){c}",
        code::TYPE_MISMATCH,
    );
}

#[test]
fn joint_queries_keep_full_literal_aliases_and_name_targets() {
    let source = "Box(A) = (A)\nv = Box(\"GET\")\nmethod = {\n\tBox(m) = v\n\tm\n}\nMethod = method\nx : Method = \"GET\"";
    let (g, c) = good(source);
    let p = c.program.as_ref().unwrap();
    let m = common::module(p, "app/main");
    let q = query::Query::new(&g, p, c.types.as_ref());
    let pos = source.find("Method = method").unwrap() as u32;
    assert!(q.type_at(m, pos).unwrap().code.contains("\"GET\""));
    let pos = source.find("x : Method").unwrap() as u32 + "x : ".len() as u32;
    assert_eq!(
        q.definition_at(m, pos).unwrap().span.start as usize,
        source.find("Method = method").unwrap()
    );
}

#[test]
fn closed_substitution_survives_cached_literal_algebra() {
    // Completed reads are substituted before exact normalization.
    let source = "id=(x){x}\nn=id(1)\nDifference(A)=A-n\nIntersection(A)=A&n\nf=(x : Difference(1|2)){x}\ng=(x : Intersection(1|2)){x}\na=f(2)\nb=g(1)";
    good(source);
    bad(&source.replace("a=f(2)", "a=f(1)"), code::TYPE_MISMATCH);
    bad(&source.replace("b=g(1)", "b=g(2)"), code::TYPE_MISMATCH);
}
