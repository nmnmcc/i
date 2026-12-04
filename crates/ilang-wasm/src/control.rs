//! Splitting the functions that may suspend, after lowering.
//!
//! Frames are captured lazily, and re-entered lazily: a resume rebuilds only
//! the innermost frame (see `ir.rs`): nothing is saved until
//! `suspend` throws `$capture`. This pass finds the functions that may
//! suspend with a fixpoint over the whole program, and turns each call in
//! them that may suspend into a [`Stmt::Suspendable`] with a [`Point`]:
//!
//! - the **live** locals after the call, from a backward liveness pass over
//!   the structured code, are what the frame record keeps;
//! - the environment locals that the rest of the function uses are not
//!   kept: the frame record keeps the values of their environment
//!   statements, and they are made again from the environment of the place
//!   of `resume`;
//! - the **segment** is the rest of the function after the call: the rest
//!   of its statement list, then a [`Stmt::Join`] to the [`Join`] of the
//!   `If` or `Block` around it, which is the rest of the function after that
//!   statement, made in the same way.
//!
//! Each piece of code is copied into at most one segment or join, so the
//! code grows linearly with the number of points:
//!
//! - in a segment or a join, a later `Suspendable` is followed by a
//!   `Continue` to its own segment, and a later `If` or `Block` that has a
//!   point is followed by a `Join` to its own join; nothing after them is
//!   copied;
//! - a `Break` to a block that is around the start of a segment or a join,
//!   and so not in it, is a `Join` to the join of that block: the code after
//!   it.
//!
//! A function may suspend also when it only makes a tail call to a closure
//! or to a function that may suspend: its caller's frame is on the stack
//! when it suspends. But tail calls leave no frame, so they are not split.
//! The function itself is not changed otherwise: the normal path runs the
//! rest of it in place.

use crate::ir::*;
use std::collections::{BTreeSet, HashMap};

/// Splits every function of the program that may suspend.
pub fn split(p: &mut Program) {
    let may = may_suspend(p);
    split_with_may(p, &may);
}

/// [`split`] with the `may_suspend` fixed point already computed. Both this
/// and [`may_suspend`] stay crate-internal: outside callers use [`split`],
/// which computes the vector itself, and tests must not widen the API.
#[allow(
    clippy::expect_used,
    clippy::unreachable,
    reason = "not yet total: a point is in its function"
)]
pub(crate) fn split_with_may(p: &mut Program, may: &[bool]) {
    for i in 0..p.funcs.len() {
        if !may[i] {
            continue;
        }
        let FuncKind::Code(f) = &mut p.funcs[i] else {
            continue;
        };
        let first = p.points.len() as PointId;
        let mut next = first;
        demote_suspending_tail_calls(&mut f.body, may, &mut f.locals, &mut f.budget_frame);
        mark(&mut f.body, may, &mut next);
        if next == first {
            continue;
        }
        let f = &*f;
        let mut defs = HashMap::new();
        env_defs(&f.body, &mut defs);
        let mut found = Found {
            first_join: p.joins.len() as JoinId,
            ..Found::default()
        };
        find(&f.body, &mut Vec::new(), &mut found);
        let mut live = Liveness {
            join_of: &found.join_of,
            points: HashMap::new(),
            joins: HashMap::new(),
        };
        live.stmts(&f.body, BTreeSet::new(), &mut HashMap::new());
        let cutter = Cutter {
            join_of: &found.join_of,
            label_join: &found.label_join,
        };
        for point in first..next {
            let path = &found.points[&point];
            let (list, at) = *path.last().expect("a point is in its function");
            let Stmt::Suspendable { dst, value, .. } = &list[at] else {
                unreachable!()
            };
            let env = match value {
                Value::Call { env, .. } | Value::OpEnv(_, _, env) | Value::Light { env, .. } => {
                    *env
                }
                _ => Env::Param,
            };
            let after = &live.points[&point];
            // Every environment that is used, and the ones it is made from.
            let mut needed: BTreeSet<Local> = after
                .iter()
                .copied()
                .filter(|&l| f.locals[l as usize] == LocalType::Env)
                .collect();
            if let Env::Local(l) = env {
                needed.insert(l);
            }
            env_parents(&mut needed, &defs);
            let envs: Vec<EnvLink> = needed
                .iter()
                .map(|&l| {
                    let (from, service) = defs[&l];
                    EnvLink {
                        dst: l,
                        from,
                        service,
                    }
                })
                .collect();
            let params: Vec<Local> = after
                .iter()
                .copied()
                .filter(|&l| l != *dst && f.locals[l as usize] != LocalType::Env)
                .chain(needed.iter().copied())
                .collect();
            let point = Point {
                func: FuncId(i as u32),
                env,
                dst: *dst,
                params,
                envs,
                segment: cutter.segment(path),
                locals: Vec::new(),
            };
            // The frame record keeps the environment statements of the call.
            assert!(
                point.delta().is_some(),
                "the environment of a point is in its links"
            );
            p.points.push(point);
        }
        for (k, path) in found.joins.iter().enumerate() {
            let j = found.first_join + k as JoinId;
            let mut params = live.joins[&j].clone();
            // A later point saves every link of its environment, including
            // parents that the source no longer reads. Keep those parents
            // across joins too, so its frame can capture and rebuild them.
            env_parents(&mut params, &defs);
            p.joins.push(Join {
                func: FuncId(i as u32),
                params: params.into_iter().collect(),
                segment: cutter.segment(path),
                locals: Vec::new(),
            });
        }
        // The paths into the body are not used any more.
        let first_join = found.first_join as usize;
        drop(live);
        drop(found);
        // The locals that each segment and join declares: those it
        // mentions, and those that the later points and joins it goes on
        // with need.
        let needs = |p: &Program, s: &Stmt, set: &mut BTreeSet<Local>| match s {
            Stmt::Suspendable { point: q, .. } | Stmt::Continue(q) => {
                set.extend(p.points[*q as usize].params.iter().copied());
                set.insert(p.points[*q as usize].dst);
            }
            Stmt::Join(j) => set.extend(p.joins[*j as usize].params.iter().copied()),
            _ => {}
        };
        for point in first..next {
            let pt = &p.points[point as usize];
            let mut set: BTreeSet<Local> = pt.params.iter().copied().collect();
            set.insert(pt.dst);
            mentioned(&pt.segment, &mut set, &mut |s, set| needs(p, s, set));
            p.points[point as usize].locals = set.into_iter().collect();
        }
        for j in first_join..p.joins.len() {
            let join = &p.joins[j];
            let mut set: BTreeSet<Local> = join.params.iter().copied().collect();
            mentioned(&join.segment, &mut set, &mut |s, set| needs(p, s, set));
            p.joins[j].locals = set.into_iter().collect();
        }
    }
}

/// The locals that statements set or use, and those of the points they
/// have.
fn mentioned(
    stmts: &[Stmt],
    set: &mut BTreeSet<Local>,
    goes_on: &mut dyn FnMut(&Stmt, &mut BTreeSet<Local>),
) {
    for s in stmts {
        let mut uses = Vec::new();
        let mut add = |l| uses.push(l);
        match s {
            Stmt::Let { dst, value, .. } => {
                add(*dst);
                value_uses(value, &mut add);
            }
            Stmt::Suspendable { dst, value, .. } => {
                add(*dst);
                value_uses(value, &mut add);
                goes_on(s, set);
            }
            Stmt::Continue(_) | Stmt::Join(_) => goes_on(s, set),
            Stmt::LetNum { dst, value, .. } => {
                add(*dst);
                num_value_uses(value, &mut add);
            }
            Stmt::ReadUtf {
                codepoint,
                width,
                ok,
                bits,
                start,
                ..
            } => {
                add(*codepoint);
                add(*width);
                add(*ok);
                atom_uses(bits, &mut add);
                num_uses(start, &mut add);
            }
            Stmt::If { cond, .. } => cond_uses(cond, &mut add),
            Stmt::Block { .. } | Stmt::Break(_) | Stmt::Unreachable | Stmt::Logical(_) => {}
            Stmt::Return(a) | Stmt::SetGlobal(_, a) => atom_uses(a, &mut add),
            Stmt::TailCall {
                callee, args, env, ..
            } => call_uses(callee, args, *env, &mut add),
            Stmt::LetEnv {
                dst, env, value, ..
            } => {
                add(*dst);
                env_uses(*env, &mut add);
                atom_uses(value, &mut add);
            }
            Stmt::SetCapture { closure, value, .. } => {
                add(*closure);
                atom_uses(value, &mut add);
            }
        }
        s.bodies().for_each(|b| mentioned(b, set, goes_on));
        set.extend(uses);
    }
}

/// Whether each function may suspend: it calls a closure, an operation that
/// may suspend, or a function that may suspend. Tail calls count here: the
/// frame of the caller of such a function is on the stack when it suspends.
pub(crate) fn may_suspend(p: &Program) -> Vec<bool> {
    let mut may: Vec<bool> = p
        .funcs
        .iter()
        .map(|f| matches!(f, FuncKind::Runtime { op, .. } if op.suspends()))
        .collect();
    loop {
        let mut changed = false;
        for (i, f) in p.funcs.iter().enumerate() {
            if may[i] {
                continue;
            }
            if let FuncKind::Code(f) = f
                && any_suspends(&f.body, &may)
            {
                may[i] = true;
                changed = true;
            }
        }
        if !changed {
            return may;
        }
    }
}

fn suspends(v: &Value, may: &[bool]) -> bool {
    match v {
        Value::Call {
            callee: Callee::Value(_) | Callee::Shaped(..) | Callee::Lazy { .. },
            ..
        } => true,
        Value::Call {
            callee: Callee::Direct(f) | Callee::Known { func: f, .. },
            ..
        } => may[f.0 as usize],
        // A capture goes through a light boundary only from its body.
        Value::Light { func, .. } => may[func.0 as usize],
        Value::Op(op, _) | Value::OpEnv(op, _, _) => op.suspends(),
        _ => false,
    }
}

fn any_suspends(stmts: &[Stmt], may: &[bool]) -> bool {
    each_stmt(stmts).any(|s| match s {
        Stmt::Let { value, .. } => suspends(value, may),
        Stmt::TailCall {
            callee: Callee::Value(_) | Callee::Shaped(..) | Callee::Lazy { .. },
            ..
        } => true,
        Stmt::TailCall {
            callee: Callee::Direct(f) | Callee::Known { func: f, .. },
            ..
        } => may[f.0 as usize],
        Stmt::Suspendable { .. } => true,
        _ => false,
    })
}

/// A call in tail position that provides an environment to its callee,
/// where the callee may suspend, must not stay a tail call.
///
/// A tail call leaves no frame, so it is not a `Suspendable` point and has no
/// `Point` record. The provided environment is then not in any `Point` delta,
/// so a capture inside the callee carries no record for it; the next
/// trampoline rebuilds the re-entered frames from the resume caller's
/// environment, the provided services are missing, and a later nested call
/// reads a wrong value (`ref.cast` trap). Demoting the call to `Let` +
/// `Return` gives it a point, a delta, and a frame record.
///
/// A tail call without a provided environment has no delta to lose and stays
/// a tail call; this keeps the recursion in `tests/spec/9/environment.i` and
/// ordinary loops on the tail-call path.
///
/// Only a callee that is a function value (`Value`, `Shaped`, `Lazy`) is
/// demoted. A direct call stays a tail call, so a recursive loop keeps its
/// tail path and stack use; the environment of a direct tail call that
/// suspends remains a known gap (the `D16` case in `docs/performance.md`).
/// Do not widen the demotion: demoting every tail call turned the recursion
/// in the hot-loop probe from a tail loop into stack growth, about 70% slower
/// on a 200k-iteration loop with a provided service.
fn demote_suspending_tail_calls(
    stmts: &mut Vec<Stmt>,
    may: &[bool],
    locals: &mut Vec<LocalType>,
    budget_frame: &mut u32,
) {
    let mut i = 0;
    while i < stmts.len() {
        let demote = match &stmts[i] {
            Stmt::TailCall {
                callee,
                args,
                env,
                site,
            } if *env != Env::Param
                && matches!(
                    callee,
                    Callee::Value(_) | Callee::Shaped(..) | Callee::Lazy { .. }
                ) =>
            {
                let value = Value::Call {
                    callee: callee.clone(),
                    args: args.clone(),
                    env: *env,
                };
                suspends(&value, may).then_some((value, *site))
            }
            _ => None,
        };
        if let Some((value, site)) = demote {
            let dst = locals.len() as u32;
            locals.push(LocalType::Value);
            *budget_frame += 1;
            stmts[i] = Stmt::Let { dst, value, site };
            stmts.insert(i + 1, Stmt::Return(Atom::Local(dst)));
            i += 2;
            continue;
        }
        stmts[i]
            .bodies_mut()
            .for_each(|b| demote_suspending_tail_calls(b, may, locals, budget_frame));
        i += 1;
    }
}

/// Turns every call that may suspend into a `Suspendable` with the next
/// point id.
fn mark(stmts: &mut [Stmt], may: &[bool], next: &mut PointId) {
    for s in stmts {
        match s {
            Stmt::Let { dst, value, site } if suspends(value, may) => {
                *s = Stmt::Suspendable {
                    dst: *dst,
                    value: value.clone(),
                    site: *site,
                    point: *next,
                };
                *next += 1;
            }
            _ => s.bodies_mut().for_each(|b| mark(b, may, next)),
        }
    }
}

/// The environment statements of a function: each environment local is
/// made once.
fn env_defs(stmts: &[Stmt], out: &mut HashMap<Local, (Env, u32)>) {
    for s in each_stmt(stmts) {
        if let Stmt::LetEnv {
            dst, env, service, ..
        } = s
        {
            out.insert(*dst, (*env, *service));
        }
    }
}

/// Frame capture reads the ancestors of a live environment as well as the
/// environment itself. Those implicit reads must survive every segment join.
fn env_parents(live: &mut BTreeSet<Local>, defs: &HashMap<Local, (Env, u32)>) {
    let mut todo: Vec<Local> = live.iter().copied().collect();
    while let Some(l) = todo.pop() {
        if let Some(&(Env::Local(from), _)) = defs.get(&l)
            && live.insert(from)
        {
            todo.push(from);
        }
    }
}

type Path<'a> = Vec<(&'a [Stmt], usize)>;

/// Where the points and the joins of a function are.
#[derive(Default)]
struct Found<'a> {
    /// For each point, the statement lists from the body to it, with the
    /// index in each.
    points: HashMap<PointId, Path<'a>>,
    /// The id of the first join of the function.
    first_join: JoinId,
    /// For each join, in order, the path to its `If` or `Block`.
    joins: Vec<Path<'a>>,
    /// The join of each `If` and `Block` that has a point, by its address.
    join_of: HashMap<*const Stmt, JoinId>,
    /// The join of each block that has a point, by its label.
    label_join: HashMap<Label, JoinId>,
}

fn has_point(stmts: &[Stmt]) -> bool {
    each_stmt(stmts).any(|s| matches!(s, Stmt::Suspendable { .. }))
}

fn find<'a>(stmts: &'a [Stmt], path: &mut Path<'a>, out: &mut Found<'a>) {
    for (i, s) in stmts.iter().enumerate() {
        path.push((stmts, i));
        match s {
            Stmt::Suspendable { point, .. } => {
                out.points.insert(*point, path.clone());
            }
            Stmt::If {
                then, otherwise, ..
            } if has_point(then) || has_point(otherwise) => {
                out.join_of
                    .insert(s, out.first_join + out.joins.len() as JoinId);
                out.joins.push(path.clone());
                find(then, path, out);
                find(otherwise, path, out);
            }
            Stmt::Block { label, body } if has_point(body) => {
                let j = out.first_join + out.joins.len() as JoinId;
                out.join_of.insert(s, j);
                out.label_join.insert(*label, j);
                out.joins.push(path.clone());
                find(body, path, out);
            }
            _ => {}
        }
        path.pop();
    }
}

/// Makes the segments of the points and the joins of a function.
struct Cutter<'a> {
    join_of: &'a HashMap<*const Stmt, JoinId>,
    label_join: &'a HashMap<Label, JoinId>,
}

impl Cutter<'_> {
    /// The code after the statement at the end of `path`: the rest of its
    /// list, then the join of the `If` or `Block` around it, which is the
    /// code after that statement.
    fn segment(&self, path: &[(&[Stmt], usize)]) -> Vec<Stmt> {
        let (list, at) = path[path.len() - 1];
        let mut out = self.cut(&list[at + 1..], &mut Vec::new());
        let ends = matches!(
            out.last(),
            Some(
                Stmt::Return(_)
                    | Stmt::TailCall { .. }
                    | Stmt::Continue(_)
                    | Stmt::Join(_)
                    | Stmt::Break(_)
                    | Stmt::Unreachable
            )
        );
        if path.len() > 1 && !ends {
            let (list, at) = path[path.len() - 2];
            out.push(Stmt::Join(self.join_of[&(&list[at] as *const Stmt)]));
        }
        out
    }

    /// A copy of the statements up to the first point or statement with a
    /// join, which goes on with its segment or its join. `blocks` has the
    /// labels of the blocks of the copy around the statements; a `Break` to
    /// another block goes on with the join of that block.
    fn cut(&self, stmts: &[Stmt], blocks: &mut Vec<Label>) -> Vec<Stmt> {
        let mut out = Vec::new();
        for s in stmts {
            match s {
                Stmt::Suspendable { point, .. } => {
                    out.push(s.clone());
                    out.push(Stmt::Continue(*point));
                    return out;
                }
                Stmt::If {
                    cond,
                    then,
                    otherwise,
                } => out.push(Stmt::If {
                    cond: cond.clone(),
                    then: self.cut(then, blocks),
                    otherwise: self.cut(otherwise, blocks),
                }),
                Stmt::Block { label, body } => {
                    blocks.push(*label);
                    let body = self.cut(body, blocks);
                    blocks.pop();
                    out.push(Stmt::Block {
                        label: *label,
                        body,
                    });
                }
                Stmt::Break(label) if !blocks.contains(label) => {
                    out.push(Stmt::Join(self.label_join[label]));
                    return out;
                }
                s => out.push(s.clone()),
            }
            if let Some(&j) = self.join_of.get(&(s as *const Stmt)) {
                out.push(Stmt::Join(j));
                return out;
            }
        }
        out
    }
}

// ---- Liveness ----

type Live = BTreeSet<Local>;

/// The live locals after each point and each statement with a join.
struct Liveness<'a> {
    join_of: &'a HashMap<*const Stmt, JoinId>,
    points: HashMap<PointId, Live>,
    joins: HashMap<JoinId, Live>,
}

impl Liveness<'_> {
    /// The locals that are used before they are set, from the start of
    /// `stmts`, when `after` is live at their end. `breaks` has what is live
    /// after each enclosing block.
    fn stmts(&mut self, stmts: &[Stmt], after: Live, breaks: &mut HashMap<Label, Live>) -> Live {
        let mut live = after;
        for s in stmts.iter().rev() {
            if let Some(&j) = self.join_of.get(&(s as *const Stmt)) {
                self.joins.insert(j, live.clone());
            }
            live = self.stmt(s, live, breaks);
        }
        live
    }

    #[allow(
        clippy::unreachable,
        reason = "not yet total: liveness is worked out before segments"
    )]
    fn stmt(&mut self, s: &Stmt, mut live: Live, breaks: &mut HashMap<Label, Live>) -> Live {
        match s {
            Stmt::Let { dst, value, .. } => {
                live.remove(dst);
                value_uses(value, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::Suspendable {
                dst, value, point, ..
            } => {
                self.points.insert(*point, live.clone());
                live.remove(dst);
                value_uses(value, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::LetNum { dst, value, .. } => {
                live.remove(dst);
                num_value_uses(value, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::ReadUtf {
                codepoint,
                width,
                ok,
                bits,
                start,
                ..
            } => {
                live.remove(codepoint);
                live.remove(width);
                live.remove(ok);
                atom_uses(bits, &mut |l| {
                    live.insert(l);
                });
                num_uses(start, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::If {
                cond,
                then,
                otherwise,
            } => {
                let a = self.stmts(then, live.clone(), breaks);
                let b = self.stmts(otherwise, live, breaks);
                live = a;
                live.extend(b);
                cond_uses(cond, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::Block { label, body } => {
                let saved = breaks.insert(*label, live.clone());
                live = self.stmts(body, live, breaks);
                match saved {
                    Some(s) => breaks.insert(*label, s),
                    None => breaks.remove(label),
                };
            }
            Stmt::Break(label) => live = breaks.get(label).cloned().unwrap_or_default(),
            Stmt::Return(a) => {
                live = Live::new();
                atom_uses(a, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::TailCall {
                callee, args, env, ..
            } => {
                live = Live::new();
                call_uses(callee, args, *env, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::LetEnv {
                dst, env, value, ..
            } => {
                live.remove(dst);
                env_uses(*env, &mut |l| {
                    live.insert(l);
                });
                atom_uses(value, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::Logical(_) => {}
            Stmt::Unreachable => live = Live::new(),
            Stmt::SetCapture { closure, value, .. } => {
                live.insert(*closure);
                atom_uses(value, &mut |l| {
                    live.insert(l);
                });
            }
            Stmt::SetGlobal(_, a) => atom_uses(a, &mut |l| {
                live.insert(l);
            }),
            Stmt::Continue(_) | Stmt::Join(_) => {
                unreachable!("liveness is worked out before segments")
            }
        }
        live
    }
}

fn atom_uses(a: &Atom, f: &mut dyn FnMut(Local)) {
    if let Atom::Local(l) = a {
        f(*l);
    }
}

fn num_uses(n: &Num, f: &mut dyn FnMut(Local)) {
    if let Num::Local(l) = n {
        f(*l);
    }
}

fn env_uses(e: Env, f: &mut dyn FnMut(Local)) {
    if let Env::Local(l) = e {
        f(l);
    }
}

fn call_uses(callee: &Callee, args: &[Atom], env: Env, f: &mut dyn FnMut(Local)) {
    if let Callee::Value(a)
    | Callee::Shaped(a, _)
    | Callee::Known { closure: a, .. }
    | Callee::Lazy { service: a, .. } = callee
    {
        atom_uses(a, f);
    }
    args.iter().for_each(|a| atom_uses(a, f));
    env_uses(env, f);
}

fn value_uses(v: &Value, f: &mut dyn FnMut(Local)) {
    match v {
        Value::Atom(a)
        | Value::CapturedService(a, _)
        | Value::Field(a, _)
        | Value::ListHead(a)
        | Value::ListTail(a)
        | Value::StringSuffix(a, _, _)
        | Value::BitsWhole(a)
        | Value::BitsFromFloat { value: a, .. }
        | Value::BitsFromUtf { value: a, .. } => atom_uses(a, f),
        Value::Capture(_) | Value::BitsEmpty | Value::HostReply(_) => {}
        Value::HostCall { args, .. } | Value::HostStart { args, .. } => {
            args.iter().for_each(|a| atom_uses(a, f))
        }
        Value::Call { callee, args, env } => call_uses(callee, args, *env, f),
        Value::Op(_, args) | Value::Finite(_, args) | Value::Tuple(args) => {
            args.iter().for_each(|a| atom_uses(a, f))
        }
        Value::OpEnv(_, args, env) | Value::Light { args, env, .. } => {
            args.iter().for_each(|a| atom_uses(a, f));
            env_uses(*env, f);
        }
        Value::Service(env, _) | Value::ServiceRaw(env, _) | Value::Environment(env, _) => {
            env_uses(*env, f)
        }
        Value::Closure { captures, .. } => captures.iter().for_each(|a| atom_uses(a, f)),
        Value::Multi(groups) => groups.iter().for_each(|(_, a)| atom_uses(a, f)),
        Value::Record { fields, .. } => fields.iter().for_each(|a| atom_uses(a, f)),
        Value::Data(_, args) => args.iter().for_each(|a| atom_uses(a, f)),
        Value::Cons(a, b) | Value::BitsConcat(a, b) => {
            atom_uses(a, f);
            atom_uses(b, f);
        }
        Value::BitsFromInt { value, width, .. } => {
            atom_uses(value, f);
            num_uses(width, f);
        }
        Value::BitsTake(a, n) => {
            atom_uses(a, f);
            num_uses(n, f);
        }
        Value::BitsReadInt {
            bits, start, width, ..
        } => {
            atom_uses(bits, f);
            num_uses(start, f);
            num_uses(width, f);
        }
        Value::BitsReadFloat { bits, start, .. } => {
            atom_uses(bits, f);
            num_uses(start, f);
        }
        Value::BitsSlice {
            bits,
            start,
            length,
        } => {
            atom_uses(bits, f);
            num_uses(start, f);
            num_uses(length, f);
        }
    }
}

fn num_value_uses(v: &NumValue, f: &mut dyn FnMut(Local)) {
    match v {
        NumValue::Num(n) => num_uses(n, f),
        NumValue::Add(a, b) | NumValue::Sub(a, b) => {
            num_uses(a, f);
            num_uses(b, f);
        }
        NumValue::BitsLength(a)
        | NumValue::LengthOf(a, _)
        | NumValue::TakeLength(a, _)
        | NumValue::WidthOf(a, _) => atom_uses(a, f),
    }
}

fn cond_uses(c: &Cond, f: &mut dyn FnMut(Local)) {
    match c {
        Cond::True(a)
        | Cond::Tag(a, _)
        | Cond::Data(a, _, _)
        | Cond::Bool(a, _)
        | Cond::Ctor(a, _)
        | Cond::Type(a, _)
        | Cond::Tuple(a, _)
        | Cond::Empty(a)
        | Cond::IsInt(a, _)
        | Cond::IsFloat(a, _)
        | Cond::IsString(a, _) => atom_uses(a, f),
        Cond::Not(c) => cond_uses(c, f),
        Cond::And(a, b) | Cond::Or(a, b) => {
            cond_uses(a, f);
            cond_uses(b, f);
        }
        Cond::StartsWith(a, b, c) => {
            atom_uses(a, f);
            atom_uses(b, f);
            atom_uses(c, f);
        }
        Cond::Equal(a, b) | Cond::BitsEqual(a, b) => {
            atom_uses(a, f);
            atom_uses(b, f);
        }
        Cond::I32(l) => f(*l),
        Cond::NumLt(a, b) | Cond::NumEq(a, b) => {
            num_uses(a, f);
            num_uses(b, f);
        }
        Cond::Whole(n) => num_uses(n, f),
        Cond::BitsHas(a, s, w) => {
            atom_uses(a, f);
            num_uses(s, f);
            num_uses(w, f);
        }
        Cond::BitsFloat { bits, start, .. } => {
            atom_uses(bits, f);
            num_uses(start, f);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A function with an `i64` local and an environment that are live after
    /// a closure call: the frame record boxes the number, keeps the value of
    /// the environment statement, and the module is valid.
    #[test]
    fn numbers_and_environments_are_kept() {
        let body = vec![
            Stmt::LetNum {
                dst: 1,
                value: NumValue::Num(Num::Const(5)),
                site: None,
            },
            Stmt::LetEnv {
                dst: 2,
                env: Env::Param,
                service: 1,
                value: Atom::Unit,
                in_place: false,
            },
            Stmt::Let {
                dst: 3,
                value: Value::Call {
                    callee: Callee::Value(Atom::Local(0)),
                    args: vec![],
                    env: Env::Local(2),
                },
                site: None,
            },
            Stmt::If {
                cond: Cond::NumLt(Num::Local(1), Num::Const(10)),
                then: vec![Stmt::TailCall {
                    callee: Callee::Value(Atom::Local(3)),
                    args: vec![],
                    env: Env::Local(2),
                    site: None,
                }],
                otherwise: vec![Stmt::Return(Atom::Unit)],
            },
        ];
        let mut p = Program {
            funcs: vec![FuncKind::Code(Func {
                name: "f".into(),
                arity: 1,
                budget_frame: 2,
                locals: vec![
                    LocalType::Value,
                    LocalType::I64,
                    LocalType::Env,
                    LocalType::Value,
                ],
                body,
                frame: true,
            })],
            services: 2,
            ..Program::default()
        };
        let may = may_suspend(&p);
        split_with_may(&mut p, &may);
        // The tail call to a value with a provided environment is demoted to
        // a frame (see `demote_suspending_tail_calls`), so it is a point too.
        assert_eq!(p.points.len(), 2);
        let point = &p.points[0];
        assert_eq!(point.params, vec![1, 2]);
        assert_eq!(
            point.envs,
            vec![EnvLink {
                dst: 2,
                from: Env::Param,
                service: 1
            }]
        );
        let text = crate::emit::wat(&p);
        assert!(text.contains("(struct.new $box (local.get $l1))"), "{text}");
        let wasm = wat::parse_str(&text).unwrap();
        crate::validate(&wasm).unwrap();
    }

    #[test]
    fn joins_keep_environment_ancestors_for_later_capture() {
        let mut p = Program {
            funcs: vec![FuncKind::Code(Func {
                name: "f".into(),
                arity: 1,
                budget_frame: 6,
                locals: vec![
                    LocalType::Value,
                    LocalType::Env,
                    LocalType::Env,
                    LocalType::Env,
                    LocalType::Value,
                    LocalType::Value,
                ],
                body: vec![
                    Stmt::LetEnv {
                        dst: 1,
                        env: Env::Param,
                        service: 0,
                        value: Atom::Unit,
                        in_place: false,
                    },
                    Stmt::LetEnv {
                        dst: 2,
                        env: Env::Local(1),
                        service: 1,
                        value: Atom::Unit,
                        in_place: false,
                    },
                    Stmt::LetEnv {
                        dst: 3,
                        env: Env::Local(2),
                        service: 2,
                        value: Atom::Unit,
                        in_place: false,
                    },
                    Stmt::Block {
                        label: 0,
                        body: vec![Stmt::Let {
                            dst: 4,
                            value: Value::Call {
                                callee: Callee::Value(Atom::Local(0)),
                                args: vec![],
                                env: Env::Local(3),
                            },
                            site: None,
                        }],
                    },
                    Stmt::Let {
                        dst: 5,
                        value: Value::Call {
                            callee: Callee::Value(Atom::Local(0)),
                            args: vec![],
                            env: Env::Local(3),
                        },
                        site: None,
                    },
                    Stmt::Return(Atom::Local(5)),
                ],
                frame: true,
            })],
            services: 3,
            ..Program::default()
        };
        let may = may_suspend(&p);
        split_with_may(&mut p, &may);
        assert_eq!(p.joins.len(), 1);
        assert_eq!(p.joins[0].params, vec![0, 1, 2, 3]);
        assert_eq!(p.points[1].envs.len(), 3);
        let text = crate::emit::wat(&p);
        let wasm = wat::parse_str(&text).unwrap();
        crate::validate(&wasm).unwrap();
    }
    fn point_with(env: Env, envs: Vec<EnvLink>) -> Point {
        Point {
            func: FuncId(0),
            env,
            dst: 0,
            params: Vec::new(),
            envs,
            segment: Vec::new(),
            locals: Vec::new(),
        }
    }

    #[test]
    fn delta_follows_the_links_outermost_first() {
        let inner = EnvLink {
            dst: 3,
            from: Env::Local(2),
            service: 1,
        };
        let outer = EnvLink {
            dst: 2,
            from: Env::Param,
            service: 0,
        };
        let other = EnvLink {
            dst: 4,
            from: Env::Param,
            service: 1,
        };
        assert_eq!(point_with(Env::Param, vec![outer]).delta(), Some(vec![]));
        assert_eq!(
            point_with(Env::Local(3), vec![other, inner, outer]).delta(),
            Some(vec![outer, inner])
        );
        assert_eq!(point_with(Env::Local(3), vec![inner]).delta(), None);
        let circle = EnvLink {
            dst: 2,
            from: Env::Local(3),
            service: 0,
        };
        assert_eq!(point_with(Env::Local(3), vec![inner, circle]).delta(), None);
    }
}
