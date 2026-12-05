//! Deterministic dependency order for expansion of parsed modules.
use ilang_check::Parsed;
use ilang_package::{PackageGraph, SourceId};
use std::collections::VecDeque;

/// Dependencies precede importers. Parsing reports an import circle, and
/// nothing is expanded then; `ImportCycle` is for a module set that did not
/// come from parsing.
pub fn order(graph: &PackageGraph, parsed: &[Parsed]) -> Result<Vec<SourceId>, ImportCycle> {
    let mut outgoing = vec![Vec::new(); parsed.len()];
    let mut remaining = vec![0usize; parsed.len()];
    for (index, imports) in ilang_check::import_edges(graph, parsed)
        .into_iter()
        .enumerate()
    {
        for (dependency, _) in imports {
            if !outgoing[dependency].contains(&index) {
                outgoing[dependency].push(index);
                remaining[index] += 1;
            }
        }
    }
    let mut ready = remaining
        .iter()
        .enumerate()
        .filter_map(|(i, count)| (*count == 0).then_some(i))
        .collect::<VecDeque<_>>();
    let mut result = Vec::with_capacity(parsed.len());
    while let Some(index) = ready.pop_front() {
        result.push(parsed[index].source);
        for &dependent in &outgoing[index] {
            remaining[dependent] -= 1;
            if remaining[dependent] == 0 {
                ready.push_back(dependent);
            }
        }
    }
    if result.len() == parsed.len() {
        Ok(result)
    } else {
        Err(ImportCycle)
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ImportCycle;
