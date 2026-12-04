//! An annotation that writes a chain as the intersection of its branch types
//! is not the type of the chain; the error says which type to write.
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

#[test]
fn chain_written_as_an_intersection_gets_the_function_type() {
    let errors = errors(
        "Up = ()\n\
         Down = ()\n\
         k : ((Up) -> 1) & ((Down) -> \"a\") = (Up()) { 1 } & (Down()) { \"a\" }\n\
         main = () { () }\n",
    );
    assert_eq!(errors.len(), 1, "{errors:?}");
    assert!(errors[0].starts_with("E0501: "), "{errors:?}");
    assert!(
        errors[0].ends_with(
            "An intersection of function types is not the type of a chain; write one function type: `(Up | Down) -> { 1 | \"a\" }`"
        ),
        "{errors:?}"
    );
}

#[test]
fn the_written_function_type_is_accepted() {
    let errors = errors(
        "Up = ()\n\
         Down = ()\n\
         k : (Up | Down) -> { 1 | \"a\" } = (Up()) { 1 } & (Down()) { \"a\" }\n\
         main = () { () }\n",
    );
    assert!(errors.is_empty(), "{errors:?}");
}

#[test]
fn braces_group_the_function_types_too() {
    let errors = errors(
        "Up = ()\n\
         Down = ()\n\
         k : { (Up) -> 1 } & { (Down) -> \"a\" } = (Up()) { 1 } & (Down()) { \"a\" }\n\
         main = () { () }\n",
    );
    assert_eq!(errors.len(), 1, "{errors:?}");
    assert!(
        errors[0].ends_with("write one function type: `(Up | Down) -> { 1 | \"a\" }`"),
        "{errors:?}"
    );
}
