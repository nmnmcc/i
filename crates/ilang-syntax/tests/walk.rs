//! The walk to change (`walk::*`) and the walk to read (`walk::visit::*`)
//! are made from one source. They give the same nodes, in the same order,
//! for every module of the standard library.
use ilang_syntax::ast::{Block, Expr, Pattern, Type};
use ilang_syntax::span::Span;
use ilang_syntax::walk::{self, Visit, Visitor};

#[derive(Default, PartialEq, Debug)]
struct Seen(Vec<(char, Span, bool)>);

impl Visitor for Seen {
    fn expr(&mut self, e: &mut Expr, enter: bool) {
        self.0.push(('e', e.span.0, enter));
    }
    fn pattern(&mut self, p: &mut Pattern, enter: bool) {
        self.0.push(('p', p.span.0, enter));
    }
    fn ty(&mut self, t: &mut Type, enter: bool) {
        self.0.push(('t', t.span.0, enter));
    }
    fn block(&mut self, b: &mut Block, enter: bool) {
        self.0.push(('b', b.span.0, enter));
    }
}

impl Visit for Seen {
    fn expr(&mut self, e: &Expr, enter: bool) {
        self.0.push(('e', e.span.0, enter));
    }
    fn pattern(&mut self, p: &Pattern, enter: bool) {
        self.0.push(('p', p.span.0, enter));
    }
    fn ty(&mut self, t: &Type, enter: bool) {
        self.0.push(('t', t.span.0, enter));
    }
    fn block(&mut self, b: &Block, enter: bool) {
        self.0.push(('b', b.span.0, enter));
    }
}

#[test]
fn the_walk_to_read_gives_what_the_walk_to_change_gives() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../stdlib/src");
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|f| f.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "i"))
        .collect();
    files.sort();
    assert!(!files.is_empty());
    for file in files {
        let source = std::fs::read_to_string(&file).unwrap();
        let (module, _) = ilang_syntax::parse_module(&source);
        let mut read = Seen::default();
        walk::visit::module(&module, &mut read);
        let mut changed = Seen::default();
        walk::module(&mut module.clone(), &mut changed);
        assert!(!read.0.is_empty(), "{}", file.display());
        assert_eq!(read, changed, "{}", file.display());
    }
}
