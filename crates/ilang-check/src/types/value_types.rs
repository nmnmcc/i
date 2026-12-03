//! Permanent value reads use immutable candidates and checked solver trials
//! (a binding's type is inferred once). Nothing here inspects a runtime value.
use super::infer::Checker;
use super::solve::Solver;
use super::{FnTy, ShownType, Ty, V};
use crate::code;
use crate::hir::*;
use ilang_syntax::span::Span;
use std::collections::{HashMap, HashSet};

#[derive(Clone, Debug)]
pub(super) enum Read {
    Ready(Ty),
    Failed,
}
#[derive(Clone, Debug)]
pub(super) struct Fixed {
    pub ty: Ty,
    pub module: ModuleId,
    pub span: Span,
}
#[derive(Clone, Default)]
pub(super) struct Reads {
    pub prepared: bool,
    pub templates: HashMap<TypeId, super::alias::Template>,
    pub queue: std::collections::BTreeSet<TypeId>,
    pub remaining: Vec<usize>,
    pub alias_waiters: Vec<Vec<TypeId>>,
    pub read_waiters: HashMap<OfId, Vec<TypeId>>,
    pub sites: HashMap<OfId, Read>,
    pub fixed: HashMap<V, Fixed>,
    pub aliases: HashMap<TypeId, Option<()>>,
    pub completed: HashMap<DefId, Result<Ty, &'static str>>,
    pub sources: HashSet<DefId>,
    pub source_sites: HashMap<DefId, Vec<OfId>>,
    pub pending_sites: Vec<Vec<OfId>>,
    pub boundary: usize,
    pub error_start: usize,
}

impl Reads {
    pub(super) fn release_aliases(&mut self, ids: Vec<TypeId>) {
        for id in ids {
            self.remaining[id.0 as usize] -= 1;
            if self.remaining[id.0 as usize] == 0 {
                self.queue.insert(id);
            }
        }
    }
    fn set(&mut self, site: OfId, read: Read) {
        self.sites.insert(site, read);
        let ids = self.read_waiters.remove(&site).unwrap_or_default();
        self.release_aliases(ids);
    }
}

struct Closure<'a> {
    s: &'a Solver,
    fixed: &'a HashMap<V, Fixed>,
    boundary: usize,
    level: u32,
    open: bool,
    visiting: HashSet<V>,
    pub equations: HashMap<V, Ty>,
}

impl<'a> Closure<'a> {
    fn new(
        s: &'a Solver,
        fixed: &'a HashMap<V, Fixed>,
        boundary: usize,
        level: u32,
        open: bool,
    ) -> Self {
        Self {
            s,
            fixed,
            boundary,
            level,
            open,
            visiting: HashSet::new(),
            equations: HashMap::new(),
        }
    }

    fn bounds(&self, root: V) -> Result<(Vec<V>, Vec<Ty>), &'static str> {
        let mut vars = Vec::new();
        let mut bounds = Vec::new();
        let mut stack = vec![root];
        let mut seen = HashSet::new();
        while let Some(v) = stack.pop() {
            if !seen.insert(v) {
                continue;
            }
            if let Some(f) = self.fixed.get(&v) {
                bounds.push(f.ty.clone());
                continue;
            }
            let st = &self.s.vars[v.0 as usize];
            if st.level > self.level {
                return Err(code::VALUE_TYPE_OPEN);
            }
            if self.open || (v.0 as usize) < self.boundary {
                return Err(code::VALUE_TYPE_NOT_FIXED);
            }
            vars.push(v);
            stack.extend(st.from.iter().copied());
            for t in &st.lower {
                if let Ty::Var(w) = t {
                    stack.push(*w);
                } else {
                    bounds.push(t.clone());
                }
            }
        }
        if bounds.is_empty() {
            return Err(code::VALUE_TYPE_NOT_FIXED);
        }
        Ok((vars, bounds))
    }

    fn reaches(&self, start: V, target: V) -> bool {
        let mut stack = vec![start];
        let mut seen = HashSet::new();
        while let Some(v) = stack.pop() {
            if v == target {
                return true;
            }
            if !seen.insert(v) || self.fixed.contains_key(&v) {
                continue;
            }
            let st = &self.s.vars[v.0 as usize];
            stack.extend(st.from.iter().copied());
            stack.extend(
                st.lower
                    .iter()
                    .filter_map(|t| if let Ty::Var(v) = t { Some(*v) } else { None }),
            );
        }
        false
    }

    fn close(&mut self, t: &Ty) -> Result<Ty, &'static str> {
        match t {
            Ty::Var(v) => {
                if let Some(f) = self.fixed.get(v) {
                    return Ok(f.ty.clone());
                }
                if let Some(t) = self.equations.get(v) {
                    return Ok(t.clone());
                }
                let (vars, bounds) = self.bounds(*v)?;
                if vars.iter().any(|v| self.visiting.contains(v)) {
                    return Err(code::VALUE_TYPE_NOT_FIXED);
                }
                let component = vars
                    .iter()
                    .copied()
                    .filter(|w| self.reaches(*w, *v))
                    .collect::<Vec<_>>();
                self.visiting.extend(component.iter().copied());
                let closed = bounds
                    .iter()
                    .map(|b| self.close(b))
                    .collect::<Result<Vec<_>, _>>()?;
                let t = self.normalize(Ty::Union(closed))?;
                for w in component {
                    self.visiting.remove(&w);
                    self.equations.insert(w, t.clone());
                }
                // A predecessor may have a strictly smaller closed candidate.
                // Only a pure-variable SCC has the same candidate on all nodes.
                for w in vars {
                    if w != *v && !self.equations.contains_key(&w) {
                        self.close(&Ty::Var(w))?;
                    }
                }
                Ok(t)
            }
            Ty::Top => Err(code::VALUE_TYPE_OPEN),
            Ty::Never => Ok(Ty::Never),
            Ty::Con(h, values, args) => Ok(Ty::Con(
                *h,
                values.clone(),
                args.iter()
                    .map(|t| self.close(t))
                    .collect::<Result<_, _>>()?,
            )),
            Ty::Fn(f) => Ok(Ty::Fn(Box::new(FnTy {
                param: self.close(&f.param)?,
                labels: f.labels.clone(),
                ret: self.close(&f.ret)?,
                env: self.close(&f.env)?,
            }))),
            Ty::Union(ts) => {
                let ts = ts.iter().map(|t| self.close(t)).collect::<Result<_, _>>()?;
                self.normalize(Ty::Union(ts))
            }
            Ty::Inter(ts) => {
                let ts = ts.iter().map(|t| self.close(t)).collect::<Result<_, _>>()?;
                self.normalize(Ty::Inter(ts))
            }
            Ty::Diff(t, ts) => {
                let t = self.close(t)?;
                let ts = ts.iter().map(|t| self.close(t)).collect::<Result<_, _>>()?;
                self.normalize(Ty::Diff(Box::new(t), ts))
            }
            Ty::Both(a, b) => {
                let a = self.close(a)?;
                let b = self.close(b)?;
                if closed_equal(self.s, &a, &b) {
                    Ok(a)
                } else {
                    Err(code::VALUE_TYPE_NOT_FIXED)
                }
            }
        }
    }

    /// Annotation schemes retain quantified variables. Only weak parts are
    /// completion demands; their candidates use the same immutable snapshot.
    fn annotation(&mut self, t: &Ty) -> Result<Ty, &'static str> {
        Ok(match t {
            Ty::Var(v) if self.s.vars[v.0 as usize].level > self.level => t.clone(),
            Ty::Var(_) => self.close(t)?,
            Ty::Con(h, values, ts) => Ty::Con(
                *h,
                values.clone(),
                ts.iter()
                    .map(|t| self.annotation(t))
                    .collect::<Result<_, _>>()?,
            ),
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: self.annotation(&f.param)?,
                labels: f.labels.clone(),
                ret: self.annotation(&f.ret)?,
                env: self.annotation(&f.env)?,
            })),
            Ty::Union(ts) => Ty::Union(
                ts.iter()
                    .map(|t| self.annotation(t))
                    .collect::<Result<_, _>>()?,
            ),
            Ty::Inter(ts) => Ty::Inter(
                ts.iter()
                    .map(|t| self.annotation(t))
                    .collect::<Result<_, _>>()?,
            ),
            Ty::Diff(t, ts) => Ty::Diff(
                Box::new(self.annotation(t)?),
                ts.iter()
                    .map(|t| self.annotation(t))
                    .collect::<Result<_, _>>()?,
            ),
            Ty::Both(a, b) => {
                Ty::Both(Box::new(self.annotation(a)?), Box::new(self.annotation(b)?))
            }
            Ty::Top | Ty::Never => t.clone(),
        })
    }

    fn normalize(&self, t: Ty) -> Result<Ty, &'static str> {
        normalize_closed(self.s, t)
    }
}

fn contains_var(t: &Ty) -> bool {
    match t {
        Ty::Var(_) | Ty::Top => true,
        Ty::Con(_, _, ts) | Ty::Union(ts) | Ty::Inter(ts) => ts.iter().any(contains_var),
        Ty::Fn(f) => contains_var(&f.param) || [&f.ret, &f.env].into_iter().any(contains_var),
        Ty::Diff(t, ts) => contains_var(t) || ts.iter().any(contains_var),
        Ty::Both(a, b) => contains_var(a) || contains_var(b),
        Ty::Never => false,
    }
}

fn closed_equal(s: &Solver, a: &Ty, b: &Ty) -> bool {
    if a == b {
        return true;
    }
    let mut scratch = s.for_closed_types();
    scratch.constrain(a, b);
    scratch.constrain(b, a);
    scratch.failures.is_empty()
}

/// Substitute fixed forms without reading any live bound. Remaining variables
/// have no known shape, including variables narrowed by expected/flow facts.
fn shape(t: &Ty, fixed: &HashMap<V, Fixed>) -> Ty {
    match t {
        Ty::Var(v) => fixed.get(v).map_or(Ty::Top, |f| f.ty.clone()),
        Ty::Con(h, values, ts) => Ty::Con(
            *h,
            values.clone(),
            ts.iter().map(|t| shape(t, fixed)).collect(),
        ),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: shape(&f.param, fixed),
            labels: f.labels.clone(),
            ret: shape(&f.ret, fixed),
            env: shape(&f.env, fixed),
        })),
        Ty::Union(ts) => Ty::Union(ts.iter().map(|t| shape(t, fixed)).collect()),
        Ty::Inter(ts) => Ty::Inter(ts.iter().map(|t| shape(t, fixed)).collect()),
        Ty::Diff(t, ts) => Ty::Diff(
            Box::new(shape(t, fixed)),
            ts.iter().map(|t| shape(t, fixed)).collect(),
        ),
        Ty::Both(a, b) => Ty::Both(Box::new(shape(a, fixed)), Box::new(shape(b, fixed))),
        Ty::Never | Ty::Top => t.clone(),
    }
}

fn normalize_closed(s: &Solver, t: Ty) -> Result<Ty, &'static str> {
    if contains_var(&t) {
        return Err(code::VALUE_TYPE_NOT_FIXED);
    }
    let mut scratch = s.for_closed_types();
    let t = super::alias::normalize(&mut scratch, t);
    if scratch.failures.is_empty() {
        Ok(t)
    } else {
        Err(code::VALUE_TYPE_NOT_FIXED)
    }
}

fn completed(
    t: &Ty,
    s: &Solver,
    fixed: &HashMap<V, Fixed>,
    level: u32,
) -> Result<Ty, &'static str> {
    let t = completed_in(t, s, fixed, level)?;
    // Closed algebraic parts produced by a merged skeleton are normalized too.
    match &t {
        Ty::Con(_, _, ts) if ts.is_empty() => Ok(t),
        Ty::Never => Ok(t),
        _ => normalize_closed(s, t),
    }
}

fn completed_in(
    t: &Ty,
    s: &Solver,
    fixed: &HashMap<V, Fixed>,
    level: u32,
) -> Result<Ty, &'static str> {
    match t {
        Ty::Var(v) if !fixed.contains_key(v) => Err(if s.vars[v.0 as usize].level > level {
            code::VALUE_TYPE_OPEN
        } else {
            code::VALUE_TYPE_NOT_FIXED
        }),
        Ty::Var(v) => Ok(fixed[v].ty.clone()),
        Ty::Con(h, values, ts) => Ok(Ty::Con(
            *h,
            values.clone(),
            ts.iter()
                .map(|t| completed_in(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Fn(f) => Ok(Ty::Fn(Box::new(FnTy {
            param: completed_in(&f.param, s, fixed, level)?,
            labels: f.labels.clone(),
            ret: completed_in(&f.ret, s, fixed, level)?,
            env: completed_in(&f.env, s, fixed, level)?,
        }))),
        Ty::Union(ts) => Ok(Ty::Union(
            ts.iter()
                .map(|t| completed_in(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Inter(ts) => Ok(Ty::Inter(
            ts.iter()
                .map(|t| completed_in(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Diff(t, ts) => Ok(Ty::Diff(
            Box::new(completed_in(t, s, fixed, level)?),
            ts.iter()
                .map(|t| completed_in(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Both(a, b) => {
            let a = completed_in(a, s, fixed, level)?;
            let b = completed_in(b, s, fixed, level)?;
            if closed_equal(s, &a, &b) {
                Ok(a)
            } else {
                Err(code::VALUE_TYPE_NOT_FIXED)
            }
        }
        Ty::Never => Ok(Ty::Never),
        Ty::Top => Err(code::VALUE_TYPE_OPEN),
    }
}

impl Checker<'_> {
    pub(super) fn initialize_reads(&mut self) {
        if self.p.of_sites.is_empty() {
            return;
        }
        self.reads.sources = self
            .p
            .of_sites
            .iter()
            .filter_map(|s| {
                if let ValueRef::Def(d) = s.value {
                    Some(d)
                } else {
                    None
                }
            })
            .collect();
        self.reads
            .pending_sites
            .resize(self.p.modules.len(), Vec::new());
        for (i, site) in self.p.of_sites.iter().enumerate() {
            let ValueRef::Def(d) = site.value else {
                continue;
            };
            self.reads
                .source_sites
                .entry(d)
                .or_default()
                .push(OfId(i as u32));
            if site.permanent
                && (d.module != site.module
                    || !matches!(self.p.def(d).kind, DefKind::Binding { .. }))
            {
                self.reads.pending_sites[site.module.0 as usize].push(OfId(i as u32));
            }
        }
        for site in &self.p.failed_reads {
            self.reads.set(*site, Read::Failed);
        }
        for (id, scheme) in &self.defs {
            if !self.reads.sources.contains(id) {
                continue;
            }
            self.reads.completed.insert(
                *id,
                completed(&scheme.ty, &self.s, &self.reads.fixed, scheme.level),
            );
        }
    }

    pub(super) fn read_shape(&self, value: ValueRef, site: OfId) -> Ty {
        if let Some(Read::Ready(t)) = self.reads.sites.get(&site) {
            return t.clone();
        }
        let scheme = match value {
            ValueRef::Local(v) => self.locals.get(&v),
            ValueRef::Def(d) => self.defs.get(&d),
            ValueRef::Ctor(_) => None,
        };
        scheme.map_or(Ty::Top, |scheme| {
            let principal = if scheme.level == u32::MAX {
                scheme.ty.clone()
            } else {
                super::display::simplify(&self.s, &scheme.ty, Some(scheme.level))
                    .unwrap_or_else(|()| scheme.ty.clone())
            };
            shape(&principal, &self.reads.fixed)
        })
    }

    pub(super) fn read_annotation(&mut self, value: ValueRef, site: OfId) -> Ty {
        if let Some(read) = self.reads.sites.get(&site) {
            let result = match read {
                Read::Ready(t) => t.clone(),
                Read::Failed => Ty::Never,
            };
            return result;
        }
        let scheme = match value {
            ValueRef::Local(v) => self.locals.get(&v),
            ValueRef::Def(d) => self.defs.get(&d),
            ValueRef::Ctor(_) => None,
        }
        .cloned();
        let Some(mut scheme) = scheme else {
            if !self.recovery {
                panic!("scheduled value read {site:?} has no source");
            }
            return Ty::Never;
        };
        if let ValueRef::Def(d) = value
            && self.reads.completed.contains_key(&d)
        {
            match fixed_scheme(&scheme.ty, &self.s, &self.reads.fixed, scheme.level) {
                Ok(t) => scheme.ty = t,
                Err(c) => {
                    self.read_error(site, c);
                    return Ty::Never;
                }
            }
        }
        self.instantiate(&scheme)
    }

    fn read_error(&mut self, site: OfId, c: &'static str) {
        let info = &self.p.of_sites[site.0 as usize];
        let mut message =
            "the value-derived type is still open after source completion".to_string();
        if c == code::VALUE_TYPE_OPEN {
            message = "a permanent alias cannot contain a generalized variable or an unknown type"
                .to_string();
        } else if let ValueRef::Def(d) = info.value {
            // A name of the module of the source completes that source, so a
            // read that is still open has no such name to point to.
            message = format!(
                "the type of {}.{} is still open after source completion; define and export a closed alias next to the source, or write a fully closed source annotation",
                self.p.module(d.module).path,
                self.p.def(d).name
            );
        }
        self.set_module(info.module);
        self.error(c, info.span, message);
        self.reads.set(site, Read::Failed);
    }

    pub(super) fn begin_reads(&mut self, group: &[BindingRef]) {
        self.reads.boundary = self.s.vars.len();
        self.reads.error_start = self.diags.len();
        if group
            .iter()
            .flat_map(|b| &self.p.binding(*b).defs)
            .any(|d| {
                self.reads.source_sites.get(d).is_some_and(|sites| {
                    sites
                        .iter()
                        .any(|site| self.p.of_sites[site.0 as usize].module == d.module)
                })
            })
        {
            self.s.observation = Some((
                self.s.vars.len(),
                self.reads.fixed.keys().copied().collect(),
                Default::default(),
            ));
        }
    }

    pub(super) fn finish_reads(
        &mut self,
        group: &[BindingRef],
        candidates: &HashMap<DefId, super::infer::Scheme>,
    ) {
        if self.p.of_sites.is_empty() {
            return;
        }
        let open = self
            .s
            .observation
            .take()
            .is_some_and(|(_, _, seen)| !seen.borrow().is_empty());
        let failed = self.diags[self.reads.error_start..]
            .iter()
            .any(|d| d.is_error());
        let defs = group
            .iter()
            .flat_map(|b| self.p.binding(*b).defs.iter().copied())
            .collect::<HashSet<_>>();
        if !defs.iter().any(|d| self.reads.sources.contains(d)) {
            return;
        }
        let mut sites = defs
            .iter()
            .flat_map(|d| {
                self.reads
                    .source_sites
                    .get(d)
                    .into_iter()
                    .flatten()
                    .copied()
            })
            .collect::<Vec<_>>();
        sites.sort_by_key(|id| id.0);
        if failed {
            for site in &sites {
                self.reads.set(*site, Read::Failed);
            }
            for d in &defs {
                self.reads
                    .completed
                    .insert(*d, Err(code::VALUE_TYPE_NOT_FIXED));
            }
            self.complete_ready_reads();
            return;
        }
        let completion_start = self.diags.len();
        let has_demands = sites
            .iter()
            .any(|site| self.p.of_sites[site.0 as usize].module == group[0].module);
        if !has_demands {
            for d in defs {
                if !self.reads.sources.contains(&d) {
                    continue;
                }
                if let Some(scheme) = candidates.get(&d) {
                    self.reads.completed.insert(
                        d,
                        completed(&scheme.ty, &self.s, &self.reads.fixed, scheme.level),
                    );
                }
            }
            self.complete_ready_reads();
            return;
        }
        let snapshot = self.s.clone();
        let fixed = self.reads.fixed.clone();
        let mut equations = HashMap::new();
        let mut origins = HashMap::new();
        let mut results = Vec::new();
        for &id in &sites {
            let info = &self.p.of_sites[id.0 as usize];
            if self.reads.sites.contains_key(&id) {
                continue;
            }
            let ValueRef::Def(d) = info.value else {
                continue;
            };
            if d.module != info.module || !defs.contains(&d) {
                continue;
            }
            let Some(scheme) = candidates.get(&d) else {
                continue;
            };
            let mut closure =
                Closure::new(&snapshot, &fixed, self.reads.boundary, scheme.level, open);
            let result = if failed {
                Err(code::VALUE_TYPE_NOT_FIXED)
            } else if info.permanent {
                closure.close(&scheme.ty)
            } else {
                closure.annotation(&scheme.ty)
            };
            match result {
                Ok(t) => {
                    for v in closure.equations.keys() {
                        origins.entry(*v).or_insert((info.module, info.span));
                    }
                    equations.extend(closure.equations);
                    results.push((id, t));
                }
                Err(c) => self.read_error(id, c),
            }
        }
        let trial = if self.diags[completion_start..].iter().any(|d| d.is_error()) {
            None
        } else {
            checked_batch(&snapshot, &equations, self.reads.boundary, &fixed)
        };
        if let Some(trial) = trial {
            self.s = trial;
            for (site, t) in results {
                if self.p.of_sites[site.0 as usize].permanent {
                    self.reads.set(site, Read::Ready(t));
                }
            }
            for (v, ty) in equations {
                let (module, span) = origins[&v];
                self.reads
                    .fixed
                    .entry(v)
                    .or_insert(Fixed { ty, module, span });
            }
        } else {
            for (site, _) in results {
                self.read_error(site, code::VALUE_TYPE_NOT_FIXED);
            }
        }
        for d in defs {
            if !self.reads.sources.contains(&d) {
                continue;
            }
            if let Some(scheme) = candidates.get(&d) {
                let t = completed(&scheme.ty, &self.s, &self.reads.fixed, scheme.level);
                self.reads.completed.insert(d, t);
            }
        }
        self.complete_ready_reads();
    }

    pub(super) fn complete_ready_reads(&mut self) {
        if self.p.of_sites.is_empty() {
            return;
        }
        // Imported reads are observations of completed closed definitions.
        let active_module = self.module;
        let sites = std::mem::take(&mut self.reads.pending_sites[active_module.0 as usize]);
        for site in sites {
            let info = &self.p.of_sites[site.0 as usize];
            if self.reads.sites.contains_key(&site) {
                continue;
            }
            let ValueRef::Def(d) = info.value else {
                continue;
            };
            let Some(result) = self.reads.completed.get(&d).cloned() else {
                self.reads.pending_sites[active_module.0 as usize].push(site);
                continue;
            };
            match result {
                Ok(t) => {
                    self.reads.set(site, Read::Ready(t));
                }
                Err(c) => self.read_error(site, c),
            }
        }
        self.assemble_aliases();
        self.set_module(active_module);
    }
}

fn fixed_scheme(
    t: &Ty,
    s: &Solver,
    fixed: &HashMap<V, Fixed>,
    level: u32,
) -> Result<Ty, &'static str> {
    match t {
        Ty::Var(v) if s.vars[v.0 as usize].level > level => Ok(t.clone()),
        Ty::Var(v) => fixed
            .get(v)
            .map(|f| f.ty.clone())
            .ok_or(code::VALUE_TYPE_NOT_FIXED),
        Ty::Con(h, values, ts) => Ok(Ty::Con(
            *h,
            values.clone(),
            ts.iter()
                .map(|t| fixed_scheme(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Fn(f) => Ok(Ty::Fn(Box::new(FnTy {
            param: fixed_scheme(&f.param, s, fixed, level)?,
            labels: f.labels.clone(),
            ret: fixed_scheme(&f.ret, s, fixed, level)?,
            env: fixed_scheme(&f.env, s, fixed, level)?,
        }))),
        Ty::Union(ts) => Ok(Ty::Union(
            ts.iter()
                .map(|t| fixed_scheme(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Inter(ts) => Ok(Ty::Inter(
            ts.iter()
                .map(|t| fixed_scheme(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Diff(t, ts) => Ok(Ty::Diff(
            Box::new(fixed_scheme(t, s, fixed, level)?),
            ts.iter()
                .map(|t| fixed_scheme(t, s, fixed, level))
                .collect::<Result<_, _>>()?,
        )),
        Ty::Both(a, b) => Ok(Ty::Both(
            Box::new(fixed_scheme(a, s, fixed, level)?),
            Box::new(fixed_scheme(b, s, fixed, level)?),
        )),
        Ty::Never | Ty::Top => Ok(t.clone()),
    }
}

impl Checker<'_> {
    pub(super) fn shown_hidden(&self, t: &ShownType, module: ModuleId, out: &mut Vec<String>) {
        let mut refs = Vec::new();
        t.type_refs(&mut refs);
        for ty in refs {
            if let TypeRef::Custom(id) = ty {
                let def = self.p.ty(id);
                if def.module == module && !def.exported && !out.contains(&def.name) {
                    out.push(def.name.clone());
                }
            }
        }
    }
}

pub(super) fn replace_vars(t: &Ty, map: &HashMap<V, Ty>) -> Ty {
    match t {
        Ty::Var(v) => map.get(v).cloned().unwrap_or_else(|| t.clone()),
        Ty::Con(h, values, ts) => Ty::Con(
            *h,
            values.clone(),
            ts.iter().map(|t| replace_vars(t, map)).collect(),
        ),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: replace_vars(&f.param, map),
            labels: f.labels.clone(),
            ret: replace_vars(&f.ret, map),
            env: replace_vars(&f.env, map),
        })),
        Ty::Union(ts) => Ty::Union(ts.iter().map(|t| replace_vars(t, map)).collect()),
        Ty::Inter(ts) => Ty::Inter(ts.iter().map(|t| replace_vars(t, map)).collect()),
        Ty::Diff(t, ts) => Ty::Diff(
            Box::new(replace_vars(t, map)),
            ts.iter().map(|t| replace_vars(t, map)).collect(),
        ),
        Ty::Both(a, b) => Ty::Both(
            Box::new(replace_vars(a, map)),
            Box::new(replace_vars(b, map)),
        ),
        Ty::Top | Ty::Never => t.clone(),
    }
}

impl Checker<'_> {
    /// Whole-annotation checking precedes instantiation and never reads a live
    /// variable bound. Only the stored principal structural scheme counts.
    pub(super) fn check_value_places(&mut self, t: &Type, pol: super::solve::Pol) {
        fn written(
            c: &Checker<'_>,
            t: &Type,
            map: &HashMap<TyVarId, Ty>,
            seen: &mut HashSet<TypeId>,
        ) -> Ty {
            match &t.kind {
                TypeKind::Of { value, site, .. } => {
                    if let Some(Read::Ready(t)) = c.reads.sites.get(site) {
                        return t.clone();
                    }
                    let s = match value {
                        ValueRef::Local(v) => c.locals.get(v),
                        ValueRef::Def(d) => c.defs.get(d),
                        ValueRef::Ctor(_) => None,
                    };
                    s.map_or(Ty::Top, |scheme| {
                        let principal = if scheme.level == u32::MAX {
                            scheme.ty.clone()
                        } else {
                            super::display::simplify(&c.s, &scheme.ty, Some(scheme.level))
                                .unwrap_or_else(|()| scheme.ty.clone())
                        };
                        replace_vars(
                            &principal,
                            &c.reads
                                .fixed
                                .iter()
                                .map(|(v, f)| (*v, f.ty.clone()))
                                .collect(),
                        )
                    })
                }
                TypeKind::Lit(v) => Ty::literal(v),
                TypeKind::Var(v) => map
                    .get(v)
                    .or_else(|| c.tyvars.get(v))
                    .cloned()
                    // Pure place identities do not allocate solver variables.
                    .unwrap_or(Ty::Var(V(u32::MAX - v.0))),
                TypeKind::Named { ty, args } => {
                    let args = args
                        .iter()
                        .map(|t| written(c, t, map, seen))
                        .collect::<Vec<_>>();
                    if let TypeRef::Custom(id) = ty
                        && let TypeBody::Alias(body) = &c.p.ty(*id).body
                    {
                        if let Some(ty) = c.raw_alias(*id, args.clone()) {
                            return ty;
                        }
                        if !seen.insert(*id) {
                            return Ty::Never;
                        }
                        let map =
                            c.p.ty(*id)
                                .params
                                .iter()
                                .map(|(_, v)| *v)
                                .zip(args)
                                .collect();
                        let ty = written(c, body, &map, seen);
                        seen.remove(id);
                        return ty;
                    }
                    Ty::named(*ty, args)
                }
                TypeKind::Tuple(ts) => {
                    Ty::tuple(ts.iter().map(|t| written(c, t, map, seen)).collect())
                }
                TypeKind::Record { fields } => Ty::record(
                    fields
                        .iter()
                        .map(|(name, ty)| (name.name.clone(), written(c, ty, map, seen)))
                        .collect(),
                ),
                TypeKind::Union(ts) => {
                    Ty::Union(ts.iter().map(|t| written(c, t, map, seen)).collect())
                }
                TypeKind::Inter(ts) => {
                    Ty::Inter(ts.iter().map(|t| written(c, t, map, seen)).collect())
                }
                TypeKind::Diff(ts) => {
                    let mut it = ts.iter();
                    let t = it.next().map_or(Ty::Never, |t| written(c, t, map, seen));
                    Ty::Diff(Box::new(t), it.map(|t| written(c, t, map, seen)).collect())
                }
                TypeKind::Fn {
                    params,
                    ret,
                    err: _,
                    env,
                } => Ty::Fn(Box::new(FnTy::new(
                    params
                        .iter()
                        .map(|p| {
                            (
                                p.label.as_ref().map(|l| l.name.clone()),
                                written(c, &p.ty, map, seen),
                            )
                        })
                        .collect(),
                    written(c, ret, map, seen),
                    env.as_ref().map_or(Ty::Never, |t| written(c, t, map, seen)),
                ))),
                TypeKind::Hole | TypeKind::Error => Ty::Top,
            }
        }
        fn invalid(s: &Solver, t: &Ty, pol: super::solve::Pol) -> bool {
            use super::solve::Pol;
            match t {
                Ty::Union(ts) => {
                    let variables = ts
                        .iter()
                        .filter_map(|t| if let Ty::Var(v) = t { Some(v) } else { None })
                        .collect::<HashSet<_>>();
                    (variables.len() > 1 && pol != Pol::Pos)
                        || ts.iter().any(|t| invalid(s, t, pol))
                }
                Ty::Inter(ts) => {
                    (pol != Pol::Neg && ts.iter().any(|t| matches!(t, Ty::Var(_))))
                        || ts.iter().any(|t| invalid(s, t, pol))
                }
                Ty::Con(h, _, ts) => ts
                    .iter()
                    .zip(s.variances(*h, ts.len()))
                    .any(|(t, v)| invalid(s, t, pol.by(v))),
                Ty::Fn(f) => {
                    invalid(s, &f.param, pol.flip())
                        || [&f.ret, &f.env].into_iter().any(|t| invalid(s, t, pol))
                }
                Ty::Diff(t, ts) => {
                    invalid(s, t, pol) || ts.iter().any(|t| invalid(s, t, Pol::Both))
                }
                Ty::Both(a, b) => invalid(s, a, Pol::Pos) || invalid(s, b, Pol::Neg),
                Ty::Var(_) | Ty::Top | Ty::Never => false,
            }
        }
        let expanded = written(self, t, &HashMap::new(), &mut HashSet::new());
        if invalid(&self.s, &expanded, pol) {
            self.error(code::TYPE_PLACE,t.span,"the expanded value-type annotation puts type variables in an unsupported place: a union of two or more different type variables is allowed only in an output position, and an intersection with a type variable only in an input position");
        }
    }
}

/// The only mutation boundary for permanent reads. Cloning every Solver field
/// makes rollback include caches, reverse edges, levels, observations and errors.
fn checked_batch(
    snapshot: &Solver,
    equations: &HashMap<V, Ty>,
    boundary: usize,
    fixed: &HashMap<V, Fixed>,
) -> Option<Solver> {
    let mut trial = snapshot.clone();
    trial.observation = Some((
        boundary,
        fixed.keys().copied().collect(),
        Default::default(),
    ));
    for (v, t) in equations {
        trial.constrain(&Ty::Var(*v), t);
        trial.constrain(t, &Ty::Var(*v));
    }
    let roots = equations.keys().copied().collect();
    let occurs = trial.occurs(roots);
    let earlier = trial
        .observation
        .take()
        .is_some_and(|(_, _, seen)| !seen.borrow().is_empty());
    (trial.failures.is_empty() && !occurs && !earlier).then_some(trial)
}

impl Checker<'_> {
    pub(super) fn fixed_reached(&self, l: &Ty, r: &Ty) -> Vec<V> {
        fn collect(t: &Ty, out: &mut Vec<V>) {
            match t {
                Ty::Var(v) => out.push(*v),
                Ty::Con(_, _, ts) | Ty::Union(ts) | Ty::Inter(ts) => {
                    for t in ts {
                        collect(t, out);
                    }
                }
                Ty::Fn(f) => {
                    collect(&f.param, out);
                    for t in [&f.ret, &f.env] {
                        collect(t, out);
                    }
                }
                Ty::Diff(t, ts) => {
                    collect(t, out);
                    for t in ts {
                        collect(t, out);
                    }
                }
                Ty::Both(a, b) => {
                    collect(a, out);
                    collect(b, out);
                }
                Ty::Top | Ty::Never => {}
            }
        }
        if self.reads.fixed.is_empty() {
            return Vec::new();
        }
        let mut stack = Vec::new();
        collect(l, &mut stack);
        collect(r, &mut stack);
        let mut seen = HashSet::new();
        let mut found = Vec::new();
        while let Some(v) = stack.pop() {
            if !seen.insert(v) {
                continue;
            }
            if self.reads.fixed.contains_key(&v) {
                found.push(v);
            }
            let st = &self.s.vars[v.0 as usize];
            for t in st.lower.iter().chain(&st.upper) {
                collect(t, &mut stack);
            }
            stack.extend(st.from.iter().chain(&st.into).copied());
        }
        found.sort();
        found
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn solver() -> Solver {
        Solver::new(HashMap::new(), Vec::new())
    }
    fn int() -> Ty {
        Ty::named(TypeRef::Builtin(BuiltinType::Int), Vec::new())
    }
    fn string() -> Ty {
        Ty::named(TypeRef::Builtin(BuiltinType::String), Vec::new())
    }
    #[test]
    fn closure_follows_reverse_edges_and_collapses_pure_cycles() {
        // the only concrete predecessor is visible through `from`.
        let mut s = solver();
        let v = s.fresh_at(0);
        let w = s.fresh_at(0);
        s.constrain(&int(), &Ty::Var(v));
        s.constrain(&Ty::Var(v), &Ty::Var(w));
        let fixed = HashMap::new();
        let mut c = Closure::new(&s, &fixed, 0, u32::MAX, false);
        assert_eq!(c.close(&Ty::Var(w)), Ok(int()));
        s.constrain(&Ty::Var(w), &Ty::Var(v));
        let mut c = Closure::new(&s, &fixed, 0, u32::MAX, false);
        assert_eq!(c.close(&Ty::Var(w)), Ok(int()));
        let mut empty = solver();
        let a = empty.fresh_at(0);
        let b = empty.fresh_at(0);
        empty.constrain(&Ty::Var(a), &Ty::Var(b));
        empty.constrain(&Ty::Var(b), &Ty::Var(a));
        let mut c = Closure::new(&empty, &fixed, 0, u32::MAX, false);
        assert_eq!(c.close(&Ty::Var(a)), Err(code::VALUE_TYPE_NOT_FIXED));
    }
    #[test]
    fn closure_does_not_equate_a_predecessor_with_its_wider_successor() {
        // v <: w is retained, and never becomes w <: v.
        let mut s = solver();
        let v = s.fresh_at(0);
        let w = s.fresh_at(0);
        s.constrain(&int(), &Ty::Var(v));
        s.constrain(&Ty::Var(v), &Ty::Var(w));
        s.constrain(&string(), &Ty::Var(w));
        let fixed = HashMap::new();
        let mut c = Closure::new(&s, &fixed, 0, u32::MAX, false);
        let t = c.close(&Ty::Var(w)).unwrap();
        assert!(matches!(t, Ty::Union(_)));
        assert_eq!(c.equations[&v], int());
        let mut trial = checked_batch(&s, &HashMap::from([(v, int())]), 0, &fixed).unwrap();
        trial.constrain(&string(), &Ty::Var(w));
        assert!(trial.failures.is_empty());
        trial.constrain(&string(), &Ty::Var(v));
        assert!(!trial.failures.is_empty());
    }
    #[test]
    fn failed_literal_trial_restores_fused_bounds_and_ownership() {
        // Fused scalar bounds belong to the entire completion trial.
        let mut s = solver();
        let v = s.fresh_at(0);
        let one = Ty::literal(&super::super::LitValue::Int(1.into()));
        let two = Ty::literal(&super::super::LitValue::Int(2.into()));
        s.constrain(&one, &Ty::Var(v));
        s.constrain(&two, &Ty::Var(v));
        assert_eq!(s.vars[v.0 as usize].lower.len(), 1);
        let before = s.clone();
        assert!(
            checked_batch(&s, &HashMap::from([(v, one.clone())]), 0, &HashMap::new()).is_none()
        );
        assert_eq!(s, before);
        let both = s.union(vec![one, two]);
        let before = s.clone();
        assert!(
            checked_batch(
                &s,
                &HashMap::from([(v, both.clone())]),
                s.vars.len(),
                &HashMap::new()
            )
            .is_none()
        );
        assert_eq!(s, before);
        assert!(checked_batch(&s, &HashMap::from([(v, both)]), 0, &HashMap::new()).is_some());
    }
    #[test]
    fn failed_trial_restores_every_solver_field() {
        // R4 rollback includes reverse links/caches and trial extrusion.
        let mut s = solver();
        let v = s.fresh_at(0);
        let w = s.fresh_at(1);
        s.constrain(&Ty::Var(v), &int());
        s.constrain(&Ty::Var(w), &Ty::Var(v));
        let before = s.clone();
        let trial = checked_batch(&s, &HashMap::from([(v, string())]), 0, &HashMap::new());
        assert!(trial.is_none());
        assert_eq!(s, before);
        assert!(checked_batch(&s, &HashMap::from([(v, int())]), 0, &HashMap::new()).is_some());
    }
    #[test]
    fn closure_rejects_structural_cycles_and_earlier_unfixed_parts() {
        let mut s = solver();
        let v = s.fresh_at(0);
        s.constrain(
            &Ty::named(TypeRef::Builtin(BuiltinType::List), vec![Ty::Var(v)]),
            &Ty::Var(v),
        );
        let fixed = HashMap::new();
        let mut c = Closure::new(&s, &fixed, 0, u32::MAX, false);
        assert_eq!(c.close(&Ty::Var(v)), Err(code::VALUE_TYPE_NOT_FIXED));
        let mut s = solver();
        let old = s.fresh_at(0);
        s.constrain(&int(), &Ty::Var(old));
        let mut c = Closure::new(&s, &fixed, s.vars.len(), u32::MAX, false);
        assert_eq!(c.close(&Ty::Var(old)), Err(code::VALUE_TYPE_NOT_FIXED));
    }
    #[test]
    fn trials_observe_earlier_links() {
        // An old variable reached only through a function environment
        // is observed during trial propagation; failed trials change nothing.
        let mut s = solver();
        let old = s.fresh_at(0);
        let boundary = s.vars.len();
        let current = s.fresh_at(1);
        let fun = Ty::Fn(Box::new(FnTy::new(vec![], int(), Ty::Var(old))));
        s.constrain(&Ty::Var(current), &fun);
        let before = s.clone();
        let fixed = HashMap::new();
        assert!(checked_batch(&s, &HashMap::from([(current, fun)]), boundary, &fixed).is_none());
        assert_eq!(before, s);
    }
}
