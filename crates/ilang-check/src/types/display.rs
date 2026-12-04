//! Showing a type: coalescing the bounds of the type variables into
//! unions and intersections (Simple-sub), simplifying the result, naming the
//! variables, and writing it in i syntax.
//!
//! Simplification removes a variable that is only in output places (it is
//! `Never`) or only in input places (it has no effect), and puts together a
//! variable with a type that it always comes with, both as an output and as
//! an input. A variable written in an annotation is
//! not removed for being on one side only. Shown names are chosen independently
//! of written names.

use super::solve::{Mode, Solver};
use super::{FnTy, Head, ShownFn, ShownType, Ty, V, Variance};
// Fast hashing for the small keys of coalescing.
use rustc_hash::{FxHashMap as HashMap, FxHashSet as HashSet};

/// What a shown type keeps.
#[derive(Clone, Copy, Default)]
pub(crate) struct Opts {
    /// Variables at level 0 are not generalized (the bindings of the top
    /// level whose values are not direct values): each is shown as the
    /// union of the types that come to it.
    pub mono: bool,
    /// Written variables are kept, also on one side only: a declared type
    /// is shown as it is written.
    pub written: bool,
}

/// The shown type scheme of `t`. `Err` when the type has itself inside it
/// through a type variable.
pub(crate) fn scheme(s: &Solver, t: &Ty, opts: Opts) -> Result<ShownType, ()> {
    let t = simplify_with(s, t, None, opts)?;
    Ok(Namer::new(s).show(s, &t))
}

/// The shown type of `t`, simplified together with the types in `context`:
/// a variable that `t` shares with them is kept, as it is in the type
/// scheme that they are part of, and only `t` is shown.
///
/// `context` is the type of a top-level binding (or the types of the names
/// of its pattern), and a variable of `t` that is a variable of its shown
/// type scheme has the name it has there. A variable on one side only of
/// the scheme has no effect, and the scheme shows it as a name of its own:
/// `t` shows it with that name too. The other variables of `t` have names
/// that the scheme does not use.
pub(crate) fn scheme_in(s: &Solver, t: &Ty, context: &[Ty], opts: Opts) -> Result<String, ()> {
    let mut namer = Namer::new(s);
    let scheme = match context {
        [] => None,
        [b] => Some(scheme_names(s, b)?),
        _ => Some(scheme_names(s, &Ty::tuple(context.to_vec()))?),
    };
    let mut parts = context.to_vec();
    parts.push(t.clone());
    let traced = trace(s, &Ty::tuple(parts), opts)?;
    let (whole, origin) = traced.prepare(s);
    let Ty::Con(_, _, parts) = whole else {
        return Err(());
    };
    let t = &hide_implicit_needs(parts.last().ok_or(())?, &s.hidden_needs);
    if let Some(scheme) = scheme {
        namer.taken = scheme.taken;
        // The variables of `t` that stand for a variable of the scheme take
        // its name, each name once.
        let mut order = Vec::new();
        roles(t, Role::Value, &mut order);
        let mut used: HashMap<String, V> = HashMap::default();
        for (x, _) in order {
            let Some(key) = origin.get(&x).copied().or((x.0 < MARK).then_some(x)) else {
                continue;
            };
            let Some((_, name)) = traced
                .class(key)
                .iter()
                .filter_map(|m| scheme.names.get(m))
                .min()
            else {
                continue;
            };
            if used.get(name).is_some_and(|k| *k != key) {
                continue;
            }
            used.insert(name.clone(), key);
            namer.names.insert(x, name.clone());
        }
    }
    namer.assign(t);
    Ok(namer.tree(t).text_limited(&s.type_names, 12))
}

/// The names that the shown type scheme of `t` (the type of a top-level
/// binding, named as [`scheme`] names it) gives to the type variables.
struct SchemeNames {
    /// For each variable that a name of the scheme stands for: the place of
    /// the name in the scheme, and the name.
    names: HashMap<V, (usize, String)>,
    /// Names used by the scheme and by unqualified types.
    taken: HashSet<String>,
}

fn scheme_names(s: &Solver, t: &Ty) -> Result<SchemeNames, ()> {
    let opts = Opts {
        mono: true,
        written: false,
    };
    let traced = trace(s, t, opts)?;
    let (shown, origin) = traced.prepare(s);
    let mut namer = Namer::new(s);
    namer.assign(&shown);
    let mut order = Vec::new();
    roles(&shown, Role::Value, &mut order);
    let mut names = HashMap::default();
    for (i, (x, _)) in order.iter().enumerate() {
        let Some(key) = origin.get(x).copied().or((x.0 < MARK).then_some(*x)) else {
            continue;
        };
        let Some(name) = namer.names.get(x) else {
            continue;
        };
        for m in traced.class(key) {
            names.entry(m).or_insert_with(|| (i, name.clone()));
        }
    }
    Ok(SchemeNames {
        names,
        taken: namer.taken,
    })
}

/// [`shown`] and [`scheme`] of the same type, simplified once.
pub(crate) fn shown_and_scheme(s: &Solver, t: &Ty, opts: Opts) -> Result<(Ty, ShownType), ()> {
    let t = simplify_with(s, t, None, opts)?;
    let scheme = Namer::new(s).show(s, &t);
    Ok((t, scheme))
}

/// The shown type, as a type, for checks of what it uses.
pub(crate) fn shown(s: &Solver, t: &Ty, opts: Opts) -> Result<Ty, ()> {
    simplify_with(s, t, None, opts)
}

/// `t` with the bounds of its variables coalesced, simplified. The
/// variables at `keep` or below are not generalized: they are kept as they
/// are. `Err` when the type has itself inside it through a type variable.
pub(crate) fn simplify(s: &Solver, t: &Ty, keep: Option<u32>) -> Result<Ty, ()> {
    simplify_with(s, t, keep, Opts::default())
}

fn simplify_with(s: &Solver, t: &Ty, keep: Option<u32>, opts: Opts) -> Result<Ty, ()> {
    simplify_steps(s, t, keep, opts, None)
}

/// The steps of a simplification, to do them again.
struct Steps {
    /// The coalesced type, before the steps.
    start: Ty,
    /// Each variable replaced, and what it is replaced by, in groups that
    /// are replaced together.
    steps: Vec<Vec<(V, Ty)>>,
    /// The variables of each cycle, by the variable that stands for them.
    members: HashMap<V, Vec<V>>,
}

fn simplify_steps(
    s: &Solver,
    t: &Ty,
    keep: Option<u32>,
    opts: Opts,
    mut record: Option<&mut Steps>,
) -> Result<Ty, ()> {
    let rep = cycles(s, t, keep);
    let mut members: HashMap<V, Vec<V>> = HashMap::default();
    for (m, r) in &rep {
        members.entry(*r).or_default().push(*m);
    }
    let mut c = Coalescer {
        s,
        keep,
        mono: opts.mono,
        stack: HashMap::default(),
        memo: HashMap::default(),
        cyclic: HashMap::default(),
        pushed: Vec::new(),
        hits: Vec::new(),
        cycle_generation: 0,
        occurs: false,
        rep,
        members,
    };
    let input = t;
    let t = c.go(input, true, 0, false);
    if c.occurs {
        // Alias classes can expose a redundant bound that the raw occurs
        // graph did not reach. Use exactly its fixed-point reductions.
        let result = match s.normalized(input) {
            Some(view) => simplify_steps(&view, input, keep, opts, record),
            None => Err(()),
        };
        if result.is_err() {
            s.coalescing_failed.set(true);
        }
        return result;
    }
    let n = Norm {
        s,
        keep,
        written: opts.written,
    };
    let mut t = n.norm(t);
    if let Some(r) = record.as_deref_mut() {
        r.start = t.clone();
        r.members = std::mem::take(&mut c.members);
    }
    // Each step takes a variable out of the type, so the steps end.
    let mut budget = StepBudget::default();
    loop {
        let steps = n.steps(&t);
        if steps.is_empty() {
            break;
        }
        if !budget.allows(&steps) {
            // A variable taken out came back: the steps would not end.
            // Show the coalesced type without the steps instead.
            return Ok(match record {
                Some(r) => {
                    r.steps.clear();
                    r.start.clone()
                }
                None => budget.start.unwrap_or(t),
            });
        }
        if budget.start.is_none() && record.is_none() {
            budget.start = Some(t.clone());
        }
        t = n.norm(replace_all(&t, &steps));
        if let Some(r) = record.as_deref_mut() {
            r.steps.push(steps);
        }
    }
    Ok(t)
}

/// The bound on the steps of a simplification. Each step takes its variable
/// out of the type, and no step brings in a variable that the type did not
/// have, so the steps end after at most one per variable. A variable taken
/// out twice means that the steps would not end: the simplification stops
/// there, and the type is shown as it was before the steps.
#[derive(Default)]
struct StepBudget {
    /// The variables taken out so far.
    taken: HashSet<V>,
    /// The type before the steps.
    start: Option<Ty>,
}

impl StepBudget {
    fn allows(&mut self, steps: &[(V, Ty)]) -> bool {
        steps.iter().all(|(v, _)| self.taken.insert(*v))
    }
}

/// A variable that is a mark: the first is `MARK`. A variable on one side
/// only is replaced by `Top`; a simplification done again with the same
/// steps replaces it by its mark instead, which counts as `Top`, so that
/// each `Top` of the result is known to stand for that variable.
const MARK: u32 = 1 << 31;

fn mark(v: V) -> V {
    V(MARK + v.0)
}

/// `Top`, or a mark (which is `Top`).
fn is_top(t: &Ty) -> bool {
    match t {
        Ty::Top => true,
        Ty::Var(v) => v.0 >= MARK,
        _ => false,
    }
}

/// `a` and `b` are equal when each mark is `Top`.
fn same_unmarked(a: &Ty, b: &Ty) -> bool {
    let all = |xs: &[Ty], ys: &[Ty]| {
        xs.len() == ys.len() && xs.iter().zip(ys).all(|(x, y)| same_unmarked(x, y))
    };
    match (a, b) {
        _ if is_top(a) && is_top(b) => true,
        (Ty::Con(h, a, xs), Ty::Con(g, b, ys)) => h == g && a == b && all(xs, ys),
        (Ty::Union(xs), Ty::Union(ys)) | (Ty::Inter(xs), Ty::Inter(ys)) => all(xs, ys),
        (Ty::Fn(f), Ty::Fn(g)) => {
            f.labels == g.labels
                && same_unmarked(&f.param, &g.param)
                && same_unmarked(&f.ret, &g.ret)
                && same_unmarked(&f.env, &g.env)
        }
        (Ty::Diff(x, h), Ty::Diff(y, g)) => same_unmarked(x, y) && all(h, g),
        (Ty::Both(x, y), Ty::Both(z, w)) => same_unmarked(x, z) && same_unmarked(y, w),
        _ => a == b,
    }
}

/// A simplified type, with what its variables and its `Top`s stand for.
struct Traced {
    /// The simplified type, as `simplify_with` gives it.
    shown: Ty,
    /// `shown` with the `Top` that each variable on one side only became
    /// written as its mark, when the steps done again give `shown`.
    marked: Option<Ty>,
    /// For each variable of `shown` or mark, the variables that it stands
    /// for besides itself: those of its cycle, and those replaced by it.
    classes: HashMap<V, Vec<V>>,
}

impl Traced {
    /// The variables that `v` stands for.
    fn class(&self, v: V) -> Vec<V> {
        let mut out = vec![v];
        out.extend(self.classes.get(&v).into_iter().flatten().copied());
        out
    }

    /// The shown type as the names are given to it (`Namer::assign`), with
    /// the variable of each `Top` that stands for a variable on one side
    /// only.
    fn prepare(&self, s: &Solver) -> (Ty, HashMap<V, V>) {
        let shown = prepare(s, &self.shown, &mut HashMap::default());
        let mut origin = HashMap::default();
        if let Some(m) = &self.marked
            && prepare(s, m, &mut origin) == shown
        {
            return (shown, origin);
        }
        (shown, HashMap::default())
    }
}

fn trace(s: &Solver, t: &Ty, opts: Opts) -> Result<Traced, ()> {
    let mut r = Steps {
        start: Ty::Never,
        steps: Vec::new(),
        members: HashMap::default(),
    };
    let shown = simplify_steps(s, t, None, opts, Some(&mut r))?;
    let n = Norm {
        s,
        keep: None,
        written: opts.written,
    };
    let mut classes = r.members;
    for (rep, ms) in classes.iter_mut() {
        ms.retain(|m| m != rep);
    }
    let mut u = r.start;
    for steps in r.steps {
        let steps: Vec<(V, Ty)> = steps
            .into_iter()
            .map(|(v, by)| {
                let by = match by {
                    Ty::Top => Ty::Var(mark(v)),
                    Ty::Var(w) => {
                        let mut moved = classes.remove(&v).unwrap_or_default();
                        moved.push(v);
                        classes.entry(w).or_default().extend(moved);
                        Ty::Var(w)
                    }
                    by => {
                        classes.remove(&v);
                        by
                    }
                };
                (v, by)
            })
            .collect();
        u = n.norm(replace_all(&u, &steps));
    }
    let marked = same_unmarked(&u, &shown).then_some(u);
    Ok(Traced {
        shown,
        marked,
        classes,
    })
}

fn rigid(s: &Solver, keep: Option<u32>, v: V) -> bool {
    s.vars
        .get(v.0 as usize)
        .is_some_and(|x| keep.is_some_and(|k| x.level <= k))
}

/// A type as it is in the solver, for messages: variables are `_`.
pub(crate) fn show(s: &Solver, t: &Ty) -> String {
    render(
        &fold_aliases(s, &both(t)),
        &mut |_| "_".to_string(),
        &s.type_names,
    )
}

/// The variables that are equal because they are in a cycle of bounds that
/// are variables (`a <: b <: a`), each with the one that stands for them
/// all: a variable kept as it is, else a written one, else the first.
///
/// Only the variables that `t` reaches through bounds, in either direction,
/// are looked at: coalescing goes to no other, and a cycle of one of them
/// has only such variables. So the cost is the size of the type, not of
/// the program.
fn cycles(s: &Solver, t: &Ty, keep: Option<u32>) -> HashMap<V, V> {
    // The variables reached, numbered in the order they are found.
    let mut number: HashMap<V, usize> = HashMap::default();
    let mut found: Vec<V> = Vec::new();
    let mut todo: Vec<V> = Vec::new();
    let add = |v: V, number: &mut HashMap<V, usize>, found: &mut Vec<V>, todo: &mut Vec<V>| {
        if let std::collections::hash_map::Entry::Vacant(e) = number.entry(v) {
            e.insert(found.len());
            found.push(v);
            todo.push(v);
        }
    };
    let mut vars = Vec::new();
    ty_vars(t, &mut vars);
    for v in vars.drain(..) {
        add(v, &mut number, &mut found, &mut todo);
    }
    while let Some(v) = todo.pop() {
        let st = &s.vars[v.0 as usize];
        for b in st.lower.iter().chain(&st.upper) {
            ty_vars(b, &mut vars);
        }
        vars.extend(st.from.iter().chain(&st.into).copied());
        for u in vars.drain(..) {
            add(u, &mut number, &mut found, &mut todo);
        }
    }
    let n = found.len();
    if n < 2 {
        return HashMap::default();
    }
    let mut edges: Vec<Vec<usize>> = vec![Vec::new(); n];
    for (i, v) in found.iter().enumerate() {
        let st = &s.vars[v.0 as usize];
        for u in &st.upper {
            if let Ty::Var(u) = u {
                edges[i].push(number[u]);
            }
        }
        for l in &st.lower {
            if let Ty::Var(l) = l {
                edges[number[l]].push(i);
            }
        }
    }
    let comp = scc(&edges);
    let mut best: HashMap<usize, V> = HashMap::default();
    let rank = |v: V| {
        let st = &s.vars[v.0 as usize];
        (!rigid(s, keep, v), st.name.is_none(), v.0)
    };
    for (i, c) in comp.iter().enumerate() {
        let v = found[i];
        match best.get(c) {
            Some(b) if rank(*b) <= rank(v) => {}
            _ => {
                best.insert(*c, v);
            }
        }
    }
    let mut size: HashMap<usize, usize> = HashMap::default();
    for c in &comp {
        *size.entry(*c).or_default() += 1;
    }
    comp.iter()
        .enumerate()
        .filter(|(_, c)| size[c] > 1)
        .map(|(i, c)| (found[i], best[c]))
        .collect()
}

/// The variables of a type, with repeats.
pub(super) fn ty_vars(t: &Ty, out: &mut Vec<V>) {
    match t {
        Ty::Var(v) => out.push(*v),
        Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => {
            xs.iter().for_each(|x| ty_vars(x, out))
        }
        Ty::Fn(f) => {
            ty_vars(&f.param, out);
            [&f.ret, &f.env].into_iter().for_each(|x| ty_vars(x, out));
        }
        Ty::Diff(a, h) => {
            ty_vars(a, out);
            h.iter().for_each(|x| ty_vars(x, out));
        }
        Ty::Both(a, b) => {
            ty_vars(a, out);
            ty_vars(b, out);
        }
        Ty::Never | Ty::Top => {}
    }
}

/// The strongly connected components of a graph, as a number for each node
/// (Tarjan, without recursion).
fn scc(edges: &[Vec<usize>]) -> Vec<usize> {
    let n = edges.len();
    let mut index = vec![usize::MAX; n];
    let mut low = vec![0; n];
    let mut on = vec![false; n];
    let mut stack = Vec::new();
    let mut comp = vec![usize::MAX; n];
    let (mut next, mut ncomp) = (0, 0);
    for root in 0..n {
        if index[root] != usize::MAX {
            continue;
        }
        let mut work = vec![(root, 0usize)];
        index[root] = next;
        low[root] = next;
        next += 1;
        stack.push(root);
        on[root] = true;
        while let Some(&mut (v, ref mut ei)) = work.last_mut() {
            if *ei < edges[v].len() {
                let w = edges[v][*ei];
                *ei += 1;
                if index[w] == usize::MAX {
                    index[w] = next;
                    low[w] = next;
                    next += 1;
                    stack.push(w);
                    on[w] = true;
                    work.push((w, 0));
                } else if on[w] {
                    low[v] = low[v].min(index[w]);
                }
            } else {
                work.pop();
                if let Some(&(u, _)) = work.last() {
                    low[u] = low[u].min(low[v]);
                }
                if low[v] == index[v] {
                    while let Some(w) = stack.pop() {
                        on[w] = false;
                        comp[w] = ncomp;
                        if w == v {
                            break;
                        }
                    }
                    ncomp += 1;
                }
            }
        }
    }
    comp
}

// ---- Coalescing ----

struct Coalescer<'s> {
    s: &'s Solver,
    keep: Option<u32>,
    mono: bool,
    /// The variables being expanded, with the number of type constructors
    /// above them.
    stack: HashMap<V, u32>,
    /// Completed acyclic expansions only. A cycle-dependent result belongs
    /// to its active path and cannot be reused by another branch.
    memo: HashMap<(V, bool, bool), Ty>,
    /// Completed expansions that met a variable being expanded, each with
    /// what it depends on (see [`Cyclic`]).
    cyclic: HashMap<(V, bool, bool), Cyclic>,
    /// Each variable put on `stack`, in order, also by a reused expansion.
    pushed: Vec<V>,
    /// Each time a variable on `stack` was met: the variable and the
    /// number of type constructors above the place where it was met.
    hits: Vec<(V, u32)>,
    cycle_generation: u64,

    occurs: bool,
    /// The variables that stand for a cycle of variables.
    rep: HashMap<V, V>,
    /// The variables of the cycle of each variable of `rep`.
    members: HashMap<V, Vec<V>>,
}

/// An expansion of a variable that met variables being expanded around it.
/// Expanding the variable again gives the same type when the same variables
/// are being expanded: each of `outer`, and none of `inner`. Then it meets
/// the variables of `outer` again, at the same depths below it.
struct Cyclic {
    ty: Ty,
    /// The variables met that were being expanded around it, each with the
    /// greatest number of type constructors from it to a place where it
    /// was met.
    outer: Vec<(V, u32)>,
    /// The variables expanded inside it, and the variable itself.
    inner: Vec<V>,
}

impl Coalescer<'_> {
    /// The expansion of `v` done again from `cyclic`, when it is the same:
    /// it meets the same variables, with the same effects.
    fn reuse(&mut self, key: (V, bool, bool), depth: u32) -> Option<Ty> {
        let c = self.cyclic.get(&key)?;
        if !c.outer.iter().all(|(w, _)| self.stack.contains_key(w))
            || c.inner.iter().any(|w| self.stack.contains_key(w))
        {
            return None;
        }
        self.cycle_generation += 1;
        for &(w, rel) in &c.outer {
            if depth + rel > self.stack[&w] {
                self.occurs = true;
            }
            self.hits.push((w, depth + rel));
        }
        self.pushed.extend(c.inner.iter().copied());
        Some(c.ty.clone())
    }

    /// Keeps the expansion of `key.0` at `depth`, which met variables
    /// being expanded: `pushed` and `hits` from `start` are its own.
    fn keep_cyclic(&mut self, key: (V, bool, bool), depth: u32, start: (usize, usize), ty: &Ty) {
        if self.occurs {
            return;
        }
        let mut inner = self.pushed[start.0..].to_vec();
        inner.sort_unstable();
        inner.dedup();
        let mut outer: HashMap<V, u32> = HashMap::default();
        for &(w, at) in &self.hits[start.1..] {
            // Still being expanded: around `key.0` (or `key.0` itself,
            // which is met inside its own expansion).
            if w != key.0 && self.stack.contains_key(&w) {
                let rel = at - depth;
                let e = outer.entry(w).or_insert(rel);
                *e = (*e).max(rel);
            }
        }
        let mut outer: Vec<(V, u32)> = outer.into_iter().collect();
        outer.sort_unstable();
        self.cyclic.insert(
            key,
            Cyclic {
                ty: ty.clone(),
                outer,
                inner,
            },
        );
    }

    /// Outside every expansion, nothing reads what was met before.
    fn clear_logs(&mut self) {
        if self.stack.is_empty() {
            self.pushed.clear();
            self.hits.clear();
        }
    }

    /// [`Self::bound_key`], borrowed when there is no cycle of variables:
    /// then the key of a bound is the bound itself.
    fn bound_key_of<'b>(&self, t: &'b Ty) -> std::borrow::Cow<'b, Ty> {
        if self.rep.is_empty() {
            std::borrow::Cow::Borrowed(t)
        } else {
            std::borrow::Cow::Owned(self.bound_key(t))
        }
    }

    /// Alias-class variables expand identically when their row roles agree.
    /// Graph aliases also keep their row and constructor-path roles.
    fn bound_key(&self, t: &Ty) -> Ty {
        match t {
            Ty::Var(v) => {
                let rep = self.rep.get(v).copied().unwrap_or(*v);
                if self.s.is_row(t) == self.s.is_row(&Ty::Var(rep)) {
                    Ty::Var(rep)
                } else {
                    t.clone()
                }
            }
            Ty::Con(h, values, xs) => Ty::Con(
                *h,
                values.clone(),
                xs.iter().map(|x| self.bound_key(x)).collect(),
            ),
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: self.bound_key(&f.param),
                labels: f.labels.clone(),
                ret: self.bound_key(&f.ret),
                env: self.bound_key(&f.env),
            })),
            Ty::Union(xs) => Ty::Union(xs.iter().map(|x| self.bound_key(x)).collect()),
            Ty::Inter(xs) => Ty::Inter(xs.iter().map(|x| self.bound_key(x)).collect()),
            Ty::Diff(a, hs) => Ty::Diff(
                Box::new(self.bound_key(a)),
                hs.iter().map(|h| self.bound_key(h)).collect(),
            ),
            Ty::Both(a, b) => Ty::Both(Box::new(self.bound_key(a)), Box::new(self.bound_key(b))),
            Ty::Never | Ty::Top => t.clone(),
        }
    }

    /// The variables that `v` stands for.
    fn members(&self, v: V) -> Vec<V> {
        match self.members.get(&v) {
            Some(ms) => ms.clone(),
            None => vec![v],
        }
    }

    /// A fixed annotation hole denotes its exact value even when it occurs
    /// only in a removed provider. Otherwise outer polarity simplification
    /// could replace v in `v & Int` by Never before hiding mask-only variables.
    /// L <: v <: U with L = U fixes v; one-sided bounds stay open.
    fn handler_witness(&mut self, t: &Ty, pos: bool, depth: u32) -> Ty {
        let mut vars = Vec::new();
        ty_vars(t, &mut vars);
        let mut fixed = Vec::new();
        for v in vars {
            let state = &self.s.vars[v.0 as usize];
            if state.name.is_some() || rigid(self.s, self.keep, v) {
                continue;
            }
            if let Some(bound) = state.lower.iter().find(|bound| {
                if !state.upper.contains(bound) {
                    return false;
                }
                let mut free = Vec::new();
                ty_vars(bound, &mut free);
                free.is_empty()
            }) {
                fixed.push((v, bound.clone()));
            }
        }
        self.go(&replace_all(t, &fixed), pos, depth, false)
    }

    /// `env`: the type is a need; service arguments follow the reverse of
    /// their ordinary value variance.
    #[allow(
        clippy::unwrap_used,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    fn go(&mut self, t: &Ty, pos: bool, depth: u32, env: bool) -> Ty {
        let env = env || self.s.is_row(t);
        match t {
            Ty::Var(v) => {
                let v = self.rep.get(v).copied().unwrap_or(*v);
                if rigid(self.s, self.keep, v) {
                    return Ty::Var(v);
                }
                let mono = self.mono && self.s.vars[v.0 as usize].level == 0;
                if let Some(&d) = self.stack.get(&v) {
                    self.cycle_generation += 1;
                    if depth > d {
                        self.occurs = true;
                    }
                    self.hits.push((v, depth));
                    return if mono { Ty::Never } else { Ty::Var(v) };
                }
                if self.s.has_need_meets
                    && self
                        .members(v)
                        .into_iter()
                        .any(|m| self.s.vars[m.0 as usize].need_meet.is_some())
                {
                    // A marked variable denotes its derived meet, not a
                    // further free parameter: the intersection must retain `a &
                    // T` itself.
                    if let Some(t) = self.memo.get(&(v, pos, env)) {
                        return t.clone();
                    }
                    if let Some(t) = self.reuse((v, pos, env), depth) {
                        return t;
                    }
                    let generation = self.cycle_generation;
                    let start = (self.pushed.len(), self.hits.len());
                    self.stack.insert(v, depth);
                    self.pushed.push(v);
                    let upper: Vec<_> = self
                        .members(v)
                        .into_iter()
                        .flat_map(|m| self.s.vars[m.0 as usize].upper.clone())
                        .collect();
                    let parts = upper
                        .iter()
                        .map(|b| self.go(b, false, depth, env))
                        .collect();
                    self.stack.remove(&v);
                    let t = Ty::Inter(parts);
                    if self.cycle_generation == generation {
                        self.memo.insert((v, pos, env), t.clone());
                    } else {
                        self.keep_cyclic((v, pos, env), depth, start, &t);
                    }
                    self.clear_logs();
                    return t;
                }
                let empty = |m: V| {
                    let st = &self.s.vars[m.0 as usize];
                    if mono {
                        st.lower.is_empty() && st.from.is_empty()
                    } else if pos {
                        st.lower.is_empty()
                    } else {
                        st.upper.is_empty()
                    }
                };
                if self
                    .members
                    .get(&v)
                    .map_or_else(|| empty(v), |ms| ms.iter().copied().all(empty))
                {
                    return if mono { Ty::Never } else { Ty::Var(v) };
                }
                if let Some(t) = self.memo.get(&(v, pos, env)) {
                    return t.clone();
                }
                if let Some(t) = self.reuse((v, pos, env), depth) {
                    return t;
                }
                let generation = self.cycle_generation;
                let start = (self.pushed.len(), self.hits.len());

                self.stack.insert(v, depth);
                self.pushed.push(v);
                let mut parts = Vec::new();
                let solver = self.s;
                // Alias-class members can share stored bounds. Expand each
                // identical input once on this active path, before building
                // the recursively coalesced type that is deduplicated below.
                // Bound keys refer to immutable interned graph nodes.
                #[allow(clippy::mutable_key_type)]
                let mut expanded_bounds = HashSet::default();
                if mono {
                    // Not generalized: the types that come to it.
                    for m in self.members(v) {
                        let st = &solver.vars[m.0 as usize];
                        for b in &st.lower {
                            if expanded_bounds.insert(self.bound_key_of(b)) {
                                parts.push(self.go(b, true, depth, env));
                            }
                        }
                        for w in &st.from {
                            parts.push(self.go(&Ty::Var(*w), true, depth, env));
                        }
                    }
                } else {
                    parts.push(Ty::Var(v));
                    for m in self.members(v) {
                        let st = &solver.vars[m.0 as usize];
                        let bounds = if pos { &st.lower } else { &st.upper };
                        for b in bounds {
                            if expanded_bounds.insert(self.bound_key_of(b)) {
                                parts.push(self.go(b, pos, depth, env));
                            }
                        }
                    }
                }
                self.stack.remove(&v);
                let positive = pos || mono;
                if parts.len() <= 2
                    && !parts.iter().any(|t| {
                        matches!(t, Ty::Union(_) if positive)
                            || matches!(t, Ty::Inter(_) if !positive)
                    })
                {
                    if parts.len() == 2 && parts[0] == parts[1] {
                        parts.pop();
                    }
                    let t = if parts.len() == 1 {
                        parts.pop().unwrap()
                    } else if positive {
                        Ty::Union(parts)
                    } else {
                        Ty::Inter(parts)
                    };
                    if self.cycle_generation == generation {
                        self.memo.insert((v, pos, env), t.clone());
                    } else {
                        self.keep_cyclic((v, pos, env), depth, start, &t);
                    }
                    self.clear_logs();
                    return t;
                }
                let mut flat = Vec::new();
                let mut todo: Vec<_> = parts.into_iter().rev().collect();
                // Graph keys hash their immutable pool identity and node ID.
                #[allow(clippy::mutable_key_type)]
                let mut seen = HashSet::default();
                while let Some(t) = todo.pop() {
                    match t {
                        Ty::Union(ms) if positive => todo.extend(ms.into_iter().rev()),
                        Ty::Inter(ms) if !positive => todo.extend(ms.into_iter().rev()),
                        t if seen.insert(t.clone()) => flat.push(t),
                        _ => {}
                    }
                }
                let t = if positive {
                    Ty::Union(flat)
                } else {
                    Ty::Inter(flat)
                };
                if self.cycle_generation == generation {
                    self.memo.insert((v, pos, env), t.clone());
                } else {
                    self.keep_cyclic((v, pos, env), depth, start, &t);
                }
                self.clear_logs();
                t
            }
            Ty::Con(h, values, args) => {
                let vs = self.s.variances(*h, args.len());
                let args = args
                    .iter()
                    .zip(vs)
                    .zip(self.s.rows(*h, args.len()))
                    .map(|((a, v), row)| match v {
                        // Need comparison: in a need, arguments go the other way
                        // round from values.
                        Variance::Co if env => self.go(a, !pos, depth + 1, row != Mode::Value),
                        Variance::Contra if env => self.go(a, pos, depth + 1, row != Mode::Value),
                        Variance::Bi if env => self.go(a, pos, depth + 1, row != Mode::Value),
                        Variance::Co | Variance::Bi => {
                            self.go(a, pos, depth + 1, row != Mode::Value)
                        }
                        Variance::Contra => self.go(a, !pos, depth + 1, row != Mode::Value),
                        Variance::Inv => Ty::Both(
                            Box::new(self.go(a, true, depth + 1, row != Mode::Value)),
                            Box::new(self.go(a, false, depth + 1, row != Mode::Value)),
                        ),
                    })
                    .collect();
                Ty::Con(*h, values.clone(), args)
            }
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: self.go(&f.param, !pos, depth + 1, false),
                labels: f.labels.clone(),
                ret: self.go(&f.ret, pos, depth + 1, false),
                env: self.go(&f.env, pos, depth + 1, true),
            })),
            Ty::Union(ms) => Ty::Union(ms.iter().map(|m| self.go(m, pos, depth, env)).collect()),
            Ty::Inter(ms) => Ty::Inter(ms.iter().map(|m| self.go(m, pos, depth, env)).collect()),
            Ty::Diff(a, h) => Ty::Diff(
                Box::new(self.go(a, pos, depth, env)),
                // A need difference records the supplied value form. Its
                // arguments follow value variance, not required-service
                // variance; the subtracted side reverses polarity. Keep
                // the actual bounds of annotation holes in the provider witness.
                h.iter()
                    .map(|m| {
                        if env {
                            self.handler_witness(m, !pos, depth)
                        } else {
                            self.go(m, pos, depth, false)
                        }
                    })
                    .collect(),
            ),
            Ty::Both(a, b) => Ty::Both(
                Box::new(self.go(a, true, depth, env)),
                Box::new(self.go(b, false, depth, env)),
            ),
            Ty::Never | Ty::Top => t.clone(),
        }
    }
}

/// An argument that does not change, with its bounds as an output and as
/// an input, is shown as one type: the input side, which every value that
/// comes there is in, and which is enough for every use there; when the
/// input side has nothing, the output side.
pub(crate) fn both(t: &Ty) -> Ty {
    match t {
        Ty::Both(a, b) => {
            if is_top(b) {
                both(a)
            } else {
                both(b)
            }
        }
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(both).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(both).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(both).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: both(&f.param),
            labels: f.labels.clone(),
            ret: both(&f.ret),
            env: both(&f.env),
        })),
        Ty::Diff(a, h) => Ty::Diff(Box::new(both(a)), h.iter().map(both).collect()),
        t => t.clone(),
    }
}

// ---- Simplification ----

struct Norm<'s> {
    s: &'s Solver,
    keep: Option<u32>,
    written: bool,
}

/// The occurrences of a variable: how many on each side, and the members
/// it always comes with on each side. The simplification pass only reads
/// these members; borrowing them avoids copying entire neighboring types.
#[derive(Default)]
struct Occ<'a> {
    pos: usize,
    neg: usize,
    pos_with: With<'a>,
    neg_with: With<'a>,
}

/// The groups of the occurrences of a variable on one side, each with the
/// place of the variable in it. The members it always comes with are found
/// only when a step asks for them: most variables are decided by their
/// numbers of occurrences alone, and a group can be large.
#[derive(Default)]
struct With<'a> {
    groups: Vec<(&'a [Ty], usize)>,
    /// An occurrence comes with no member.
    alone: bool,
    any: bool,
}

impl<'a> With<'a> {
    /// The members of every group but the variable's own place, in the
    /// order of the first group; `None` with no occurrence.
    #[allow(
        clippy::expect_used,
        reason = "not yet total: an occurrence has a group"
    )]
    fn members(&self) -> Option<Vec<&'a Ty>> {
        if !self.any {
            return None;
        }
        if self.alone {
            return Some(Vec::new());
        }
        let mut groups = self.groups.iter();
        let (first, i) = groups.next().expect("an occurrence has a group");
        let mut out: Vec<&Ty> = first
            .iter()
            .enumerate()
            .filter(|(j, _)| j != i)
            .map(|(_, x)| x)
            .collect();
        for (group, i) in groups {
            if out.is_empty() {
                break;
            }
            // Graph keys hash their immutable pool identity and node ID.
            #[allow(clippy::mutable_key_type)]
            let set: HashSet<&Ty> = group
                .iter()
                .enumerate()
                .filter(|(j, _)| j != i)
                .map(|(_, x)| x)
                .collect();
            out.retain(|x| set.contains(x));
        }
        Some(out)
    }
}

impl Norm<'_> {
    fn norm(&self, t: Ty) -> Ty {
        match t {
            Ty::Union(ms) => self.union(ms.into_iter().map(|m| self.norm(m)).collect()),
            Ty::Inter(ms) => self.inter(ms.into_iter().map(|m| self.norm(m)).collect()),
            Ty::Diff(a, h) => {
                self.diff(self.norm(*a), h.into_iter().map(|m| self.norm(m)).collect())
            }
            Ty::Con(h, values, args) => {
                let rows = self.s.rows(h, args.len());
                Ty::Con(
                    h,
                    values,
                    args.into_iter()
                        .zip(rows)
                        .map(|(a, row)| match row {
                            Mode::Env => self.services(a),
                            Mode::Row => self.env(a),
                            Mode::Value => self.norm(a),
                        })
                        .collect(),
                )
            }
            Ty::Fn(f) => {
                let f = *f;
                Ty::Fn(Box::new(FnTy {
                    param: self.norm(f.param),
                    labels: f.labels,
                    ret: self.norm(f.ret),
                    env: self.services(f.env),
                }))
            }
            Ty::Both(a, b) => {
                let (a, b) = (self.norm(*a), self.norm(*b));
                if a == b {
                    a
                } else if same_unmarked(&a, &b) {
                    // Equal but for marks: the side with the marks.
                    if b == Ty::Top { a } else { b }
                } else {
                    Ty::Both(Box::new(a), Box::new(b))
                }
            }
            t => t,
        }
    }

    /// An environment: two forms of one type constructor are not put
    /// together, because their arguments must be equal.
    fn env(&self, t: Ty) -> Ty {
        self.env_in(t, false)
    }

    /// A service environment: two forms of one constructor whose
    /// parameters all have a direction are one entry, their value meet
    /// (need variance).
    fn services(&self, t: Ty) -> Ty {
        self.env_in(t, true)
    }

    fn env_in(&self, t: Ty, directed: bool) -> Ty {
        match t {
            Ty::Both(a, b) => {
                let a = self.env_in(*a, directed);
                let b = self.env_in(*b, directed);
                self.norm(Ty::Both(Box::new(a), Box::new(b)))
            }
            Ty::Diff(a, hs) => self.diff(
                self.env_in(*a, directed),
                hs.into_iter().map(|h| self.norm(h)).collect(),
            ),
            Ty::Union(ms) => {
                let mut flat = Vec::new();
                super::solve::flatten_union(&ms, &mut flat);
                let ms: Vec<Ty> = flat.into_iter().map(|m| self.norm(m)).collect();
                let ms = if directed { self.meet_forms(ms) } else { ms };
                self.union_in(ms, true)
            }
            t => self.norm(t),
        }
    }

    /// Members with one constructor and equal value sets, put together by
    /// value intersection. The solver has checked invariant arguments.
    fn meet_forms(&self, ms: Vec<Ty>) -> Vec<Ty> {
        let mut out: Vec<Ty> = Vec::new();
        // A merge preserves this key: its constructor stays the same and
        // intersecting equal value sets leaves the value set unchanged.
        // Keep the first position, and merge duplicates in input order.
        let mut by_form = HashMap::default();
        for m in ms {
            if let Some(head) = m.head() {
                let key = (head, m.values().clone());
                match by_form.entry(key) {
                    std::collections::hash_map::Entry::Occupied(entry) => {
                        let i = *entry.get();
                        let old = std::mem::replace(&mut out[i], Ty::Never);
                        out[i] = self.merge(old, m, false);
                        continue;
                    }
                    std::collections::hash_map::Entry::Vacant(entry) => {
                        entry.insert(out.len());
                    }
                }
            }
            out.push(m);
        }
        out
    }

    fn union(&self, ms: Vec<Ty>) -> Ty {
        self.union_in(ms, false)
    }

    #[allow(
        clippy::unwrap_used,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    fn union_in(&self, ms: Vec<Ty>, env: bool) -> Ty {
        let mut flat = Vec::new();
        super::solve::flatten_union(&ms, &mut flat);
        if !env {
            flat = super::solve::join_literals(flat);
        }
        let mut out: Vec<Ty> = Vec::new();
        // Equal members have the same head. Keep the original order within
        // each head, including distinct invariant service instantiations.
        let mut by_head: HashMap<Option<Head>, Vec<usize>> = HashMap::default();
        // Only the first member of a head is ever merged into; the members
        // after it stay as they are, so they are found again by hash.
        #[allow(clippy::mutable_key_type)]
        let mut later: HashSet<Ty> = HashSet::default();
        for m in flat {
            let head = m.head();
            let positions = by_head.entry(head).or_default();
            if m == Ty::Never
                || positions.first().is_some_and(|&i| out[i] == m)
                || (positions.len() > 1 && later.contains(&m))
            {
                continue;
            }
            if is_top(&m) {
                return Ty::Top;
            }
            match head.and_then(|_| positions.first().copied()) {
                Some(i) if !env => {
                    let old = std::mem::replace(&mut out[i], Ty::Never);
                    out[i] = self.merge(old, m, true);
                }
                _ => {
                    if !positions.is_empty() {
                        later.insert(m.clone());
                    }
                    positions.push(out.len());
                    out.push(m);
                }
            }
        }
        // `a | a - H` is `a`, and `a | a & T` is `a`.
        drop_absorbed(&mut out, |m, member| match m {
            Ty::Diff(a, _) => member(a),
            Ty::Inter(xs) => xs.iter().any(member),
            _ => false,
        });
        // `T | r - T`, where `r` has no effect and `T` has every value of
        // its type constructor, is every value.
        if out.iter().any(|m| match m {
            Ty::Diff(a, h) => {
                is_top(a)
                    && h.iter().all(|x| {
                        out.iter().any(|u| {
                            u.head() == x.head() && self.full(u) && x.values().subset(u.values())
                        })
                    })
            }
            _ => false,
        }) {
            return Ty::Top;
        }
        if env {
            out.sort_by_cached_key(|t| match t.head() {
                Some(Head::Named(crate::hir::TypeRef::Custom(id))) => (
                    1,
                    self.s
                        .type_names
                        .get(id.0 as usize)
                        .cloned()
                        .unwrap_or_default(),
                ),
                Some(Head::Named(crate::hir::TypeRef::Builtin(b))) => (1, b.name().to_string()),
                Some(_) => (2, String::new()),
                None => (0, String::new()),
            });
            // Each variable with the place where it is first found.
            let mut ranks: HashMap<V, usize> = HashMap::default();
            for member in out.iter().filter(|m| m.head().is_some()) {
                visit(member, &mut |t| {
                    if let Ty::Var(v) = t {
                        let next = ranks.len();
                        ranks.entry(*v).or_insert(next);
                    }
                });
            }
            out.sort_by_key(|t| match t {
                Ty::Var(v) => (0, ranks.get(v).copied().unwrap_or(usize::MAX)),
                t if t.head().is_none() => (0, usize::MAX),
                _ => (1, 0),
            });
        }
        match out.len() {
            0 => Ty::Never,
            1 => out.pop().unwrap(),
            _ => Ty::Union(out),
        }
    }

    /// `t` has every value of its type constructor.
    fn full(&self, t: &Ty) -> bool {
        match t {
            Ty::Con(h, _, args) => {
                let vs = self.s.variances(*h, args.len());
                args.iter().zip(vs).all(|(a, v)| match v {
                    Variance::Co => is_top(a),
                    Variance::Contra => *a == Ty::Never,
                    Variance::Bi => true,
                    Variance::Inv => false,
                })
            }
            Ty::Fn(f) => f.param == Ty::Never && [&f.ret, &f.env].iter().all(|x| is_top(x)),
            _ => false,
        }
    }

    #[allow(
        clippy::unwrap_used,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    fn inter(&self, ms: Vec<Ty>) -> Ty {
        let mut flat = Vec::new();
        for m in ms {
            match m {
                Ty::Inter(xs) => flat.extend(xs),
                m => flat.push(m),
            }
        }
        // `{ A | B } & C` is `A & C | B & C`, for unions of types
        // with type constructors.
        let (unions, rest): (Vec<Ty>, Vec<Ty>) =
            flat.into_iter().partition(|m| matches!(m, Ty::Union(_)));
        let conc: Vec<Ty> = rest
            .iter()
            .filter(|m| m.head().is_some())
            .cloned()
            .collect();
        let headed = |u: &Ty| match u {
            Ty::Union(xs) => xs.iter().all(|x| x.head().is_some()),
            _ => false,
        };
        let combos: usize = unions
            .iter()
            .map(|u| match u {
                Ty::Union(xs) => xs.len(),
                _ => 1,
            })
            .product();
        if (unions.len() >= 2 || (unions.len() == 1 && !conc.is_empty()))
            && unions.iter().all(headed)
            && combos <= 64
        {
            let mut alts: Vec<Vec<Ty>> = vec![conc];
            for u in &unions {
                let Ty::Union(xs) = u else { continue };
                alts = alts
                    .into_iter()
                    .flat_map(|a| {
                        xs.iter().map(move |x| {
                            let mut a = a.clone();
                            a.push(x.clone());
                            a
                        })
                    })
                    .collect();
            }
            let joined = self.union(alts.into_iter().map(|a| self.inter(a)).collect());
            let mut ms: Vec<Ty> = rest.into_iter().filter(|m| m.head().is_none()).collect();
            if ms.is_empty() {
                return joined;
            }
            ms.push(joined);
            return self.inter(ms);
        }
        let flat: Vec<Ty> = rest.into_iter().chain(unions).collect();
        let mut out: Vec<Ty> = Vec::new();
        // At most one member has a head; the others are kept in `others`
        // too, so that a member is found again without a pass over all.
        let mut headed: Option<usize> = None;
        // Graph keys hash their immutable pool identity and node ID.
        #[allow(clippy::mutable_key_type)]
        let mut others: HashSet<Ty> = HashSet::default();
        for m in flat {
            let again = match m.head() {
                Some(_) => headed.is_some_and(|i| out[i] == m),
                None => others.contains(&m),
            };
            if is_top(&m) || again {
                continue;
            }
            if m == Ty::Never {
                return Ty::Never;
            }
            match m.head() {
                Some(h) => match headed {
                    Some(i) if out[i].head() == Some(h) => {
                        let old = std::mem::replace(&mut out[i], Ty::Never);
                        out[i] = self.merge(old, m, false);
                        if out[i] == Ty::Never {
                            return Ty::Never;
                        }
                    }
                    Some(_) => return Ty::Never,
                    None => {
                        headed = Some(out.len());
                        out.push(m);
                    }
                },
                None => {
                    others.insert(m.clone());
                    out.push(m);
                }
            }
        }
        // `a & { a | T }` is `a`.
        drop_absorbed(&mut out, |m, member| match m {
            Ty::Union(xs) => xs.iter().any(member),
            _ => false,
        });
        match out.len() {
            0 => Ty::Top,
            1 => out.pop().unwrap(),
            _ => Ty::Inter(out),
        }
    }

    fn diff(&self, a: Ty, h: Vec<Ty>) -> Ty {
        let mut hs = Vec::new();
        super::solve::flatten_union(&h, &mut hs);
        hs.retain(|m| *m != Ty::Never);
        if hs.is_empty() {
            return a;
        }
        match a {
            Ty::Never => Ty::Never,
            Ty::Union(ms) => self.union(ms.into_iter().map(|m| self.diff(m, hs.clone())).collect()),
            Ty::Con(..) if a.scalar().is_some() => {
                let sets: Vec<_> = hs
                    .iter()
                    .filter(|m| m.head() == a.head())
                    .map(|m| m.values().clone())
                    .collect();
                if sets.is_empty() {
                    a
                } else {
                    a.with_values(a.values().minus(&super::lits::ValueSet::join_all(&sets)))
                }
            }
            Ty::Con(..) | Ty::Fn(_) => {
                if hs.iter().any(|m| m.head() == a.head()) {
                    Ty::Never
                } else {
                    a
                }
            }
            Ty::Diff(b, mut h0) => {
                // A member with a type constructor that is not Int or
                // String takes out every value of that constructor, so a
                // second one with the same constructor takes out nothing.
                for m in hs {
                    if !h0.contains(&m)
                        && (m.scalar().is_some()
                            || m.head().is_none()
                            || !h0.iter().any(|x| x.head() == m.head()))
                    {
                        h0.push(m);
                    }
                }
                Ty::Diff(b, h0)
            }
            a => Ty::Diff(Box::new(a), hs),
        }
    }

    fn merge(&self, a: Ty, b: Ty, union: bool) -> Ty {
        let pick = |x: Ty, y: Ty, v: Variance| match (v, union) {
            (Variance::Co | Variance::Bi, true) | (Variance::Contra, false) => {
                self.union(vec![x, y])
            }
            (Variance::Co | Variance::Bi, false) | (Variance::Contra, true) => {
                self.inter(vec![x, y])
            }
            (Variance::Inv, _) => x,
        };
        match (a, b) {
            (Ty::Con(h, values, xs), Ty::Con(_, other, ys)) if xs.len() == ys.len() => {
                let values = if union {
                    values.union(&other)
                } else {
                    let Some(values) = values.meet(&other) else {
                        return Ty::Never;
                    };
                    values
                };
                let vs = self.s.variances(h, xs.len());
                Ty::Con(
                    h,
                    values,
                    xs.into_iter()
                        .zip(ys)
                        .zip(vs)
                        .map(|((x, y), v)| pick(x, y, v))
                        .collect(),
                )
            }
            (Ty::Fn(f), Ty::Fn(g)) => {
                let (f, g) = (*f, *g);
                let labels = f
                    .labels
                    .iter()
                    .zip(&g.labels)
                    .map(|(l1, l2)| if l1 == l2 { l1.clone() } else { None })
                    .collect();
                Ty::Fn(Box::new(FnTy {
                    param: pick(f.param, g.param, Variance::Contra),
                    labels,
                    ret: pick(f.ret, g.ret, Variance::Co),
                    env: if union {
                        self.services(Ty::Union(vec![f.env, g.env]))
                    } else {
                        pick(f.env, g.env, Variance::Co)
                    },
                }))
            }
            (a, _) => a,
        }
    }

    /// The next variables to replace, and what each is replaced by: the
    /// first variable that a rule takes out of the type, in the order the
    /// variables are written. After a variable that is only dropped from
    /// the groups it is in (a union or intersection that keeps at least two
    /// members), the decisions for the variables after it are unchanged:
    /// their numbers of occurrences stay, and only the dropped variable
    /// leaves the members they come with. Those decisions are taken in the
    /// same pass, while each is such a drop; else a variable that comes with
    /// many others (as in a recursive match over many constructors) would
    /// need a pass over the whole type for each of them.
    #[allow(clippy::expect_used, reason = "not yet total: a dropped variable")]
    fn steps(&self, t: &Ty) -> Vec<(V, Ty)> {
        let mut occ: HashMap<V, Occ> = HashMap::default();
        let mut order = Vec::new();
        self.walk(t, true, &mut occ, &mut order, false);
        if order.is_empty() {
            return Vec::new();
        }
        // A handler's arguments constrain input variables even when a
        // result annotation hides that relation. Do not turn an otherwise
        // output-only row into an input merely because it excludes itself.
        let mut handler_inputs = Vec::new();
        visit(t, &mut |part| {
            if let Ty::Diff(a, hs) = part
                && self.s.is_row(a)
            {
                for h in hs {
                    visit(h, &mut |x| {
                        if let Ty::Var(v) = x
                            && occ.get(v).is_some_and(|o| o.neg > 0 && o.pos == 0)
                        {
                            handler_inputs.push(*v);
                        }
                    });
                }
            }
        });
        for v in handler_inputs {
            record(&mut occ, &mut order, v, true, None);
        }
        let mut out = Vec::new();
        // Graph keys hash their immutable pool identity and node ID.
        #[allow(clippy::mutable_key_type)]
        let mut dropped: HashSet<Ty> = HashSet::default();
        // The positions dropped from each group, by its address. Invariant
        // traversal may visit the same position more than once.
        let mut shrunk: HashMap<usize, HashSet<usize>> = HashMap::default();
        for v in &order {
            let Some((v, by)) = self.decide(*v, &occ[v], &dropped) else {
                continue;
            };
            let o = &occ[&v];
            let with = match by {
                Ty::Top if o.pos == 0 => Some(&o.neg_with),
                Ty::Never if o.neg == 0 => Some(&o.pos_with),
                _ => None,
            };
            let drop = with.is_some_and(|w| {
                !w.alone
                    && w.groups.iter().all(|(g, _)| {
                        g.len()
                            - shrunk
                                .get(&(g.as_ptr() as usize))
                                .map_or(0, |removed| removed.len())
                            > 2
                    })
            });
            if !drop {
                // An extremum replacing a variable that occurs once, by
                // itself, introduces no variable or companion dependency.
                // These substitutions commute: do consecutive
                // independent steps together, before normalizing again.
                // Keep the original barrier for naming, shared variables,
                // and members of nontrivial unions/intersections.
                let independent = matches!(by, Ty::Top | Ty::Never)
                    && o.pos + o.neg == 1
                    && with.is_some_and(|w| {
                        !w.alone && w.groups.iter().all(|(group, _)| group.len() == 1)
                    });
                if independent {
                    out.push((v, by));
                    continue;
                }
                if out.is_empty() {
                    out.push((v, by));
                }
                break;
            }
            for (g, i) in &with.expect("a dropped variable").groups {
                shrunk.entry(g.as_ptr() as usize).or_default().insert(*i);
            }
            dropped.insert(Ty::Var(v));
            out.push((v, by));
        }
        out
    }

    /// The step of a rule for `v`, whose occurrences are `o`; the variables
    /// of `dropped` are taken out of the members it comes with.
    #[allow(clippy::mutable_key_type)]
    fn decide(&self, v: V, o: &Occ, dropped: &HashSet<Ty>) -> Option<(V, Ty)> {
        #[allow(clippy::mutable_key_type)]
        fn kept<'a>(w: &With<'a>, dropped: &HashSet<Ty>) -> Option<Vec<&'a Ty>> {
            w.members()
                .map(|ms| ms.into_iter().filter(|m| !dropped.contains(*m)).collect())
        }
        if rigid(self.s, self.keep, v) {
            return None;
        }
        let named = self.named(v);
        if !named && o.neg == 0 {
            return Some((v, Ty::Never));
        }
        if !named && o.pos == 0 {
            return Some((v, Ty::Top));
        }
        if o.pos == 0 || o.neg == 0 {
            // A written variable on one side only has no effect; when it
            // always comes with a variable that is not written, that
            // variable takes its name.
            let with = if o.pos == 0 { &o.neg_with } else { &o.pos_with };
            if let Some(Ty::Var(w)) = kept(with, dropped)
                .into_iter()
                .flatten()
                .find(|w| matches!(w, Ty::Var(x) if !self.named(*x)))
            {
                return Some((*w, Ty::Var(v)));
            }
            // A variable on one side only has no effect, also a
            // written one, but not in a declared type.
            if !self.written {
                return Some((v, if o.neg == 0 { Ty::Never } else { Ty::Top }));
            }
            return None;
        }
        let (pw, nw) = (
            kept(&o.pos_with, dropped).unwrap_or_default(),
            kept(&o.neg_with, dropped).unwrap_or_default(),
        );
        // Graph keys hash their immutable pool identity and node ID.
        #[allow(clippy::mutable_key_type)]
        let in_nw: Option<HashSet<&Ty>> = (nw.len() > 8).then(|| nw.iter().copied().collect());
        let both_sides = |w: &&Ty| match &in_nw {
            Some(set) => set.contains(*w),
            None => nw.contains(w),
        };
        for w in pw.iter().filter(|w| both_sides(w)) {
            match w {
                Ty::Var(x) if *x == v => {}
                Ty::Var(x) if named && !self.named(*x) => return Some((*x, Ty::Var(v))),
                Ty::Var(_) => return Some((v, (**w).clone())),
                _ if !mentions(w, v) => return Some((v, (**w).clone())),
                _ => {}
            }
        }
        None
    }

    fn named(&self, v: V) -> bool {
        rigid(self.s, self.keep, v)
            || self
                .s
                .vars
                .get(v.0 as usize)
                .is_some_and(|s| s.name.is_some())
    }

    /// Invariant arguments count on both sides, even
    /// when normalization has collapsed their equal `Both` forms. Need
    /// arguments follow reverse value direction, as coalescing does.
    fn walk<'a>(
        &self,
        t: &'a Ty,
        pos: bool,
        occ: &mut HashMap<V, Occ<'a>>,
        order: &mut Vec<V>,
        env: bool,
    ) {
        // Only a union in an output place and an intersection in an input
        // place say that a variable comes with the other members.
        // This walk only reads the group. Cloning the enclosing tree at
        // each recursive step costs quadratic work on nested types.
        let (group, together): (&[Ty], bool) = match t {
            Ty::Union(ms) => (ms, pos),
            Ty::Inter(ms) => (ms, !pos),
            _ => (std::slice::from_ref(t), true),
        };
        for (i, m) in group.iter().enumerate() {
            match m {
                Ty::Var(v) => {
                    record(occ, order, *v, pos, together.then_some((group, i)));
                }
                Ty::Union(_) | Ty::Inter(_) => self.walk(m, pos, occ, order, env),
                // Only the type constructors of `H` matter in `A - H`,
                // so the variables in `H` are not counted.
                Ty::Diff(a, _) => match &**a {
                    Ty::Var(v) => record(occ, order, *v, pos, None),
                    a => self.walk(a, pos, occ, order, env),
                },
                Ty::Con(h, _, args) => {
                    let vs = self.s.variances(*h, args.len());
                    for ((a, v), row) in args.iter().zip(vs).zip(self.s.rows(*h, args.len())) {
                        match v {
                            Variance::Inv => {
                                self.walk(a, true, occ, order, row != Mode::Value);
                                self.walk(a, false, occ, order, row != Mode::Value);
                            }
                            Variance::Co if env => {
                                self.walk(a, !pos, occ, order, row != Mode::Value)
                            }
                            Variance::Contra | Variance::Bi if env => {
                                self.walk(a, pos, occ, order, row != Mode::Value)
                            }
                            Variance::Contra => self.walk(a, !pos, occ, order, row != Mode::Value),
                            _ => self.walk(a, pos, occ, order, row != Mode::Value),
                        }
                    }
                }
                Ty::Fn(f) => {
                    self.walk(&f.param, !pos, occ, order, false);
                    self.walk(&f.ret, pos, occ, order, false);
                    self.walk(&f.env, pos, occ, order, true);
                }
                Ty::Both(a, b) => {
                    self.walk(a, true, occ, order, false);
                    self.walk(b, false, occ, order, false);
                }
                Ty::Never | Ty::Top => {}
            }
        }
    }
}

fn record<'a>(
    occ: &mut HashMap<V, Occ<'a>>,
    order: &mut Vec<V>,
    v: V,
    pos: bool,
    group: Option<(&'a [Ty], usize)>,
) {
    let o = occ.entry(v).or_insert_with(|| {
        order.push(v);
        Occ::default()
    });
    let (n, with) = if pos {
        (&mut o.pos, &mut o.pos_with)
    } else {
        (&mut o.neg, &mut o.neg_with)
    };
    *n += 1;
    with.any = true;
    match group {
        Some(g) => with.groups.push(g),
        None => with.alone = true,
    }
}

/// Takes out of `out` each member that `absorbed` finds absorbed by a member
/// of `out` as it was before any was taken out. The members are looked up
/// by hash, and only when some member could be absorbed at all.
fn drop_absorbed(out: &mut Vec<Ty>, absorbed: impl Fn(&Ty, &dyn Fn(&Ty) -> bool) -> bool) {
    if !out.iter().any(|m| absorbed(m, &|_| true)) {
        return;
    }
    // Graph keys hash their immutable pool identity and node ID.
    #[allow(clippy::mutable_key_type)]
    let before: HashSet<Ty> = out.iter().cloned().collect();
    out.retain(|m| !absorbed(m, &|x| before.contains(x)));
}

fn mentions(t: &Ty, v: V) -> bool {
    let mut found = false;
    visit(t, &mut |x| found |= *x == Ty::Var(v));
    found
}

fn visit(t: &Ty, f: &mut dyn FnMut(&Ty)) {
    f(t);
    match t {
        Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => xs.iter().for_each(|x| visit(x, f)),
        Ty::Fn(g) => {
            visit(&g.param, f);
            [&g.ret, &g.env].into_iter().for_each(|x| visit(x, f));
        }
        Ty::Diff(a, h) => {
            visit(a, f);
            h.iter().for_each(|x| visit(x, f));
        }
        Ty::Both(a, b) => {
            visit(a, f);
            visit(b, f);
        }
        _ => {}
    }
}

/// `t` with each variable of `steps` replaced by its type.
fn replace_all(t: &Ty, steps: &[(V, Ty)]) -> Ty {
    match steps {
        [(v, by)] => replace(t, *v, by),
        _ => {
            let map: HashMap<V, &Ty> = steps.iter().map(|(v, by)| (*v, by)).collect();
            replace_map(t, &map)
        }
    }
}

fn replace_map(t: &Ty, map: &HashMap<V, &Ty>) -> Ty {
    let r = |x: &Ty| replace_map(x, map);
    match t {
        Ty::Var(x) => map.get(x).map_or_else(|| t.clone(), |by| (*by).clone()),
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(r).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(r).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(r).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: r(&f.param),
            labels: f.labels.clone(),
            ret: r(&f.ret),
            env: r(&f.env),
        })),
        Ty::Diff(a, h) => Ty::Diff(Box::new(r(a)), h.iter().map(r).collect()),
        Ty::Both(a, b) => Ty::Both(Box::new(r(a)), Box::new(r(b))),
        t => t.clone(),
    }
}

/// `t` with the variable `v` replaced by `by`.
fn replace(t: &Ty, v: V, by: &Ty) -> Ty {
    let r = |x: &Ty| replace(x, v, by);
    match t {
        Ty::Var(x) if *x == v => by.clone(),
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(r).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(r).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(r).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: r(&f.param),
            labels: f.labels.clone(),
            ret: r(&f.ret),
            env: r(&f.env),
        })),
        Ty::Diff(a, h) => Ty::Diff(Box::new(r(a)), h.iter().map(r).collect()),
        Ty::Both(a, b) => Ty::Both(Box::new(r(a)), Box::new(r(b))),
        t => t.clone(),
    }
}

// ---- Names and text ----

#[derive(Clone, Copy, PartialEq, Eq)]
enum Role {
    Value,
    Env,
}

struct Namer {
    names: HashMap<V, String>,
    taken: HashSet<String>,
}

impl Namer {
    fn new(s: &Solver) -> Namer {
        let taken = s
            .type_names
            .iter()
            .filter(|n| !n.contains('.'))
            .cloned()
            .chain(
                crate::hir::BuiltinType::ALL
                    .into_iter()
                    .map(|b| b.name().to_string()),
            )
            .collect();
        Namer {
            names: HashMap::default(),
            taken,
        }
    }

    fn show(mut self, s: &Solver, t: &Ty) -> ShownType {
        let t = prepare(s, t, &mut HashMap::default());
        let t = hide_implicit_needs(&t, &s.hidden_needs);
        self.assign(&t);
        self.tree(&t)
    }

    /// A name for each variable of `t` (made by [`prepare`]) that has none.
    fn assign(&mut self, t: &Ty) {
        let mut order = Vec::new();
        roles(t, Role::Value, &mut order);
        for (v, role) in &order {
            if self.names.contains_key(v) {
                continue;
            }
            let n = self.fresh(*role);
            self.names.insert(*v, n);
        }
    }

    fn tree(&self, t: &Ty) -> ShownType {
        tree(t, &mut |v| {
            self.names.get(&v).cloned().unwrap_or_else(|| "_".into())
        })
    }

    #[allow(
        clippy::unreachable,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    fn fresh(&mut self, role: Role) -> String {
        let candidates: Box<dyn Iterator<Item = String>> = match role {
            Role::Env => {
                Box::new(std::iter::once("N".to_string()).chain((2..).map(|i| format!("N{i}"))))
            }
            Role::Value => Box::new(
                ('A'..='Z')
                    .filter(|c| *c != 'E' && *c != 'N')
                    .map(String::from)
                    .chain((2..).flat_map(|i| {
                        ('A'..='Z')
                            .filter(|c| *c != 'E' && *c != 'N')
                            .map(move |c| format!("{c}{i}"))
                    })),
            ),
        };
        for c in candidates {
            if self.taken.insert(c.clone()) {
                return c;
            }
        }
        unreachable!()
    }
}

/// `t` as its variables are named: `Top` is a variable that has no effect,
/// and each gets its own variable, so its own name. The variable of a mark
/// (which is `Top`) is in `origin` with the variable that the mark is of.
fn prepare(s: &Solver, t: &Ty, origin: &mut HashMap<V, V>) -> Ty {
    let mut next = u32::MAX;
    fold_aliases(s, &tops(&holes(&both(t)), &mut next, origin))
}

/// A declared alias whose expansion is a union of members with distinct
/// type constructors (`Option(A) = Some(A) | None`). A shown union that is
/// exactly such an expansion is shown by the alias's name.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct AliasFold {
    id: crate::hir::TypeId,
    params: usize,
    /// The members, with the parameters as the variables `V(0)`, `V(1)`, ….
    members: Vec<Ty>,
}

impl AliasFold {
    pub(super) fn new(
        id: crate::hir::TypeId,
        template: &super::alias::Template,
    ) -> Option<AliasFold> {
        if template.slots != template.params {
            return None;
        }
        let Ty::Union(ms) = &template.ty else {
            return None;
        };
        let mut members = Vec::new();
        super::solve::flatten_union(ms, &mut members);
        if members.len() < 2 {
            return None;
        }
        let mut heads = HashSet::default();
        for m in &members {
            if !matches!(m, Ty::Con(..)) || !heads.insert(m.head()) {
                return None;
            }
        }
        let mut used = HashSet::default();
        for m in &members {
            visit(m, &mut |t| {
                if let Ty::Var(v) = t {
                    used.insert(*v);
                }
            });
        }
        (0..template.params)
            .all(|i| used.contains(&V(i as u32)))
            .then_some(AliasFold {
                id,
                params: template.params,
                members,
            })
    }

    /// The number of members of the expansion.
    pub(crate) fn len(&self) -> usize {
        self.members.len()
    }

    /// Whether every member is a type defined in a program (a labelled
    /// type, not a built-in one).
    pub(crate) fn all_defined(&self) -> bool {
        self.members.iter().all(|m| {
            matches!(
                m.head(),
                Some(super::Head::Named(crate::hir::TypeRef::Custom(_)))
            )
        })
    }

    /// The members with the alias's parameters replaced by `args`.
    pub(crate) fn members_with(&self, args: &[Ty]) -> Vec<Ty> {
        self.members
            .iter()
            .map(|m| super::alias::map_vars(m, &mut |v| args[v.0 as usize].clone()))
            .collect()
    }

    /// The number of parameters of the alias.
    pub(crate) fn params(&self) -> usize {
        self.params
    }

    /// Whether a member of the expansion has the type constructor `h`.
    pub(crate) fn has_head(&self, h: super::Head) -> bool {
        self.members.iter().any(|m| m.head() == Some(h))
    }

    /// The arguments of the alias, and the positions in `ms` of its
    /// members, when `ms` contains exactly its expansion (and maybe more).
    fn fit(&self, ms: &[Ty]) -> Option<(Vec<Ty>, Vec<usize>)> {
        if ms.len() < self.members.len() {
            return None;
        }
        let mut args = vec![None; self.params];
        let mut at = Vec::new();
        for p in &self.members {
            let i = ms.iter().position(|m| m.head() == p.head())?;
            if !fit_pattern(p, &ms[i], &mut args) {
                return None;
            }
            at.push(i);
        }
        Some((args.into_iter().collect::<Option<_>>()?, at))
    }
}

/// Matches a member of an alias expansion, whose variables are the
/// alias's parameters, with a shown member.
fn fit_pattern(p: &Ty, t: &Ty, args: &mut [Option<Ty>]) -> bool {
    match (p, t) {
        (Ty::Var(v), _) => match &args[v.0 as usize] {
            Some(old) => old == t,
            None => {
                args[v.0 as usize] = Some(t.clone());
                true
            }
        },
        (Ty::Con(h, a, xs), Ty::Con(g, b, ys)) => {
            h == g
                && a == b
                && xs.len() == ys.len()
                && xs.iter().zip(ys).all(|(x, y)| fit_pattern(x, y, args))
        }
        (Ty::Fn(f), Ty::Fn(g)) => {
            f.labels == g.labels
                && fit_pattern(&f.param, &g.param, args)
                && fit_pattern(&f.ret, &g.ret, args)
                && fit_pattern(&f.env, &g.env, args)
        }
        _ => {
            let mut has_var = false;
            visit(p, &mut |x| has_var |= matches!(x, Ty::Var(_)));
            !has_var && p == t
        }
    }
}

/// `t` with each union that is exactly the expansion of a declared alias
/// in scope shown by the alias's name. When several aliases fit, the one
/// whose name needs no module comes first, then the shortest name.
fn fold_aliases(s: &Solver, t: &Ty) -> Ty {
    if s.alias_folds.is_empty() {
        return t.clone();
    }
    fold_in(s, t)
}

fn fold_in(s: &Solver, t: &Ty) -> Ty {
    let go = |x: &Ty| fold_in(s, x);
    match t {
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: go(&f.env),
        })),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(go).collect()),
        Ty::Diff(a, h) => Ty::Diff(Box::new(go(a)), h.clone()),
        Ty::Both(a, b) => Ty::Both(Box::new(go(a)), Box::new(go(b))),
        Ty::Union(xs) => {
            let mut xs: Vec<Ty> = xs.iter().map(go).collect();
            let name =
                |id: crate::hir::TypeId| s.type_names.get(id.0 as usize).map_or("", String::as_str);
            // Each time, the alias with the most members whose expansion is
            // part of the union takes their place, so the result does not
            // depend on how the union was put together: `String | True |
            // False` is `String | Bool`.
            loop {
                let best = s
                    .alias_folds
                    .iter()
                    // A name with a module path is not in scope.
                    .filter(|f| !name(f.id).is_empty() && !name(f.id).contains('/'))
                    .filter_map(|f| f.fit(&xs).map(|(args, at)| (f.id, args, at)))
                    .min_by_key(|(id, _, at)| {
                        (
                            std::cmp::Reverse(at.len()),
                            name(*id).contains('.'),
                            name(*id).len(),
                            id.0,
                        )
                    });
                let Some((id, args, mut at)) = best else {
                    break;
                };
                let folded = Ty::named(crate::hir::TypeRef::Custom(id), args);
                if at.len() == xs.len() {
                    return folded;
                }
                at.sort_unstable();
                let first = at[0];
                for i in at.into_iter().rev() {
                    xs.remove(i);
                }
                xs.insert(first, folded);
            }
            Ty::Union(xs)
        }
        Ty::Var(_) | Ty::Never | Ty::Top => t.clone(),
    }
}

fn tops(t: &Ty, next: &mut u32, origin: &mut HashMap<V, V>) -> Ty {
    let mut go = |x: &Ty| tops(x, next, origin);
    match t {
        Ty::Top => {
            *next -= 1;
            Ty::Var(V(*next))
        }
        Ty::Var(m) if m.0 >= MARK => {
            *next -= 1;
            origin.insert(V(*next), V(m.0 - MARK));
            Ty::Var(V(*next))
        }
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(go).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(go).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: go(&f.env),
        })),
        // A part of `H` with no effect is written `_`.
        Ty::Diff(a, h) => Ty::Diff(Box::new(go(a)), h.clone()),
        Ty::Both(a, b) => {
            let a = go(a);
            Ty::Both(Box::new(a), Box::new(go(b)))
        }
        t => t.clone(),
    }
}

/// The variables in the order they are written, each with the part of a
/// function type it is first a member of.
fn roles(t: &Ty, role: Role, out: &mut Vec<(V, Role)>) {
    match t {
        Ty::Var(v) => {
            if !out.iter().any(|x| x.0 == *v) {
                out.push((*v, role));
            }
        }
        Ty::Union(xs) | Ty::Inter(xs) => xs.iter().for_each(|x| roles(x, role, out)),
        Ty::Diff(a, h) => {
            roles(a, role, out);
            h.iter().for_each(|x| roles(x, Role::Value, out));
        }
        Ty::Con(_, _, xs) => xs.iter().for_each(|x| roles(x, Role::Value, out)),
        Ty::Fn(f) => {
            roles(&f.param, Role::Value, out);
            roles(&f.ret, Role::Value, out);
            roles(&f.env, Role::Env, out);
        }
        Ty::Both(a, b) => {
            roles(a, role, out);
            roles(b, role, out);
        }
        Ty::Never | Ty::Top => {}
    }
}

/// The tree of a shown type: `Both` is its side that is shown, `Top` is
/// `_`, and each variable has the name that `name` gives it.
pub(crate) fn tree(t: &Ty, name: &mut dyn FnMut(V) -> String) -> ShownType {
    tree_with(t, &mut |v| ShownType::Var(name(v)))
}

#[allow(
    clippy::expect_used,
    clippy::unwrap_used,
    reason = "not yet total: canonical integer"
)]
pub(crate) fn tree_with(t: &Ty, name: &mut dyn FnMut(V) -> ShownType) -> ShownType {
    let all = |xs: &[Ty], name: &mut dyn FnMut(V) -> ShownType| -> Vec<ShownType> {
        xs.iter().map(|x| tree_with(x, name)).collect()
    };
    match t {
        Ty::Var(v) => name(*v),
        Ty::Never => ShownType::Never,
        Ty::Top => ShownType::Hole,
        Ty::Con(Head::Named(r), values, _) if !values.is_all() => {
            let mut items: Vec<_> = values.items().map(|v| v.to_string()).collect();
            if *r == crate::hir::TypeRef::Builtin(crate::hir::BuiltinType::Int) {
                items.sort_by_cached_key(|v| {
                    v.parse::<num_bigint::BigInt>().expect("canonical integer")
                });
            }
            let items: Vec<_> = items
                .into_iter()
                .map(|v| {
                    ShownType::Lit(
                        if *r == crate::hir::TypeRef::Builtin(crate::hir::BuiltinType::String) {
                            ilang_syntax::print::string_literal(&v)
                        } else {
                            v
                        },
                    )
                })
                .collect();
            if values.is_finite() {
                if items.len() == 1 {
                    items.into_iter().next().unwrap()
                } else {
                    ShownType::Union(items)
                }
            } else {
                ShownType::Diff(Box::new(ShownType::Named(*r, Vec::new())), items)
            }
        }
        Ty::Con(Head::Named(r), _, args) => ShownType::Named(*r, all(args, name)),
        Ty::Con(Head::Shape(shape), _, parts) if shape.has_labels() => {
            ShownType::Record(shape.keys(), all(parts, name))
        }
        Ty::Con(_, _, parts) => ShownType::Tuple(all(parts, name)),
        Ty::Fn(f) => {
            // A parameter that is not data of one shape is
            // shown as a group: `{ Never } -> A`.
            let (params, group) = match f.parts() {
                Some(parts) => {
                    // A label of the shape is part of the type; the other
                    // labels are the written parameter names.
                    let keys = match &f.param {
                        Ty::Con(Head::Shape(shape), _, _) if shape.has_labels() => shape.keys(),
                        _ => vec![None; parts.len()],
                    };
                    (
                        parts
                            .iter()
                            .enumerate()
                            .map(|(i, p)| (keys[i].clone(), tree_with(p, name)))
                            .collect(),
                        false,
                    )
                }
                None => (vec![(None, tree_with(&f.param, name))], true),
            };
            let ret = tree_with(&f.ret, name);
            let err = None;
            let env = (f.env != Ty::Never).then(|| tree_with(&f.env, name));
            ShownType::Fn(Box::new(ShownFn {
                params,
                group,
                ret,
                err,
                env,
            }))
        }
        Ty::Union(ms) => ShownType::Union(flat_shown(all(ms, name))),
        Ty::Inter(ms) => ShownType::Inter(all(ms, name)),
        Ty::Diff(a, h) => ShownType::Diff(Box::new(tree_with(a, name)), flat_shown(all(h, name))),
        Ty::Both(a, b) => {
            if **a == Ty::Never {
                tree_with(b, name)
            } else {
                tree_with(a, name)
            }
        }
    }
}

/// `t` with the implicit services `hidden` left out of each need row
/// (the `env` of a function). A value parameter or result keeps them: the
/// caller passes it.
pub(crate) fn hide_implicit_needs(t: &Ty, hidden: &[crate::hir::TypeId]) -> Ty {
    if hidden.is_empty() {
        return t.clone();
    }
    hide_needs(t, hidden, false)
}

#[allow(
    clippy::unwrap_used,
    reason = "not yet total: a rule the types do not carry yet"
)]
fn hide_needs(t: &Ty, hidden: &[crate::hir::TypeId], env: bool) -> Ty {
    let is_hidden = |m: &Ty| {
        matches!(m, Ty::Con(Head::Named(crate::hir::TypeRef::Custom(id)), _, args)
            if args.is_empty() && hidden.contains(id))
    };
    let go = |x: &Ty| hide_needs(x, hidden, false);
    match t {
        _ if env && is_hidden(t) => Ty::Never,
        Ty::Union(ms) if env => {
            let mut kept: Vec<Ty> = ms
                .iter()
                .filter(|m| !is_hidden(m))
                .map(|m| hide_needs(m, hidden, true))
                .filter(|m| *m != Ty::Never)
                .collect();
            match kept.len() {
                0 => Ty::Never,
                1 => kept.pop().unwrap(),
                _ => Ty::Union(kept),
            }
        }
        Ty::Inter(ms) if env => {
            // A member that was only implicit services says nothing that
            // is shown.
            let mut kept: Vec<Ty> = ms
                .iter()
                .map(|m| hide_needs(m, hidden, true))
                .filter(|m| *m != Ty::Never)
                .collect();
            match kept.len() {
                0 => Ty::Never,
                1 => kept.pop().unwrap(),
                _ => Ty::Inter(kept),
            }
        }
        Ty::Diff(a, h) if env => {
            let a = hide_needs(a, hidden, true);
            let h: Vec<Ty> = h.iter().filter(|m| !is_hidden(m)).map(go).collect();
            if h.is_empty() {
                a
            } else {
                Ty::Diff(Box::new(a), h)
            }
        }
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(go).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(go).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: hide_needs(&f.env, hidden, true),
        })),
        Ty::Diff(a, h) => Ty::Diff(Box::new(go(a)), h.iter().map(go).collect()),
        Ty::Both(a, b) => Ty::Both(Box::new(go(a)), Box::new(go(b))),
        t => t.clone(),
    }
}

/// The text of a type, with the names of the custom types `tn`.
fn render(t: &Ty, name: &mut dyn FnMut(V) -> String, tn: &[String]) -> String {
    tree(t, name).text_limited(tn, 12)
}

/// `t` with the variables of `H` in each difference that are nowhere else
/// changed to `Top`, shown `_`: only the type constructors of `H` matter
/// there, and such a variable has no other effect.
fn holes(t: &Ty) -> Ty {
    let mut outside = HashSet::default();
    outer_vars(t, &mut outside);
    hide(t, &outside, false)
}

fn outer_vars(t: &Ty, out: &mut HashSet<V>) {
    match t {
        Ty::Var(v) => {
            out.insert(*v);
        }
        Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => {
            xs.iter().for_each(|x| outer_vars(x, out))
        }
        Ty::Fn(f) => {
            outer_vars(&f.param, out);
            [&f.ret, &f.env]
                .into_iter()
                .for_each(|x| outer_vars(x, out));
        }
        Ty::Diff(a, _) => outer_vars(a, out),
        Ty::Both(a, b) => {
            outer_vars(a, out);
            outer_vars(b, out);
        }
        Ty::Never | Ty::Top => {}
    }
}

#[allow(
    clippy::unwrap_used,
    reason = "not yet total: a rule the types do not carry yet"
)]
fn hide(t: &Ty, outside: &HashSet<V>, in_h: bool) -> Ty {
    let go = |x: &Ty| hide(x, outside, in_h);
    match t {
        Ty::Var(v) if in_h && (v.0 >= MARK || !outside.contains(v)) => Ty::Top,
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(go).collect()),
        Ty::Inter(xs) => {
            let mut xs: Vec<_> = xs.iter().map(go).filter(|t| *t != Ty::Top).collect();
            match xs.len() {
                0 => Ty::Top,
                1 => xs.pop().unwrap(),
                _ => Ty::Inter(xs),
            }
        }
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: go(&f.env),
        })),
        Ty::Diff(a, h) => Ty::Diff(
            Box::new(go(a)),
            h.iter().map(|x| hide(x, outside, true)).collect(),
        ),
        Ty::Both(a, b) => Ty::Both(Box::new(go(a)), Box::new(go(b))),
        t => t.clone(),
    }
}

// ---- Known types ----

/// The known type of a name with the type scheme `t`, whose variables
/// deeper than `level` are general: the scheme in its simpler form.
/// A variable that is not general is not known, so it is `_` (`Top`).
pub(crate) fn known(s: &Solver, t: &Ty, level: u32) -> Ty {
    match simplify(s, t, Some(level)) {
        Ok(t) => known_norm(s, &not_general(s, &both(&t), level)),
        Err(()) => Ty::Top,
    }
}

/// `known`, but with the variables that are not general kept, for the
/// matching that gives them types.
pub(crate) fn known_keep(s: &Solver, t: &Ty, level: u32) -> Ty {
    match simplify(s, t, Some(level)) {
        Ok(t) => known_norm(s, &both(&t)),
        Err(()) => Ty::Top,
    }
}

/// The known type of a name of another module: its type scheme in
/// the simple form of a type scheme, where a variable that is not generalized is
/// the union of the types that come to it.
pub(crate) fn known_shown(s: &Solver, t: &Ty) -> Ty {
    let opts = Opts {
        mono: true,
        written: false,
    };
    match shown(s, t, opts) {
        Ok(t) => known_norm(s, &both(&t)),
        Err(()) => Ty::Top,
    }
}

fn not_general(s: &Solver, t: &Ty, level: u32) -> Ty {
    let go = |x: &Ty| not_general(s, x, level);
    match t {
        Ty::Var(v) if s.vars.get(v.0 as usize).is_none_or(|x| x.level <= level) => Ty::Top,
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(go).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(go).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: go(&f.env),
        })),
        Ty::Diff(a, h) => Ty::Diff(Box::new(go(a)), h.iter().map(go).collect()),
        Ty::Both(a, b) => Ty::Both(Box::new(go(a)), Box::new(go(b))),
        t => t.clone(),
    }
}

fn known_ops(s: &Solver) -> Norm<'_> {
    Norm {
        s,
        keep: None,
        written: false,
    }
}

/// The union of known types, with no constraints: `_` in a union is
/// `_`, because a part that is not known makes the union not known.
pub(crate) fn known_union(s: &Solver, ms: Vec<Ty>) -> Ty {
    known_ops(s).union(ms)
}

pub(crate) fn known_inter(s: &Solver, ms: Vec<Ty>) -> Ty {
    known_ops(s).inter(ms)
}

pub(crate) fn known_diff(s: &Solver, a: Ty, h: Vec<Ty>) -> Ty {
    known_ops(s).diff(a, h)
}

/// A known type with its unions, intersections, and differences worked
/// out again, after type variables were put in.
pub(crate) fn known_norm(s: &Solver, t: &Ty) -> Ty {
    known_ops(s).norm(t.clone())
}

/// The text of a known type: a part that is not known is `_`, and the type
/// variables of a scheme are named.
pub(crate) fn show_known(s: &Solver, t: &Ty) -> String {
    let mut names: HashMap<V, String> = HashMap::default();
    let mut next = 0u8;
    // A union that is a declared alias's expansion is shown by its name, as
    // in other shown types (`Bool`, not `True | False`).
    let t = &fold_aliases(s, t);
    render(
        t,
        &mut |v| {
            names
                .entry(v)
                .or_insert_with(|| {
                    let n = s
                        .vars
                        .get(v.0 as usize)
                        .and_then(|x| x.name.clone())
                        .unwrap_or_else(|| ((b'a' + next % 26) as char).to_string());
                    next += 1;
                    n
                })
                .clone()
        },
        &s.type_names,
    )
}

fn flat_shown(ts: Vec<ShownType>) -> Vec<ShownType> {
    ts.into_iter()
        .flat_map(|t| match t {
            ShownType::Union(ms) => ms,
            t => vec![t],
        })
        .collect()
}

#[cfg(test)]
mod literal_display_tests {
    use super::super::lits::ValueSet;
    use super::*;
    use crate::hir::{BuiltinType, TypeRef};
    use std::sync::Arc;
    fn lit(b: BuiltinType, xs: &[&str]) -> Ty {
        Ty::lit(b, ValueSet::only(xs.iter().map(|s| Arc::from(*s))).unwrap())
    }
    #[test]
    fn set_normalization_and_full_text() {
        // Subset-based Top, exact differences and number ordering.
        let s = Solver::new(Default::default(), Vec::new());
        let a = lit(BuiltinType::String, &["a"]);
        assert_eq!(
            known_union(
                &s,
                vec![a.clone(), Ty::Diff(Box::new(Ty::Top), vec![a.clone()])]
            ),
            Ty::Top
        );
        let string = Ty::named(TypeRef::Builtin(BuiltinType::String), Vec::new());
        assert_ne!(
            known_union(
                &s,
                vec![a.clone(), Ty::Diff(Box::new(Ty::Top), vec![string.clone()])]
            ),
            Ty::Top
        );
        let t = known_diff(&s, string, vec![lit(BuiltinType::String, &["b", "a"])]);
        assert_eq!(
            scheme(&s, &t, Opts::default()).unwrap().text(&[]),
            "String - \"a\" - \"b\""
        );
        let t = lit(BuiltinType::Int, &["10", "-2", "1"]);
        assert_eq!(
            scheme(&s, &t, Opts::default()).unwrap().text(&[]),
            "-2 | 1 | 10"
        );
        assert_eq!(
            known_inter(&s, vec![a, lit(BuiltinType::String, &["b"])]),
            Ty::Never
        );
        let xs: Vec<_> = (0..40).map(|i| Arc::from(format!("v{i:02}"))).collect();
        let t = Ty::lit(BuiltinType::String, ValueSet::only(xs).unwrap());
        let tree = scheme(&s, &t, Opts::default()).unwrap();
        assert_eq!(tree.text(&[]).matches('|').count(), 39);
        assert!(tree.text_limited(&[], 12).ends_with("… (30 more)"));
        assert!(!tree.text(&[]).contains('…'));
    }
}

#[cfg(test)]
mod lazy_display_tests {
    use super::*;
    use crate::hir::{BuiltinType, TypeRef};

    fn vars(s: &mut Solver, n: usize) -> Vec<V> {
        (0..n).map(|_| s.fresh_at(1)).collect()
    }

    #[test]
    fn independent_service_arguments_are_simplified_in_one_step() {
        // A need with distinct constructors used to eliminate one argument
        // per pass, rescanning the whole wide need after each substitution.
        // Assert the operation count, not elapsed time, for 2,048 entries.
        let n = 2048;
        let mut s = Solver::new(
            (0..n)
                .map(|i| (crate::hir::TypeId(i), vec![Variance::Co]))
                .collect(),
            (0..n).map(|i| format!("S{i:04}")).collect(),
        );
        let vs = vars(&mut s, n as usize);
        let services = |argument: &dyn Fn(usize) -> Ty| {
            Ty::Union(
                (0..n)
                    .map(|i| {
                        Ty::named(
                            TypeRef::Custom(crate::hir::TypeId(i)),
                            vec![argument(i as usize)],
                        )
                    })
                    .collect(),
            )
        };
        let result = Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new());
        let t = Ty::Fn(Box::new(FnTy::new(
            Vec::new(),
            result.clone(),
            services(&|i| Ty::Var(vs[i])),
        )));
        let mut trace = Steps {
            start: Ty::Never,
            steps: Vec::new(),
            members: HashMap::default(),
        };
        let actual = simplify_steps(&s, &t, None, Opts::default(), Some(&mut trace)).unwrap();
        assert_eq!(trace.steps.len(), 1);
        assert_eq!(trace.steps[0].len(), n as usize);
        assert_eq!(
            actual,
            Ty::Fn(Box::new(FnTy::new(
                Vec::new(),
                result,
                services(&|_| Ty::Top),
            )))
        );
    }

    #[test]
    fn shown_and_scheme_is_shown_and_scheme() {
        // The checker simplifies the scheme of a definition once for its
        // text and for the check of the types it uses: both must be
        // what `shown` and `scheme` give on their own.
        let mut s = Solver::new(Default::default(), Vec::new());
        let vs = vars(&mut s, 3);
        let int = Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new());
        let t = Ty::Fn(Box::new(FnTy {
            param: Ty::tuple(vec![Ty::Var(vs[0]), int.clone()]),
            labels: vec![None, None],
            ret: Ty::Union(vec![Ty::Var(vs[0]), Ty::Var(vs[1]), int]),
            env: Ty::Var(vs[2]),
        }));
        for opts in [
            Opts::default(),
            Opts {
                mono: true,
                written: false,
            },
        ] {
            let (ty, shown_scheme) = shown_and_scheme(&s, &t, opts).unwrap();
            assert_eq!(ty, shown(&s, &t, opts).unwrap());
            assert_eq!(shown_scheme, scheme(&s, &t, opts).unwrap());
        }
    }

    #[test]
    fn wide_unions_keep_their_order_and_drop_repeats() {
        // Members are found again by hash; the first of each is kept, in
        // the order written.
        let mut s = Solver::new(Default::default(), Vec::new());
        let vs = vars(&mut s, 300);
        let mut ms: Vec<Ty> = vs.iter().map(|v| Ty::Var(*v)).collect();
        ms.extend(vs.iter().rev().map(|v| Ty::Var(*v)));
        let string = Ty::named(TypeRef::Builtin(BuiltinType::String), Vec::new());
        // `a | a - H` is `a`, and `a | a & T` is `a`.
        ms.push(Ty::Diff(Box::new(Ty::Var(vs[7])), vec![string.clone()]));
        ms.push(Ty::Inter(vec![Ty::Var(vs[9]), string.clone()]));
        let u = known_union(&s, ms);
        assert_eq!(u, Ty::Union(vs.iter().map(|v| Ty::Var(*v)).collect()));
        // A difference whose base is not a member stays.
        let other = s.fresh_at(1);
        let d = Ty::Diff(Box::new(Ty::Var(other)), vec![string]);
        let u = known_union(&s, vec![Ty::Var(vs[0]), d.clone(), Ty::Var(vs[0])]);
        assert_eq!(u, Ty::Union(vec![Ty::Var(vs[0]), d]));
    }

    #[test]
    fn repeated_invariant_visits_drop_one_union_member_once() {
        // Coalescing invariant arguments can retain Both forms. Walking
        // an outer invariant visits that same positive union repeatedly;
        // those visits still describe just three members.
        let mut s = Solver::new(Default::default(), Vec::new());
        let vs = vars(&mut s, 3);
        let id = crate::hir::TypeId(0);
        s.variance.insert(id, vec![Variance::Inv]);
        let members = Ty::Union(vs.iter().copied().map(Ty::Var).collect());
        let both = Ty::Both(Box::new(members), Box::new(Ty::Never));
        let inner = Ty::named(TypeRef::Custom(id), vec![both]);
        let ty = Ty::named(TypeRef::Custom(id), vec![inner]);
        let norm = Norm {
            s: &s,
            keep: Some(0),
            written: false,
        };
        // Only the first removal may be batched: the group then has two
        // members, whose remaining decisions need a new pass.
        assert_eq!(norm.steps(&ty), vec![(vs[0], Ty::Never)]);
    }

    #[test]
    fn a_variable_taken_out_twice_stops_the_steps() {
        let mut budget = StepBudget::default();
        assert!(budget.allows(&[(V(1), Ty::Top), (V(2), Ty::Never)]));
        assert!(budget.allows(&[(V(3), Ty::Var(V(4)))]));
        assert!(!budget.allows(&[(V(2), Ty::Top)]));
    }
}

#[cfg(test)]
mod directed_need_simplification_tests {
    use super::*;
    use crate::hir::{BuiltinType, TypeId, TypeRef};

    #[test]
    fn a_single_need_keeps_its_constructor_after_argument_simplification() {
        // greatest within a constructor still requires
        // an environment entry of that constructor. Argument simplification
        // must not erase the key.
        let id = TypeId(0);
        let mut s = Solver::new(Default::default(), vec!["app.Svc".into()]);
        s.variance.insert(id, vec![Variance::Contra]);
        let variable = Ty::Var(s.fresh_at(1));
        let function = |env| Ty::Fn(Box::new(FnTy::new(Vec::new(), Ty::Never, env)));
        let need = Ty::named(TypeRef::Custom(id), vec![variable]);
        assert_eq!(
            shown(&s, &function(need), Opts::default()).unwrap(),
            function(Ty::named(TypeRef::Custom(id), vec![Ty::Never]))
        );
    }

    #[test]
    fn one_sided_need_arguments_follow_the_directed_service_variance() {
        for variance in [Variance::Contra, Variance::Co] {
            let id = TypeId(0);
            let mut s = Solver::new(Default::default(), vec!["app.Svc".into()]);
            s.variance.insert(id, vec![variance]);
            let variable = Ty::Var(s.fresh_at(1));
            let int = Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new());
            let argument = if variance == Variance::Contra {
                Ty::Union(vec![variable, int.clone()])
            } else {
                Ty::Inter(vec![variable, int.clone()])
            };
            let function = |argument| {
                Ty::Fn(Box::new(FnTy::new(
                    Vec::new(),
                    Ty::Never,
                    Ty::named(TypeRef::Custom(id), vec![argument]),
                )))
            };
            assert_eq!(
                shown(&s, &function(argument), Opts::default()).unwrap(),
                function(int)
            );
        }
    }
}
