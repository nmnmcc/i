//! External dependencies of a compile-time macro program.
use crate::hir::{DefId, DefKind, ModuleId, Program, reachable};
use crate::order;
use ilang_package::PackageGraph;

/// External declarations from outside `i` reachable from the macro entries or
/// from non-direct initializers in the compiled macro modules. `modules`
/// is the compiler-selected import closure for this macro program.
pub fn foreign_externals(
    program: &Program,
    graph: &PackageGraph,
    modules: &[ModuleId],
    entries: &[DefId],
) -> Vec<DefId> {
    let mut roots = entries.to_vec();
    for &module in modules {
        for binding in &program.module(module).bindings {
            if !binding.binding.direct {
                roots.extend(
                    order::references(&binding.binding.pattern, &binding.binding.value)
                        .into_iter()
                        .map(|(id, _)| id),
                );
            }
        }
    }
    reachable(program, roots, |_| false)
        .into_iter()
        .filter(|&id| match program.def(id).kind {
            DefKind::External { .. } | DefKind::Runtime { .. } => {
                !graph.is_language(program.module(id.module).package)
            }
            DefKind::Binding { .. } | DefKind::ServiceAccessor { .. } => false,
        })
        .collect()
}
