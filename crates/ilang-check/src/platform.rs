//! Entries and the platform. At an entry (the program
//! entry, a test, a host export) the target platform gives its own
//! services: the host services of the target's table, `Assert`, `Fail`,
//! `Root`, `Owner`, `Await`, `Runner` and `Scheduler`. Every other service is
//! given by i code in the entry. The one check: the need of an entry has only
//! services of the platform of the target.

use crate::hir::{self, DefId, DefKind, ModuleId, Program, TypeId, TypeRef};
use crate::types::Typed;
use ilang_package::{Diagnostic, ModuleKind};
use ilang_syntax::span::Span;
use std::collections::{BTreeMap, BTreeSet, HashMap};

/// "`T` is not provided by the target `t`".
pub const NOT_PROVIDED: &str = "E0523";

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Target {
    Js,
    Nodejs,
    Native,
    Wasi,
    Host,
}

impl Target {
    pub fn name(self) -> &'static str {
        match self {
            Target::Js => "js",
            Target::Nodejs => "nodejs",
            Target::Native => "native",
            Target::Wasi => "wasi",
            Target::Host => "host",
        }
    }
}

use Target::*;

/// The host services of the library and the targets whose platform gives
/// them. A host service declared outside this table (a program's own host
/// service, given by the embedding host) is given on every target.
pub const HOST_SERVICES: &[(&str, &str, &[Target])] = &[
    ("i/io", "Io", &[Native, Nodejs, Js, Wasi]),
    ("i/clock", "Clock", &[Native, Nodejs, Js, Wasi]),
    ("i/stdio", "Stdio", &[Native, Nodejs, Js, Wasi]),
    ("i/fs", "Fs", &[Native, Nodejs, Wasi]),
    ("i/net", "Net", &[Native, Nodejs]),
    ("i/tls", "Tls", &[Native, Nodejs]),
    ("i/process", "Arguments", &[Native, Nodejs, Wasi]),
    ("i/process", "Environment", &[Native, Nodejs, Wasi]),
    ("i/process", "WorkingDirectory", &[Native, Nodejs]),
    ("i/process", "Entropy", &[Native, Nodejs, Js, Wasi]),
    ("i/process", "Process", &[Native, Nodejs]),
    ("i/fetch", "Fetch", &[Nodejs, Js]),
];

/// What the entry stub of one entry gives.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Stub {
    pub entry: DefId,
    pub target: Target,
    /// The host services that the entry needs.
    pub hosts: Vec<TypeId>,
    pub root: bool,
    pub owner: bool,
    pub await_: bool,
    /// `Runner` or `Scheduler`: the entry runs inside `task.run`.
    pub tasks: bool,
    /// The entry waits for the host: it needs a request-mode host service, or
    /// tasks (and the target is not WASI).
    pub is_async: bool,
}

impl Stub {
    /// Whether the stub opens the request root (`Root`, `Owner`, `Await`, tasks).
    pub fn requests(&self) -> bool {
        self.root || self.owner || self.await_ || self.tasks
    }
}

/// WASI emits one command; test bodies are checked, but are not entries on
/// that target.
pub fn entry_is_eligible(p: &Program, entry: DefId, target: Target) -> bool {
    target != Wasi || p.module(entry.module).kind != ModuleKind::Test
}

fn find(p: &Program, module: &str, name: &str) -> Option<TypeId> {
    p.types
        .iter()
        .position(|t| t.name == name && p.module(t.module).path == module)
        .map(|i| TypeId(i as u32))
}

/// The stub of `entry` for `target`, or the error for each service of its
/// need that the platform does not give.
#[allow(
    clippy::expect_used,
    reason = "not yet total: the match guard has seen that the type has a host"
)]
pub fn stub(p: &Program, t: &Typed, entry: DefId, target: Target) -> Result<Stub, Vec<Diagnostic>> {
    stub_in(p, t, &Reach::new(p, t), entry, target)
}

#[allow(
    clippy::expect_used,
    reason = "not yet total: the match guard has seen that the type has a host"
)]
fn stub_in(
    p: &Program,
    t: &Typed,
    reach: &Reach,
    entry: DefId,
    target: Target,
) -> Result<Stub, Vec<Diagnostic>> {
    let needs = t.entry_services.get(&entry).cloned().unwrap_or_default();
    let mut stub = Stub {
        entry,
        target,
        hosts: Vec::new(),
        root: false,
        owner: false,
        await_: false,
        tasks: false,
        is_async: false,
    };
    let mut errors = Vec::new();
    for id in &needs {
        let ty = p.ty(*id);
        let module = p.module(ty.module);
        let path = module.path.as_str();
        match (path, ty.name.as_str()) {
            (_, "Assert" | "Fail") if module.kind == ModuleKind::Prelude => {}
            ("i/request", "Root") => stub.root = true,
            ("i/request", "Owner") => stub.owner = true,
            ("i/request", "Await") => stub.await_ = true,
            ("i/task", "Runner" | "Scheduler") => stub.tasks = true,
            _ if ty.host.is_some() => {
                let given = HOST_SERVICES
                    .iter()
                    .find(|(m, n, _)| *m == path && *n == ty.name)
                    .is_none_or(|(_, _, targets)| targets.contains(&target));
                if given {
                    stub.hosts.push(*id);
                    let host = ty.host.as_ref().expect("host");
                    stub.is_async |= host.is_request || host.is_async;
                } else {
                    errors.push(not_provided(
                        p,
                        entry,
                        &format!("{path}.{}", ty.name),
                        target,
                    ));
                }
            }
            _ => errors.push(not_provided(
                p,
                entry,
                &format!("{path}.{}", ty.name),
                target,
            )),
        }
    }
    // The implicit services are ambient, so a need does not show them: an
    // entry that reaches a function that needs `Runner` or `Scheduler` runs
    // in `task.run`, as an entry that names them does.
    let (later, tasks) = reach.from(entry);
    stub.tasks |= tasks;
    stub.is_async = later || target != Wasi && (stub.is_async || stub.tasks);
    // Every start of a host service that answers later is made under the
    // ambient `Owner`. The implicit services are ambient, so a need does not
    // show them (a closure passed through a library function drops them):
    // an entry that waits for the host always opens the request root.
    if stub.is_async {
        stub.root = true;
        stub.owner = true;
        stub.await_ = true;
    }
    if errors.is_empty() {
        Ok(stub)
    } else {
        Err(errors)
    }
}

/// The stubs of every eligible entry.
pub fn stubs(
    p: &Program,
    t: &Typed,
    target: Target,
) -> BTreeMap<DefId, Result<Stub, Vec<Diagnostic>>> {
    let reach = Reach::new(p, t);
    t.entry_services
        .keys()
        .filter(|&&e| entry_is_eligible(p, e, target))
        .map(|&e| (e, stub_in(p, t, &reach, e, target)))
        .collect()
}

/// What the top-level definitions reach through HIR references, also
/// through function bodies: the definitions that start a host service that
/// answers later, and those with a function that needs `Runner` or
/// `Scheduler`.
struct Reach {
    later: BTreeSet<DefId>,
    tasks: BTreeSet<DefId>,
    edges: HashMap<DefId, BTreeSet<DefId>>,
}

impl Reach {
    fn new(p: &Program, t: &Typed) -> Self {
        let mut later = BTreeSet::new();
        for (mi, m) in p.modules.iter().enumerate() {
            for (di, d) in m.defs.iter().enumerate() {
                let id = DefId {
                    module: ModuleId(mi as u32),
                    index: di as u32,
                };
                let is_later = match &d.kind {
                    DefKind::ServiceAccessor { ty } => p
                        .ty(*ty)
                        .import
                        .as_ref()
                        .is_some_and(|i| i.mode == hir::ImportMode::Later),
                    DefKind::External { .. } => p
                        .import_modes
                        .get(&id)
                        .is_some_and(|m| *m == hir::ImportMode::Later),
                    _ => false,
                };
                if is_later {
                    later.insert(id);
                }
            }
        }
        let [_, _, _, runner, scheduler] = request_types(p);
        let tasks_types: Vec<TypeRef> = [runner, scheduler]
            .into_iter()
            .flatten()
            .map(TypeRef::Custom)
            .collect();
        let mut edges: HashMap<DefId, BTreeSet<DefId>> = HashMap::new();
        let mut tasks = BTreeSet::new();
        for (mi, m) in p.modules.iter().enumerate() {
            let module = ModuleId(mi as u32);
            for b in &m.bindings {
                let mut set = Refs::default();
                refs(&b.binding.value, &mut set);
                let needs_tasks = set.envs.iter().any(|span| {
                    t.services
                        .get(&(module, *span))
                        .is_some_and(|t| tasks_types.contains(t))
                });
                for d in b.defs.iter().copied() {
                    edges.entry(d).or_default().extend(set.defs.iter().copied());
                    if needs_tasks {
                        tasks.insert(d);
                    }
                }
            }
        }
        Reach {
            later,
            tasks,
            edges,
        }
    }

    /// Whether `entry` reaches a later host service, and whether it
    /// reaches a function that needs `Runner` or `Scheduler`.
    fn from(&self, entry: DefId) -> (bool, bool) {
        let mut seen = BTreeSet::from([entry]);
        let mut queue = vec![entry];
        let (mut later, mut tasks) = (false, false);
        while let Some(d) = queue.pop() {
            later |= self.later.contains(&d);
            tasks |= self.tasks.contains(&d);
            if later && tasks {
                break;
            }
            for &n in self.edges.get(&d).into_iter().flatten() {
                if seen.insert(n) {
                    queue.push(n);
                }
            }
        }
        (later, tasks)
    }
}

/// What a top-level value refers to: the definitions it names, and the
/// spans of the names of the environment parameters of its functions.
#[derive(Default)]
struct Refs {
    defs: BTreeSet<DefId>,
    envs: Vec<Span>,
}

fn refs_block(b: &hir::Block, out: &mut Refs) {
    for s in &b.stmts {
        match s {
            hir::Stmt::Bind(b) => refs(&b.value, out),
            hir::Stmt::Env { value, .. } | hir::Stmt::Expr(value) => refs(value, out),
        }
    }
}

fn refs(e: &hir::Expr, out: &mut Refs) {
    match &e.kind {
        hir::ExprKind::Name(hir::ValueRef::Def(d)) => {
            out.defs.insert(*d);
        }
        hir::ExprKind::Tuple(ts) | hir::ExprKind::List { items: ts, .. } => {
            ts.iter().for_each(|t| refs(t, out))
        }
        hir::ExprKind::Record { base, fields } => {
            base.iter().for_each(|b| refs(b, out));
            fields.iter().for_each(|(_, v)| refs(v, out));
        }
        hir::ExprKind::BitArray(segs) => segs.iter().for_each(|s| refs(&s.value, out)),
        hir::ExprKind::Block(b) => refs_block(b, out),
        hir::ExprKind::Fn(f) => {
            for p in &f.params {
                if let hir::Param::Env { name, .. } = p {
                    out.envs.push(name.span);
                }
            }
            refs_block(&f.body, out)
        }
        hir::ExprKind::Multi(gs) => gs.iter().for_each(|g| refs(&g.value, out)),
        hir::ExprKind::Case { subject, clauses } => {
            refs(subject, out);
            for c in clauses {
                c.guard.iter().for_each(|g| refs(g, out));
                refs(&c.body, out);
            }
        }
        hir::ExprKind::Call { callee, args } => {
            refs(callee, out);
            args.iter().for_each(|a| refs(&a.value, out));
        }
        hir::ExprKind::Field { target, .. } | hir::ExprKind::TupleIndex { target, .. } => {
            refs(target, out)
        }
        hir::ExprKind::RecordUpdate { base, fields, .. } => {
            refs(base, out);
            fields.iter().for_each(|(_, v)| refs(v, out));
        }
        hir::ExprKind::Unary { expr, .. } => refs(expr, out),
        hir::ExprKind::Binary { lhs, rhs, .. } => {
            refs(lhs, out);
            refs(rhs, out);
        }
        _ => {}
    }
}

/// The type ids of the services that the stub provides by i code.
pub fn request_types(p: &Program) -> [Option<TypeId>; 5] {
    [
        find(p, "i/request", "Root"),
        find(p, "i/request", "Owner"),
        find(p, "i/request", "Await"),
        find(p, "i/task", "Runner"),
        find(p, "i/task", "Scheduler"),
    ]
}

fn not_provided(p: &Program, entry: DefId, service: &str, target: Target) -> Diagnostic {
    Diagnostic::error(
        NOT_PROVIDED,
        Some(p.module(entry.module).source),
        p.def(entry).span,
        format!(
            "`{service}` is not provided by the target `{}`: the entry `{}.{}` needs it, so give it in the entry with i code",
            target.name(),
            p.module(entry.module).path,
            p.def(entry).name
        ),
    )
}
