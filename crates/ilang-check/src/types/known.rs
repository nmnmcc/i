//! Known facts, structural access hints and expected types.
//!
//! A known type is found from what is written, by a walk over the
//! expression that goes with inference, in its order: groups in the order
//! of their uses, left to right in a binding, and a local binding that is
//! generalized before the rest of its block. It is a `Ty` in which `Top`
//! is `_`, a part that is not known. Its type variables are those of type
//! schemes, of constructors, and of annotations; it never takes part in
//! constraints, so they only stand for the parts that matching fills in.

use super::display;
use super::infer::Checker;
use super::lits::ValueSet;
use super::{FnTy, Head, Ty, V};
use crate::hir::*;
use std::collections::HashMap;

/// Structural hints support checked access bounds; facts alone may eliminate
/// runtime possibilities. Hidden inputs can invalidate a hint's constructor.
#[derive(Clone, Debug)]
pub(super) struct Knowledge {
    pub hint: Ty,
    pub fact: Ty,
}

impl Knowledge {
    pub fn certain(t: Ty) -> Self {
        Self {
            hint: t.clone(),
            fact: t,
        }
    }

    pub fn unknown() -> Self {
        Self::certain(Ty::Top)
    }

    pub fn map(&self, f: impl Fn(&Ty) -> Ty) -> Self {
        Self {
            hint: f(&self.hint),
            fact: f(&self.fact),
        }
    }

    pub fn tuple(parts: Vec<Self>) -> Self {
        let (hints, facts) = parts.into_iter().map(|k| (k.hint, k.fact)).unzip();
        Self {
            hint: Ty::tuple(hints),
            fact: Ty::tuple(facts),
        }
    }

    pub fn member(&self, h: Head) -> Self {
        self.map(|t| member(t, Some(h)).unwrap_or(Ty::Top))
    }

    pub fn part(&self, i: usize) -> Self {
        self.map(|t| match t {
            Ty::Con(_, _, xs) => xs.get(i).cloned().unwrap_or(Ty::Top),
            _ => Ty::Top,
        })
    }
}

/// The types each type variable gets by matching.
pub(super) type Sigma = HashMap<V, Vec<Ty>>;

/// The members of a known type: a difference is replaced by its
/// members, and an intersection `a & T` by `T`.
pub(super) fn members(k: &Ty) -> Vec<Ty> {
    match k {
        Ty::Union(ms) => ms.iter().flat_map(members).collect(),
        Ty::Diff(a, h) => members(a)
            .into_iter()
            .filter_map(|m| {
                let excluded: Vec<_> = h
                    .iter()
                    .flat_map(members)
                    .filter(|x| x.head() == m.head())
                    .collect();
                if excluded.is_empty() || m.head().is_none() {
                    Some(m)
                } else if m.scalar().is_some() {
                    let sets: Vec<_> = excluded.iter().map(|x| x.values().clone()).collect();
                    m.values()
                        .minus(&super::lits::ValueSet::join_all(&sets))
                        .map(|v| m.with_values(Some(v)))
                } else {
                    None
                }
            })
            .collect(),
        Ty::Inter(ms) => match ms.iter().find(|m| m.head().is_some()) {
            Some(m) => {
                let mut out = m.clone();
                for other in ms.iter().flat_map(members).filter(|x| x.head().is_some()) {
                    if other.head() != out.head() {
                        return Vec::new();
                    }
                    if out.scalar().is_some() {
                        out = out.with_values(out.values().meet(other.values()));
                    }
                    if out == Ty::Never {
                        return Vec::new();
                    }
                }
                vec![out]
            }
            None => vec![k.clone()],
        },
        Ty::Both(_, b) => members(b),
        Ty::Never => Vec::new(),
        t => vec![t.clone()],
    }
}

/// The member of `k` with the type constructor `h`, if there is one.
pub(super) fn member(k: &Ty, h: Option<Head>) -> Option<Ty> {
    let h = h?;
    members(k).into_iter().find(|m| m.head() == Some(h))
}

/// The one member of `k` with the type constructor `h` (for names in
/// patterns): `None` when there is not exactly one.
pub(super) fn one_member(k: &Ty, h: Head) -> Option<Ty> {
    let mut it = members(k).into_iter().filter(|m| m.head() == Some(h));
    let m = it.next()?;
    it.next().is_none().then_some(m)
}

/// A known function type: `k` has one member, a function type.
pub(super) fn one_fn(k: &Ty) -> Option<FnTy> {
    match members(k).as_slice() {
        [Ty::Fn(f)] => Some((**f).clone()),
        _ => None,
    }
}

/// Two known types are disjoint when every member of
/// one has a different type constructor from every member of the other. A
/// member that is `_` or a type variable is never disjoint.
pub(super) fn disjoint(x: &Ty, y: &Ty) -> bool {
    let (xs, ys) = (members(x), members(y));
    if xs.iter().chain(&ys).any(|m| m.head().is_none()) {
        return false;
    }
    xs.iter().all(|a| {
        ys.iter()
            .all(|b| a.head() != b.head() || a.values().disjoint(b.values()))
    })
}

/// The type at the top of a pattern, through `x = …`: `x: T`.
pub(super) fn top_written(mut q: &Pattern) -> Option<&Type> {
    loop {
        match &q.kind {
            PatternKind::Typed { ty, .. } => return Some(ty),
            PatternKind::Named { pattern, .. } | PatternKind::Keyed { pattern, .. } => q = pattern,
            _ => return None,
        }
    }
}

/// An argument that is a function expression with a parameter that has no
/// type written at its top: it is left out of the matching that gives the
/// expected types of the other arguments.
pub(super) fn open_fn(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Fn(f) => f.params.iter().any(|p| match p {
            Param::Pattern { pattern, .. } => top_written(pattern).is_none(),
            Param::Env { .. } => false,
        }),
        _ => false,
    }
}

impl Checker<'_> {
    pub fn hidden_inputs(&self, f: &FnTy) -> Vec<V> {
        hidden_inputs(&self.s, f)
    }

    pub fn whole_sigma(&self, sigma: &Sigma, hidden: &[V]) -> Sigma {
        sigma
            .iter()
            .map(|(v, ts)| {
                (
                    *v,
                    ts.iter()
                        .map(|t| {
                            if hidden.contains(v) {
                                whole_lits(&self.s, t)
                            } else {
                                t.clone()
                            }
                        })
                        .collect(),
                )
            })
            .collect()
    }

    pub fn kunion_knowledge(&self, ms: Vec<Knowledge>) -> Knowledge {
        let (hints, facts) = ms.into_iter().map(|k| (k.hint, k.fact)).unzip();
        Knowledge {
            hint: self.kunion(hints),
            fact: self.kunion(facts),
        }
    }

    /// A hidden input may supply any constructor, not just more literals.
    pub fn fact_sigma(&self, sigma: &Sigma, hidden: &[V]) -> Sigma {
        sigma
            .iter()
            .map(|(v, ts)| {
                (
                    *v,
                    if hidden.contains(v) {
                        vec![Ty::Top]
                    } else {
                        ts.clone()
                    },
                )
            })
            .collect()
    }

    pub fn kunion(&self, ms: Vec<Ty>) -> Ty {
        display::known_union(&self.s, ms)
    }

    /// A written type as a known type: `_` is `Top`, and a type variable is
    /// the variable of its binding, or `local` for the type parameters of a
    /// definition.
    pub fn kconv(&self, t: &Type, local: &HashMap<TyVarId, Ty>) -> Ty {
        self.kconv_in(t, local, 0)
    }

    fn kconv_in(&self, t: &Type, local: &HashMap<TyVarId, Ty>, depth: u32) -> Ty {
        if depth as usize > self.p.types.len() + 1 {
            return Ty::Top;
        }
        let go = |x: &Type| self.kconv_in(x, local, depth);
        match &t.kind {
            TypeKind::Lit(v) => Ty::literal(v),
            TypeKind::Named { ty, args } => {
                if let TypeRef::Custom(id) = ty
                    && let Some(None) = self.reads.aliases.get(id)
                {
                    return Ty::Top;
                }

                let args: Vec<Ty> = args.iter().map(go).collect();
                if let TypeRef::Custom(id) = ty
                    && let TypeBody::Alias(body) = &self.p.ty(*id).body
                {
                    if let Some(ty) = self.known_alias(*id, args.clone()) {
                        return ty;
                    }
                    let map = self
                        .p
                        .ty(*id)
                        .params
                        .iter()
                        .map(|p| p.1)
                        .zip(args)
                        .collect();
                    return self.kconv_in(body, &map, depth + 1);
                }
                if *ty == TypeRef::Builtin(BuiltinType::Never) {
                    return Ty::Never;
                }
                Ty::named(*ty, args)
            }
            TypeKind::Var(tv) => local
                .get(tv)
                .or_else(|| self.tyvars.get(tv))
                .cloned()
                .unwrap_or(Ty::Top),
            TypeKind::Of { value, site, .. } => self.read_shape(*value, *site),
            TypeKind::Hole | TypeKind::Error => Ty::Top,
            TypeKind::Tuple(ts) => Ty::tuple(ts.iter().map(go).collect()),
            TypeKind::Record { fields } => Ty::record(
                fields
                    .iter()
                    .map(|(name, ty)| (name.name.clone(), go(ty)))
                    .collect(),
            ),
            TypeKind::Fn {
                params,
                ret,
                err: _,
                env,
            } => Ty::Fn(Box::new(FnTy::new(
                params
                    .iter()
                    .map(|p| (p.label.as_ref().map(|l| l.name.clone()), go(&p.ty)))
                    .collect(),
                go(ret),
                env.as_deref().map_or(Ty::Never, go),
            ))),
            TypeKind::Union(ts) => self.kunion(ts.iter().map(go).collect()),
            TypeKind::Inter(ts) => display::known_inter(&self.s, ts.iter().map(go).collect()),
            TypeKind::Diff(ts) => {
                let mut a = go(&ts[0]);
                for x in &ts[1..] {
                    a = display::known_diff(&self.s, a, vec![go(x)]);
                }
                a
            }
        }
    }

    /// The known type of a field of `c`, with the arguments of the member
    /// of its type in `args`. With no arguments, a field whose type has a
    /// type parameter is not known.
    pub fn field_known(&self, c: CtorRef, index: usize, args: Option<&[Ty]>) -> Ty {
        let def = self.p.ty(c.ty);
        let TypeBody::Custom(ctors) = &def.body else {
            return Ty::Top;
        };
        let Some(f) = ctors
            .get(c.index as usize)
            .and_then(|x| x.fields.get(index))
        else {
            return Ty::Top;
        };
        match args {
            Some(args) => {
                let map = def.params.iter().map(|p| p.1).zip(args.iter().cloned());
                self.kconv(&f.ty, &map.collect())
            }
            None if def.params.is_empty() => self.kconv(&f.ty, &HashMap::new()),
            None => Ty::Top,
        }
    }

    /// A constructor has its function type, with the field labels;
    /// with no fields, it is a value of its type.
    pub fn ctor_known(&mut self, c: CtorRef) -> Ty {
        let def = self.p.ty(c.ty);
        let vars: Vec<Ty> = def.params.iter().map(|_| self.s.fresh()).collect();
        let TypeBody::Custom(ctors) = &def.body else {
            return Ty::Top;
        };
        let n = ctors[c.index as usize].fields.len();
        // `∀a. …`: the variables are generalized.
        for v in &vars {
            self.note_general(v);
        }
        let ret = Ty::named(TypeRef::Custom(c.ty), vars.clone());
        if n == 0 {
            // `∀a. T(a)`, in its simpler form: a parameter that goes
            // in the same direction is `Never`.
            let vs = self
                .s
                .variances(Head::Named(TypeRef::Custom(c.ty)), vars.len());
            let args = vs
                .map(|v| match v {
                    super::Variance::Co | super::Variance::Bi => Ty::Never,
                    _ => Ty::Top,
                })
                .collect();
            let ret = Ty::named(TypeRef::Custom(c.ty), args);
            return Ty::Fn(Box::new(FnTy::new(Vec::new(), ret, Ty::Never)));
        }
        let params = (0..n)
            .map(|i| {
                let label = ctors[c.index as usize].fields[i]
                    .label
                    .as_ref()
                    .map(|l| l.name.clone());
                (label, self.field_known(c, i, Some(&vars)))
            })
            .collect();
        Ty::Fn(Box::new(FnTy::new(params, ret, Ty::Never)))
    }

    /// A known type as an upper bound for inference (the type
    /// of `v` is a subtype of its known type). Its parts that are `_` or
    /// type variables are new type variables, because a known type takes
    /// no part in constraints.
    pub fn known_bound(&mut self, k: &Ty) -> Ty {
        match k {
            Ty::Var(_) | Ty::Top | Ty::Both(..) => self.s.fresh(),
            Ty::Never => Ty::Never,
            Ty::Con(h, values, xs) => {
                let mut args = Vec::with_capacity(xs.len());
                for (x, v) in xs.iter().zip(self.s.variances(*h, xs.len())) {
                    args.push(if v == super::Variance::Co {
                        self.known_bound(x)
                    } else {
                        self.s.fresh()
                    });
                }
                Ty::Con(
                    *h,
                    if k.scalar().is_some() {
                        ValueSet::ALL
                    } else {
                        values.clone()
                    },
                    args,
                )
            }
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: self.s.fresh(),
                labels: f.labels.clone(),
                ret: self.known_bound(&f.ret),
                env: self.s.fresh(),
            })),
            Ty::Union(xs) => Ty::Union(xs.iter().map(|x| self.known_bound(x)).collect()),
            Ty::Inter(xs) => Ty::Inter(xs.iter().map(|x| self.known_bound(x)).collect()),
            Ty::Diff(a, h)
                if h.iter()
                    .any(|t| t.scalar().is_some() && !t.values().is_all()) =>
            {
                self.known_bound(a)
            }
            Ty::Diff(a, h) => Ty::Diff(Box::new(self.known_bound(a)), h.clone()),
        }
    }

    /// Notes the type variables of `t` as variables of a type scheme that
    /// are generalized: in a known type, they stand for any type, so they
    /// match nothing.
    pub fn note_general(&mut self, t: &Ty) {
        match t {
            Ty::Var(v) => {
                self.kgen.insert(*v);
            }
            Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => {
                xs.iter().for_each(|x| self.note_general(x))
            }
            Ty::Fn(f) => {
                self.note_general(&f.param);
                [&f.ret, &f.env]
                    .into_iter()
                    .for_each(|x| self.note_general(x));
            }
            Ty::Diff(a, h) => {
                self.note_general(a);
                h.iter().for_each(|x| self.note_general(x));
            }
            Ty::Both(a, b) => {
                self.note_general(a);
                self.note_general(b);
            }
            Ty::Never | Ty::Top => {}
        }
    }

    /// The known type of a name with the type scheme `t`, whose variables
    /// deeper than `level` are generalized: the scheme in its simpler
    /// form, where a variable that is not generalized is replaced by the
    /// matching part of `value`, the known type of the value of the
    /// binding, or else by `_`.
    pub fn scheme_known(&mut self, t: &Ty, level: u32, value: &Knowledge) -> Knowledge {
        Knowledge {
            hint: self.scheme_known_ty(t, level, &value.hint),
            fact: self.scheme_known_ty(t, level, &value.fact),
        }
    }

    fn scheme_known_ty(&mut self, t: &Ty, level: u32, value: &Ty) -> Ty {
        let simple = display::known_keep(&self.s, t, level);
        let general = |c: &Self, v: &V| c.s.vars.get(v.0 as usize).is_some_and(|x| x.level > level);
        let mut sigma = Sigma::new();
        self.match_k(&simple, value, &mut sigma, 0);
        sigma.retain(|v, _| !general(self, v));
        let mut vars = Vec::new();
        ty_vars(&simple, &mut vars);
        for v in vars {
            if general(self, &v) {
                self.kgen.insert(v);
                sigma.insert(v, vec![Ty::Var(v)]);
            }
        }
        self.ksubst(&simple, &sigma, true).unwrap_or(Ty::Top)
    }

    /// The known type of a name of another module: its type scheme,
    /// in its simpler form.
    pub fn other_known(&mut self, t: &Ty) -> Ty {
        let k = display::known_shown(&self.s, t);
        self.note_general(&k);
        k
    }

    /// Matches a type `p` with a known type `k`, adding to `sigma`
    /// the types its type variables get. `_` in `k`, and a type variable
    /// that is generalized in `k`, match nothing.
    pub fn match_k(&self, p: &Ty, k: &Ty, sigma: &mut Sigma, depth: u32) {
        if depth > 64 {
            return;
        }
        if *k == Ty::Top || matches!(k, Ty::Var(v) if self.kgen.contains(v)) {
            let mut vars = Vec::new();
            ty_vars(p, &mut vars);
            for v in vars {
                sigma.entry(v).or_default().push(Ty::Top);
            }
            return;
        }
        match p {
            Ty::Var(v) => sigma.entry(*v).or_default().push(k.clone()),
            Ty::Con(..) | Ty::Fn(_) => match (p, member(k, p.head())) {
                (Ty::Con(_, _, ps), Some(Ty::Con(_, _, ks))) if ps.len() == ks.len() => {
                    for (x, y) in ps.iter().zip(&ks) {
                        self.match_k(x, y, sigma, depth + 1);
                    }
                }
                (Ty::Fn(f), Some(Ty::Fn(g))) => {
                    self.match_k(&f.param, &g.param, sigma, depth + 1);
                    self.match_k(&f.ret, &g.ret, sigma, depth + 1);
                    self.match_k(&f.env, &g.env, sigma, depth + 1);
                }
                _ => {}
            },
            Ty::Union(ps) => {
                let concrete: Vec<Ty> = ps.iter().filter(|t| t.head().is_some()).cloned().collect();
                for m in ps {
                    if m.head().is_some() {
                        self.match_k(m, k, sigma, depth + 1);
                    } else if let Ty::Var(v) = m {
                        let rest = display::known_diff(&self.s, k.clone(), concrete.clone());
                        sigma.entry(*v).or_default().push(rest);
                    }
                }
            }
            Ty::Inter(ps) => {
                for m in ps {
                    self.match_k(m, k, sigma, depth + 1);
                }
            }
            Ty::Diff(a, _) => self.match_k(a, k, sigma, depth + 1),
            _ => {}
        }
    }

    /// `t` with the types of its type variables from `sigma` put in. A
    /// variable that got no type makes the result not known, or, when
    /// `partial`, is `_`.
    pub fn ksubst(&self, t: &Ty, sigma: &Sigma, partial: bool) -> Option<Ty> {
        let t = self.ksubst_in(t, sigma, partial)?;
        Some(display::known_norm(&self.s, &t))
    }

    fn ksubst_in(&self, t: &Ty, sigma: &Sigma, partial: bool) -> Option<Ty> {
        let go = |x: &Ty| self.ksubst_in(x, sigma, partial);
        let all = |xs: &[Ty]| xs.iter().map(go).collect::<Option<Vec<Ty>>>();
        Some(match t {
            Ty::Var(v) => match sigma.get(v) {
                Some(ts) => self.kunion(ts.clone()),
                None if partial => Ty::Top,
                None => return None,
            },
            Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), all(xs)?),
            Ty::Union(xs) => Ty::Union(all(xs)?),
            Ty::Inter(xs) => Ty::Inter(all(xs)?),
            Ty::Diff(a, h) => Ty::Diff(Box::new(go(a)?), all(h)?),
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: go(&f.param)?,
                labels: f.labels.clone(),
                ret: go(&f.ret)?,
                env: go(&f.env)?,
            })),
            Ty::Both(a, b) => Ty::Both(Box::new(go(a)?), Box::new(go(b)?)),
            Ty::Never | Ty::Top => t.clone(),
        })
    }

    /// The known type of a call of a function with the known type `f`, with
    /// arguments of the known types `args`, in the order of the parameters:
    /// every type variable of its result gets a type by matching.
    pub fn call_known(&self, f: &Knowledge, args: &[Knowledge]) -> Knowledge {
        let hints: Vec<_> = args.iter().map(|k| k.hint.clone()).collect();
        let facts: Vec<_> = args.iter().map(|k| k.fact.clone()).collect();
        Knowledge {
            hint: one_fn(&f.hint).map_or(Ty::Top, |f| self.call_known_ty(&f, &hints, false)),
            fact: one_fn(&f.fact).map_or(Ty::Top, |f| self.call_known_ty(&f, &facts, true)),
        }
    }

    fn call_known_ty(&self, f: &FnTy, args: &[Ty], factual: bool) -> Ty {
        let mut sigma = Sigma::new();
        if let Some(parts) = f.parts() {
            for (p, k) in parts.iter().zip(args) {
                self.match_k(p, k, &mut sigma, 0);
            }
        }
        let sigma = if factual {
            let whole = self.whole_sigma(&sigma, &self.hidden_inputs(f));
            self.fact_sigma(&whole, &unshown_inputs(&self.s, f))
        } else {
            self.whole_sigma(&sigma, &self.hidden_inputs(f))
        };
        self.ksubst(&f.ret, &sigma, false).unwrap_or(Ty::Top)
    }

    /// Gives a name of a pattern its known type. In a `case`, the choices of
    /// a clause bind one name together, so it gets the union.
    pub fn kbind(&mut self, var: VarId, k: Knowledge, in_case: bool) {
        let k = match self.kvars.get(&var) {
            Some(old) if in_case => self.kunion_knowledge(vec![old.clone(), k]),
            _ => k,
        };
        self.kvars.insert(var, k);
    }

    /// The known type that `x` gets in `x = q`, when the value has the
    /// known type `b`: the member of `b` with the type constructor of the
    /// pattern type of `q`, or what is written in `q`.
    pub fn member_for(&self, q: &Pattern, b: &Knowledge) -> Knowledge {
        b.map(|t| self.member_for_ty(q, t))
    }

    #[allow(
        clippy::unwrap_used,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    fn member_for_ty(&self, q: &Pattern, b: &Ty) -> Ty {
        let prim = |t| Head::Named(TypeRef::Builtin(t));
        let head = match &q.kind {
            PatternKind::Quote { syntax, .. } => Head::Named(TypeRef::Custom(*syntax)),
            PatternKind::Var(_) | PatternKind::Discard => return b.clone(),
            PatternKind::Typed { ty, .. } => return self.kconv(ty, &HashMap::new()),
            PatternKind::Named { pattern, .. } | PatternKind::Keyed { pattern, .. } => {
                return self.member_for_ty(pattern, b);
            }
            PatternKind::Int { .. } => prim(BuiltinType::Int),
            PatternKind::Float { .. } => prim(BuiltinType::Float),
            PatternKind::String(_) | PatternKind::Prefix { .. } => prim(BuiltinType::String),
            PatternKind::BitArray(_) => prim(BuiltinType::BitArray),
            PatternKind::Constructor { ctor, .. } => Head::Named(TypeRef::Custom(ctor.ty)),
            PatternKind::Tuple(_) | PatternKind::Data { .. } => {
                Head::Shape(q.data_shape().unwrap())
            }
            PatternKind::List { .. } => Head::Named(TypeRef::Builtin(BuiltinType::List)),
            PatternKind::Error(_) => return Ty::Top,
        };
        let m = one_member(b, head).unwrap_or(Ty::Top);
        match coverage_literal(q) {
            Some(t) => display::known_inter(&self.s, vec![m, t]),
            None => m,
        }
    }

    /// Names in patterns: when `q` is fitted to a value with the
    /// known type `b`, its names get their known types. A catch-all gets
    /// `b`; any other pattern takes the member of `b` with its type
    /// constructor, and its parts get the parts of that member. `x: T` gets
    /// `T`, whatever the value.
    #[allow(
        clippy::unwrap_used,
        reason = "not yet total: a rule the types do not carry yet"
    )]
    pub fn fit_known(&mut self, q: &Pattern, b: &Knowledge, in_case: bool) {
        let prim = |t| Ty::named(TypeRef::Builtin(t), Vec::new());
        match &q.kind {
            PatternKind::Quote {
                syntax, captures, ..
            } => {
                let one = Ty::named(TypeRef::Custom(*syntax), Vec::new());
                for (many, pattern) in captures {
                    let ty = if *many {
                        Ty::named(TypeRef::Builtin(BuiltinType::List), vec![one.clone()])
                    } else {
                        one.clone()
                    };
                    self.fit_known(pattern, &Knowledge::certain(ty), in_case);
                }
            }
            PatternKind::Keyed { pattern, .. } => self.fit_known(pattern, b, in_case),
            PatternKind::Var(x) => self.kbind(x.var, b.clone(), in_case),
            PatternKind::Typed {
                binder: Some(x),
                ty,
            } => {
                let k = self.kconv(ty, &HashMap::new());
                self.kbind(x.var, Knowledge::certain(k), in_case);
            }
            PatternKind::Named { binder, pattern } => {
                let k = self.member_for(pattern, b);
                self.kbind(binder.var, k, in_case);
                self.fit_known(pattern, b, in_case);
            }
            PatternKind::Prefix { rest: Some(x), .. } => {
                self.kbind(
                    x.var,
                    Knowledge::certain(prim(BuiltinType::String)),
                    in_case,
                );
            }
            PatternKind::Constructor { ctor, args, spread } => {
                let kctor = b.member(Head::Named(TypeRef::Custom(ctor.ty)));
                let n = match &self.p.ty(ctor.ty).body {
                    TypeBody::Custom(cs) => cs[ctor.index as usize].fields.len(),
                    TypeBody::Alias(_) => 0,
                };
                let fields: Vec<(Option<String>, Knowledge)> = (0..n)
                    .map(|i| {
                        let label = match &self.p.ty(ctor.ty).body {
                            TypeBody::Custom(cs) => cs[ctor.index as usize].fields[i]
                                .label
                                .as_ref()
                                .map(|l| l.name.clone()),
                            TypeBody::Alias(_) => None,
                        };
                        let k = kctor.map(|t| match t {
                            Ty::Con(_, _, xs) => self.field_known(*ctor, i, Some(xs)),
                            _ => Ty::Top,
                        });
                        (label, k)
                    })
                    .collect();
                for (arg, i) in self.match_fields(
                    q.span,
                    &fields
                        .iter()
                        .map(|(l, k)| (l.clone(), k.hint.clone()))
                        .collect::<Vec<_>>(),
                    args,
                    *spread,
                ) {
                    let k = fields[i].1.clone();
                    self.fit_known(arg, &k, in_case);
                }
            }
            PatternKind::Tuple(ps) | PatternKind::Data { parts: ps, .. } => {
                let data = b.member(Head::Shape(q.data_shape().unwrap()));
                for (i, x) in ps.iter().enumerate() {
                    self.fit_known(x, &data.part(i), in_case);
                }
            }
            PatternKind::List { items, rest } => {
                let list = b.member(Head::Named(TypeRef::Builtin(BuiltinType::List)));
                let e = list.part(0);
                for x in items {
                    self.fit_known(x, &e, in_case);
                }
                if let Some(Some(x)) = rest {
                    self.kbind(x.var, list, in_case);
                }
            }
            PatternKind::BitArray(segs) => {
                for s in segs {
                    let k = match s.format.as_ref() {
                        None => prim(BuiltinType::Int),
                        Some(f) => format_prim(&f.name.name).map_or(Ty::Top, prim),
                    };
                    self.fit_known(&s.value, &Knowledge::certain(k), in_case);
                }
            }
            PatternKind::Error(ps) => {
                for x in ps {
                    self.fit_known(x, &Knowledge::unknown(), in_case);
                }
            }
            _ => {}
        }
    }

    /// What is written in a value, as a known type: the known type
    /// of a name inside the value of its own binding, and of a top-level
    /// name of the same group. The body of a function is not looked at.
    #[allow(
        clippy::expect_used,
        reason = "not yet total: negative literal; written known type produced no result"
    )]
    pub fn written_known(&self, e: &Expr) -> Ty {
        enum Task<'a> {
            Visit(&'a Expr),
            Tuple(usize),
        }
        let mut todo = vec![Task::Visit(e)];
        let mut values = Vec::new();
        while let Some(task) = todo.pop() {
            match task {
                Task::Visit(e) => {
                    let prim = |t| Ty::named(TypeRef::Builtin(t), Vec::new());
                    match &e.kind {
                        ExprKind::Int(n) => {
                            values.push(scalar_literal(BuiltinType::Int, n.to_string()))
                        }
                        ExprKind::Float(_) => values.push(prim(BuiltinType::Float)),
                        ExprKind::String(s) => {
                            values.push(scalar_literal(BuiltinType::String, s.clone()))
                        }
                        ExprKind::BitArray(_) => values.push(prim(BuiltinType::BitArray)),
                        ExprKind::Unary {
                            op: ilang_syntax::ast::UnOp::Neg,
                            expr,
                        } if neg_literal(expr).is_some() => {
                            values.push(scalar_literal(
                                BuiltinType::Int,
                                neg_literal(expr).expect("negative literal"),
                            ));
                        }
                        ExprKind::Unary { op, .. } => values.push(prim(match op {
                            ilang_syntax::ast::UnOp::Neg => BuiltinType::Int,
                            ilang_syntax::ast::UnOp::NegFloat => BuiltinType::Float,
                        })),
                        ExprKind::Tuple(items) => {
                            todo.push(Task::Tuple(items.len()));
                            todo.extend(items.iter().rev().map(Task::Visit));
                        }
                        ExprKind::Block(b) => match b.stmts.as_slice() {
                            [Stmt::Expr(x)] => todo.push(Task::Visit(x)),
                            _ => values.push(Ty::Top),
                        },
                        ExprKind::Fn(f) => values.push(self.fn_known_ty(f, &[], Ty::Top)),
                        _ => values.push(Ty::Top),
                    }
                }
                Task::Tuple(n) => {
                    let parts = values.split_off(values.len() - n);
                    values.push(Ty::tuple(parts));
                }
            }
        }
        assert_eq!(values.len(), 1, "written known type left multiple results");
        values.pop().expect("written known type produced no result")
    }

    /// The known type of a function expression: its labels; for each
    /// parameter, the type written at its top, or else the one from the
    /// expected type in `expected`, or else `_`; and the written `->` part,
    /// or else `body`.
    pub fn fn_known(&self, f: &Function, expected: &[Knowledge], body: Knowledge) -> Knowledge {
        Knowledge {
            hint: self.fn_known_ty(
                f,
                &expected.iter().map(|k| k.hint.clone()).collect::<Vec<_>>(),
                body.hint,
            ),
            fact: {
                let fact = self.fn_known_ty(
                    f,
                    &expected.iter().map(|k| k.fact.clone()).collect::<Vec<_>>(),
                    body.fact,
                );
                // A result that is not written is the fact of the body.
                if f.ret.is_some() {
                    no_widened_facts(&fact)
                } else {
                    fact
                }
            },
        }
    }

    fn fn_known_ty(&self, f: &Function, expected: &[Ty], body: Ty) -> Ty {
        let local = HashMap::new();
        let params = f
            .params
            .iter()
            .filter_map(|p| match p {
                Param::Pattern { pattern, label } => Some((pattern, label)),
                Param::Env { .. } => None,
            })
            .enumerate()
            .map(|(i, (pattern, label))| {
                let k = match top_written(pattern) {
                    Some(t) => self.kconv(t, &local),
                    None => expected.get(i).cloned().unwrap_or(Ty::Top),
                };
                (label.clone(), k)
            })
            .collect();
        let (ret, env) = match &f.ret {
            Some(r) => (
                self.kconv(&r.value, &local),
                r.env.as_ref().map_or(Ty::Never, |t| self.kconv(t, &local)),
            ),
            None => (body, Ty::Top),
        };
        Ty::Fn(Box::new(FnTy::new(params, ret, env)))
    }

    /// The known types of the names of a binding inside its own value, and
    /// of a top-level binding inside its group: from `x: T` at the
    /// top of the pattern, or else from what is written in the value.
    pub fn own_known(&mut self, b: &Binding) {
        let k = match top_written(&b.pattern) {
            Some(t) => self.kconv(t, &HashMap::new()),
            None => self.written_known(&b.value),
        };
        let k = Knowledge {
            fact: no_widened_facts(&k),
            hint: k,
        };
        self.fit_known(&b.pattern, &k, false);
    }

    /// The expected type of the value of a binding: `T` when the
    /// pattern has `x: T` at its top.
    pub fn binding_expected(&self, b: &Binding) -> Knowledge {
        Knowledge::certain(
            top_written(&b.pattern).map_or(Ty::Top, |t| self.kconv(t, &HashMap::new())),
        )
    }
}

/// A written type with no facts in the results of its functions that
/// come from a type variable. Inference may give a type variable in a
/// result more values than the written type says (`<A>(x : A) -> A { 1 }`
/// gives `1`), so such a part is `_`. A function whose type is inferred
/// shows those values in its scheme.
fn no_widened_facts(t: &Ty) -> Ty {
    fn unknown_vars(t: &Ty) -> Ty {
        match t {
            Ty::Var(_) => Ty::Top,
            Ty::Con(h, values, xs) => {
                Ty::Con(*h, values.clone(), xs.iter().map(unknown_vars).collect())
            }
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: unknown_vars(&f.param),
                labels: f.labels.clone(),
                ret: unknown_vars(&f.ret),
                env: unknown_vars(&f.env),
            })),
            Ty::Union(ms) => Ty::Union(ms.iter().map(unknown_vars).collect()),
            Ty::Inter(ms) => Ty::Inter(ms.iter().map(unknown_vars).collect()),
            Ty::Diff(a, h) => Ty::Diff(Box::new(unknown_vars(a)), h.clone()),
            Ty::Both(a, b) => Ty::Both(Box::new(unknown_vars(a)), Box::new(unknown_vars(b))),
            Ty::Never | Ty::Top => t.clone(),
        }
    }
    match t {
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: f.param.clone(),
            labels: f.labels.clone(),
            ret: unknown_vars(&f.ret),
            env: f.env.clone(),
        })),
        Ty::Con(h, values, xs) => Ty::Con(
            *h,
            values.clone(),
            xs.iter().map(no_widened_facts).collect(),
        ),
        Ty::Union(ms) => Ty::Union(ms.iter().map(no_widened_facts).collect()),
        Ty::Inter(ms) => Ty::Inter(ms.iter().map(no_widened_facts).collect()),
        t => t.clone(),
    }
}

/// The type variables of `t`.
fn ty_vars(t: &Ty, out: &mut Vec<V>) {
    match t {
        Ty::Var(v) => {
            if !out.contains(v) {
                out.push(*v);
            }
        }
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

/// The type of the value of a segment with the format `name`, when
/// there is such a format.
pub(super) fn format_prim(name: &str) -> Option<BuiltinType> {
    let int = |s: &str| {
        let (digits, end) = match s.strip_suffix("be").or_else(|| s.strip_suffix("le")) {
            Some(d) => (d, true),
            None => (s, false),
        };
        let n: u32 = match digits.parse() {
            Ok(n) if !digits.starts_with('0') && digits.bytes().all(|b| b.is_ascii_digit()) => n,
            _ => return false,
        };
        if end {
            n >= 16 && n.is_multiple_of(8)
        } else {
            n >= 1 && (n <= 8 || !n.is_multiple_of(8))
        }
    };
    Some(match name {
        "u" | "i" => BuiltinType::Int,
        "bits" | "bytes" => BuiltinType::BitArray,
        "f16be" | "f16le" | "f32be" | "f32le" | "f64be" | "f64le" => BuiltinType::Float,
        "utf8" | "utf16be" | "utf16le" | "utf32be" | "utf32le" => BuiltinType::String,
        "utf8_codepoint" | "utf16be_codepoint" | "utf16le_codepoint" | "utf32be_codepoint"
        | "utf32le_codepoint" => BuiltinType::UtfCodepoint,
        _ if name
            .strip_prefix('u')
            .or_else(|| name.strip_prefix('i'))
            .is_some_and(int) =>
        {
            BuiltinType::Int
        }
        _ => return None,
    })
}

/// Only covariant facts may widen without changing callback requirements.
pub(super) fn whole_lits(s: &super::solve::Solver, t: &Ty) -> Ty {
    match t {
        Ty::Never => Ty::Top,
        Ty::Con(h, values, xs) => Ty::Con(
            *h,
            if t.scalar().is_some() {
                super::lits::ValueSet::ALL
            } else {
                values.clone()
            },
            xs.iter()
                .zip(s.variances(*h, xs.len()))
                .map(|(x, v)| {
                    if v == super::Variance::Co {
                        whole_lits(s, x)
                    } else {
                        Ty::Top
                    }
                })
                .collect(),
        ),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: Ty::Top,
            labels: f.labels.clone(),
            ret: whole_lits(s, &f.ret),
            env: Ty::Top,
        })),
        Ty::Union(ms) => display::known_union(s, ms.iter().map(|t| whole_lits(s, t)).collect()),
        Ty::Inter(ms) => display::known_inter(s, ms.iter().map(|t| whole_lits(s, t)).collect()),
        Ty::Diff(a, h)
            if h.iter()
                .any(|t| t.scalar().is_some() && !t.values().is_all()) =>
        {
            whole_lits(s, a)
        }
        Ty::Diff(a, h) => display::known_diff(s, whole_lits(s, a), h.clone()),
        Ty::Both(..) => Ty::Top,
        t => t.clone(),
    }
}

/// Inputs absent even after all argument facts (including callback results)
/// have been matched: the service environment and a later caller's inputs.
fn unshown_inputs(s: &super::solve::Solver, f: &FnTy) -> Vec<V> {
    let mut unshown = f.clone();
    unshown.param = Ty::tuple(Vec::new());
    hidden_inputs(s, &unshown)
}

/// Inputs not shown by a covariant structural part of an actual argument.
pub(super) fn hidden_inputs(s: &super::solve::Solver, f: &FnTy) -> Vec<V> {
    fn walk(s: &super::solve::Solver, t: &Ty, given: bool, shown: bool, out: &mut Vec<V>) {
        match t {
            Ty::Var(v) if given && !shown => {
                if !out.contains(v) {
                    out.push(*v);
                }
            }
            Ty::Con(h, _, xs) => {
                for (x, v) in xs.iter().zip(s.variances(*h, xs.len())) {
                    match v {
                        super::Variance::Co => walk(s, x, given, shown, out),
                        super::Variance::Contra => walk(s, x, !given, false, out),
                        _ => walk(s, x, true, false, out),
                    }
                }
            }
            Ty::Fn(f) => {
                walk(s, &f.param, !given, false, out);
                walk(s, &f.ret, given, false, out);
                // A callback gets its services from the called function;
                // a returned function gets them from a later caller.
                walk(s, &f.env, !given, false, out);
            }
            Ty::Union(ms) | Ty::Inter(ms) => {
                for t in ms {
                    walk(s, t, given, shown, out);
                }
            }
            Ty::Diff(a, h) => {
                walk(s, a, given, shown, out);
                for t in h {
                    walk(s, t, given, shown, out);
                }
            }
            Ty::Both(a, b) => {
                walk(s, a, true, false, out);
                walk(s, b, true, false, out);
            }
            _ => {}
        }
    }
    let mut out = Vec::new();
    walk(s, &f.param, true, true, &mut out);
    walk(s, &f.ret, false, false, &mut out);
    walk(s, &f.env, true, false, &mut out);
    out
}

/// A scalar singleton uses the same canonical text in inference and coverage.
#[allow(
    clippy::unwrap_used,
    reason = "not yet total: a rule the types do not carry yet"
)]
pub(super) fn scalar_literal(b: BuiltinType, text: String) -> Ty {
    Ty::lit(b, ValueSet::only([text.into()]).unwrap())
}

fn coverage_literal(q: &Pattern) -> Option<Ty> {
    match super::coverage::literal(q)? {
        super::coverage::Lit::Int(n) => Some(scalar_literal(BuiltinType::Int, n)),
        super::coverage::Lit::Str(s) => Some(scalar_literal(BuiltinType::String, s)),
        _ => None,
    }
}

/// Only brace groups around an unsigned literal are transparent to unary minus.
pub(super) fn neg_literal(mut e: &Expr) -> Option<String> {
    loop {
        match &e.kind {
            ExprKind::Int(n) => return Some(super::lits::int_text(true, n)),
            ExprKind::Block(b) => match b.stmts.as_slice() {
                [Stmt::Expr(inner)] => e = inner,
                _ => return None,
            },
            _ => return None,
        }
    }
}

#[cfg(test)]
mod literal_known_tests {
    use super::*;

    #[test]
    fn callback_need_entries_follow_their_service_variance() {
        let read = TypeId(0);
        let write = TypeId(1);
        let mut s = super::super::solve::Solver::new(
            std::collections::HashMap::from([
                (read, vec![super::super::Variance::Co]),
                (write, vec![super::super::Variance::Contra]),
            ]),
            Vec::new(),
        );
        let read_value = s.fresh();
        let written_value = s.fresh();
        let need = s.env_union(vec![
            Ty::named(TypeRef::Custom(read), vec![read_value]),
            Ty::named(TypeRef::Custom(write), vec![written_value]),
        ]);
        let callback = Ty::Fn(Box::new(FnTy::new(Vec::new(), Ty::Never, need)));
        let take = FnTy::new(vec![(None, callback.clone())], Ty::Never, Ty::Never);
        // A callback sends values through Write; Read gets values from the
        // callee's provider, so it is not a hidden input to that callee.
        assert_eq!(hidden_inputs(&s, &take), [V(1)]);
        let give = FnTy::new(Vec::new(), callback, Ty::Never);
        assert_eq!(hidden_inputs(&s, &give), [V(0)]);
    }

    #[test]
    fn hidden_values_erase_constructors_but_keep_access_hints_and_outer_shapes() {
        let program = Program::default();
        let sources = ilang_package::Sources::default();
        let mut c = Checker::new(&program, &sources);
        let a = c.s.fresh();
        let zero = Knowledge::certain(scalar_literal(BuiltinType::Int, "0".into()));
        let int = Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new());
        let identity = Knowledge::certain(Ty::Fn(Box::new(FnTy::new(
            vec![(None, a.clone())],
            a.clone(),
            Ty::Never,
        ))));
        assert_eq!(
            c.call_known(&identity, std::slice::from_ref(&zero)).fact,
            zero.fact
        );
        let service = Knowledge::certain(Ty::Fn(Box::new(FnTy::new(
            vec![(None, a.clone())],
            Ty::tuple(vec![a.clone()]),
            a.clone(),
        ))));
        let result = c.call_known(&service, std::slice::from_ref(&zero));
        assert_eq!(result.hint, Ty::tuple(vec![int]));
        assert_eq!(result.fact, Ty::tuple(vec![Ty::Top]));
        let later = Knowledge::certain(Ty::Fn(Box::new(FnTy::new(
            vec![(None, a.clone())],
            Ty::Fn(Box::new(FnTy::new(vec![(None, a.clone())], a, Ty::Never))),
            Ty::Never,
        ))));
        let result = c.call_known(&later, &[zero]);
        assert_eq!(
            one_fn(&result.fact).unwrap().param,
            Ty::tuple(vec![Ty::Top])
        );
        assert_eq!(one_fn(&result.fact).unwrap().ret, Ty::Top);
    }

    #[test]
    fn hidden_inputs_and_recursive_widening() {
        // Hidden callback outputs and needs may widen; input requirements must stay exact.
        let s = super::super::solve::Solver::new(Default::default(), Vec::new());
        let f = FnTy::new(
            vec![(
                None,
                Ty::Fn(Box::new(FnTy::new(
                    vec![(None, Ty::Var(V(0)))],
                    Ty::Var(V(1)),
                    Ty::Never,
                ))),
            )],
            Ty::Var(V(2)),
            Ty::Var(V(3)),
        );
        assert_eq!(hidden_inputs(&s, &f), [V(1), V(3)]);
        let lit = Ty::lit(
            BuiltinType::Int,
            super::super::lits::ValueSet::only([std::sync::Arc::from("0")]).unwrap(),
        );
        assert_eq!(
            whole_lits(&s, &Ty::tuple(vec![lit.clone(), Ty::Never])),
            Ty::tuple(vec![
                Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new()),
                Ty::Top
            ])
        );
        let a = Ty::Diff(
            Box::new(Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new())),
            vec![lit.clone()],
        );
        assert!(disjoint(&lit, &a));
        assert_eq!(members(&Ty::Inter(vec![lit.clone(), a])), Vec::<Ty>::new());
    }
}
