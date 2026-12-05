//! Keep compiler-owned host capabilities in compiler-managed instances.

use crate::hir::*;
use crate::{code, order};
use ilang_package::{Diagnostic, ModuleKind, PackageGraph, PackageId};
use std::collections::BTreeSet;

/// Whether a compiler-owned operation is reached from `initial`: an
/// `i:compiler/` declaration, or a binding of `i/syntax`.
fn reaches_compiler(program: &Program, initial: impl IntoIterator<Item = DefId>) -> bool {
    let syntax = |id: DefId| {
        matches!(program.def(id).kind, DefKind::Binding { .. })
            && program.module(id.module).path == "i/syntax"
    };
    reachable(program, initial, syntax)
        .into_iter()
        .any(|id| match &program.def(id).kind {
            DefKind::External { module, .. } | DefKind::Runtime { module, .. } => {
                module.starts_with("i:compiler/")
            }
            DefKind::Binding { .. } => syntax(id),
            DefKind::ServiceAccessor { .. } => false,
        })
}

/// The packages of an ordinary build: the library and those reached from
/// the root by dependency.
fn build_packages(graph: &PackageGraph, root: PackageId) -> BTreeSet<PackageId> {
    let mut packages = reach([root], |p| {
        graph.packages[p]
            .dependencies
            .iter()
            .filter_map(|(_, id)| *id)
            .collect::<Vec<_>>()
    });
    packages.insert(graph.library);
    packages
}

pub fn check(program: &Program, graph: &PackageGraph, diags: &mut Vec<Diagnostic>) {
    // A test instance is supplied with the syntax service; it does not
    // execute the normal entry or host exports.
    if graph.test_run {
        return;
    }
    let Some(root) = program.root else {
        return;
    };
    let mut roots = program.host_exports.clone();
    for m in &program.modules {
        if m.package == root {
            roots.extend(
                m.bindings
                    .iter()
                    .filter(|b| b.main)
                    .flat_map(|b| b.defs.iter().copied()),
            );
        }
    }
    if roots.is_empty() {
        return;
    }
    for &d in &roots {
        if reaches_compiler(program, [d]) {
            let m = program.module(d.module);
            diags.push(Diagnostic::error(
                code::COMPILER_CAPABILITY,
                Some(m.source),
                program.def(d).span,
                "an ordinary entry cannot reach a compiler-owned operation",
            ));
        }
    }
    let packages = build_packages(graph, root);
    for m in &program.modules {
        if !packages.contains(&m.package) || m.kind == ModuleKind::Test {
            continue;
        }
        for b in &m.bindings {
            let refs = order::references(&b.binding.pattern, &b.binding.value)
                .into_iter()
                .filter_map(|(d, inside)| (!b.binding.direct || !inside).then_some(d));
            if reaches_compiler(program, refs) {
                diags.push(Diagnostic::error(
                    code::COMPILER_CAPABILITY,
                    Some(m.source),
                    b.binding.span,
                    "an ordinary entry's initialization cannot reach a compiler-owned operation",
                ));
            }
        }
    }
}

/// Apply the compiler capability boundary to consumer-selected roots.
pub fn check_selected(
    program: &Program,
    graph: &PackageGraph,
    roots: &[DefId],
    diags: &mut Vec<Diagnostic>,
) {
    if graph.test_run {
        return;
    }
    for &d in roots {
        if reaches_compiler(program, [d]) {
            let module = program.module(d.module);
            diags.push(Diagnostic::error(
                code::COMPILER_CAPABILITY,
                Some(module.source),
                program.def(d).span,
                "an ordinary entry cannot reach a compiler-owned operation",
            ));
        }
    }
    let Some(root) = program.root else { return };
    let packages = build_packages(graph, root);
    for module in &program.modules {
        if !packages.contains(&module.package) || module.kind == ModuleKind::Test {
            continue;
        }
        for binding in &module.bindings {
            let refs = order::references(&binding.binding.pattern, &binding.binding.value)
                .into_iter()
                .filter_map(|(id, inside)| (!binding.binding.direct || !inside).then_some(id));
            if reaches_compiler(program, refs) {
                diags.push(Diagnostic::error(
                    code::COMPILER_CAPABILITY,
                    Some(module.source),
                    binding.binding.span,
                    "an ordinary entry's initialization cannot reach a compiler-owned operation",
                ));
            }
        }
    }
}
