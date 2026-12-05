//! A value is checked against a polymorphic type written as its
//! annotation with the type parameters of that type as rigid types.
#[path = "common/mod.rs"]
mod common;

fn errors(source: &str) -> Vec<String> {
    let (_graph, _program, diags) = common::check_files(&[("src/main.i", source)]);
    diags
        .iter()
        .filter(|d| d.is_error())
        .map(|d| format!("{}: {}", d.code, d.message))
        .collect()
}

fn accepted(source: &str) {
    let errors = errors(source);
    assert!(errors.is_empty(), "{errors:?}");
}

fn rejected(source: &str, code: &str) {
    let errors = errors(source);
    assert!(
        errors.iter().any(|e| e.starts_with(code)),
        "{code} expected: {errors:?}"
    );
}

#[test]
fn a_value_of_another_type_is_rejected() {
    rejected("f : <A>(A) -> A = (x) { 1 }\nmain = () { () }\n", "E0501");
}

#[test]
fn the_identity_is_accepted_and_general() {
    accepted(
        "f : <A>(A) -> A = (x) { x }\n\
         main = () {\n\
         \tn : Int = f(1)\n\
         \ts : String = f(\"s\")\n\
         \t()\n\
         }\n",
    );
}

#[test]
fn a_type_parameter_used_in_the_body_is_rigid() {
    rejected(
        "f : <A>(A) -> A = (x) {\n\
         \ty : A = 1\n\
         \tx\n\
         }\n\
         main = () { () }\n",
        "E0501",
    );
}

#[test]
fn a_function_expression_parameter_stays_flexible() {
    accepted(
        "f = <A>(x : A) -> A { 1 }\n\
         main = () {\n\
         \tn = f(\"s\")\n\
         \t()\n\
         }\n",
    );
}

#[test]
fn a_local_annotation_is_rigid_too() {
    rejected(
        "main = () {\n\
         \tf : <A>(A) -> A = (x) { 1 }\n\
         \t()\n\
         }\n",
        "E0501",
    );
}

#[test]
fn a_recursive_use_has_the_rigid_type() {
    accepted(
        "len : <A>(List(A)) -> Int = (xs) { xs |> ([]) { 0 } & ([_, ..rest]) { 1 + len(rest) } }\n\
         main = () { () }\n",
    );
}

#[test]
fn the_annotation_parameter_is_rigid_in_the_function_expression_too() {
    rejected(
        "f : <A>(A) -> A = <A>(x : A) -> A { 1 }\nmain = () { () }\n",
        "E0501",
    );
}

#[test]
fn functions_of_the_parameter_are_accepted() {
    accepted(
        "twice : <A>((A) -> A, A) -> A = (f, x) { f(f(x)) }\n\
         apply : <A, B>(A, (A) -> B) -> B = (x, g) { g(x) }\n\
         main = () {\n\
         \tn : Int = twice((k) { k + 1 }, 1)\n\
         \ts : String = apply(1, (k) { \"s\" })\n\
         \t()\n\
         }\n",
    );
}

#[test]
fn a_value_that_may_be_another_type_is_rejected() {
    rejected(
        "pick : <A>(A, Int) -> A = (x, n) { n |> (0) { x } & (_) { 0 } }\nmain = () { () }\n",
        "E0501",
    );
}

#[test]
fn a_type_parameter_in_a_written_need_is_rigid() {
    rejected(
        "S(A) = (f = (A) -> Int)\n\
         g : <A, B>(A) <- (S(B)) -> Int = (x) <- (s : S(B)) { s.f(x) }\n\
         main = () { () }\n",
        "E0501",
    );
    rejected(
        "S(A) = (f = (A) -> Int)\n\
         use = <A>(x : A) <- (s : S(A)) { s.f(x) }\n\
         wrap = <A>(x : A) {\n\
         \tlocal = () { use(x) }\n\
         \tlocal()\n\
         }\n\
         diff : <A, B>(A) <- (S(B)) -> Int = wrap\n\
         main = () { () }\n",
        "E0515",
    );
    accepted(
        "S(A) = (f = (A) -> Int)\n\
         use = <A>(x : A) <- (s : S(A)) { s.f(x) }\n\
         same : <A>(A) <- (S(A)) -> Int = use\n\
         main = () { () }\n",
    );
}

#[test]
fn a_row_parameter_is_rigid() {
    // The body needs `N`, and the written type has no need.
    rejected(
        "f : <N>(() <- N -> Int) -> Int = (g) { g() }\nmain = () { () }\n",
        "E0501",
    );
    // `N` is a row of `S`, so in `S(N)` it is a row too; `f()` needs `N`,
    // which the written need does not have.
    let errors = errors(
        "S(N) = (() <- N -> Int)\n\
         bad : <N>() <- (Fail(Never), S(N)) -> Int = () <- (s : S(N)) -> Int {\n\
         \tS(f) = s\n\
         \tf()\n\
         }\n\
         main = () { () }\n",
    );
    assert!(
        errors
            .iter()
            .any(|e| e.starts_with("E0501: `N` is not a subtype")),
        "{errors:?}"
    );
    accepted(
        "run : <N>(() <- N -> Int) <- N -> Int = (g) { g() }\n\
         main = () { () }\n",
    );
}

#[test]
fn a_rigid_type_may_not_go_to_a_value_from_outside() {
    let errors = errors(
        "outer = (y) {\n\
         \tf : <A>(A) -> A = (x) { y }\n\
         \tf(1)\n\
         }\n\
         main = () {\n\
         \tn : Int = outer(2)\n\
         \t()\n\
         }\n",
    );
    // The value from outside is the one error: the call `outer(2)` is not
    // a second one.
    assert_eq!(errors.len(), 1, "{errors:?}");
    assert!(
        errors[0]
            .starts_with("E0501: the type parameter `A` of the written type stands for every type"),
        "{errors:?}"
    );
}

#[test]
fn a_type_parameter_in_a_service_of_the_need_is_general_after_the_check() {
    accepted(
        "T(A, N) = (g = (A) <- N -> A, m = (N) -> ())\n\
         uset : <A, N>(A) <- (Fail(Never), T(A, N), ..N) -> A = (x : A) <- (\n\
         \tt : T(A, N),\n\
         \tfail : Fail(Never),\n\
         ) -> A {\n\
         \tT(g = g, ..) = t\n\
         \tg(x)\n\
         }\n\
         pong = () { uset(1) }\n\
         main = () { () }\n",
    );
}
