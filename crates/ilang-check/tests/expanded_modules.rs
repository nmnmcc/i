//! Expanded modules must enter the same resolver and checker as parsed source.
mod common;

// Parsed.ast holds the source tree (source nodes retain their identities).
use common::tree::source as tree;

#[test]
fn checks_transformed_modules_without_reparsing_the_source() {
    let (graph, _, _) = common::check_files(&[("src/main.i", "(value)\nvalue = 1\n")]);
    let (mut parsed, errors) = ilang_check::parse(&graph);
    assert!(errors.is_empty());
    let module = parsed.iter_mut().find(|m| m.path == "app/main").unwrap();
    tree::value(&mut module.ast, 0).kind = tree::string("changed");
    let checked = ilang_check::check_parsed(&graph, &parsed);
    assert!(
        !checked.diags.iter().any(|d| d.is_error()),
        "{:?}",
        checked.diags
    );
    let (program, types) = checked.outcome.into_typed().unwrap();
    let lines = types.lines(&program, common::module(&program, "app/main"));
    assert!(
        lines.iter().any(|line| line.contains("\"changed\"")),
        "{lines:?}"
    );
    let original = ilang_check::check(&graph);
    let (original_program, original_types) = original.outcome.into_typed().unwrap();
    let original_lines =
        original_types.lines(&original_program, common::module(&program, "app/main"));
    assert!(
        !original_lines
            .iter()
            .any(|line| line.contains("\"changed\""))
    );
}
