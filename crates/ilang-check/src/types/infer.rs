//! Expression inference accumulates one need row, including ordinary
//! `Fail(E)` entries. A function or the remainder after a provide starts a
//! fresh effects entry so its requirements are discharged in the right scope.

use super::display;
use super::groups;
use super::known::{self, Knowledge};
use super::solve::{FailKind, Mode, Pol, Solver, builtin_constraint_variance, builtin_variance};
use super::{FnTy, Head, HostSignature, HostType, Ty, Typed, Variance};
use crate::code;
use crate::hir::*;
use crate::resolve::subst;
use ilang_package::{Diagnostic, Sources};
use ilang_syntax::ast::{BinOp, UnOp, resolved::Ident};
use ilang_syntax::span::{LineIndex, Span};
use num_traits::ToPrimitive;
use std::collections::{HashMap, HashSet};

/// The union `r` has a member with the type constructor of `l`.
fn constructor_member(l: &Ty, r: &Ty) -> bool {
    let mut members = Vec::new();
    super::solve::flatten_union(std::slice::from_ref(r), &mut members);
    l.head()
        .is_some_and(|h| members.iter().any(|m| m.head() == Some(h)))
}

fn scalar_requirement(ty: &Ty) -> bool {
    match ty {
        Ty::Con(Head::Named(_), ..) | Ty::Fn(_) => true,
        Ty::Union(parts) | Ty::Inter(parts) => {
            !parts.is_empty() && parts.iter().all(scalar_requirement)
        }
        Ty::Diff(base, _) => scalar_requirement(base),
        _ => false,
    }
}

/// The names of the custom types as the module `m` writes them: the types
/// of other modules with the name of their module.
/// The type of `make_<T>`, `() -> T(A…)`, and its type variables: those
/// of the type definition.
pub(crate) fn service_accessor_type(p: &Program, t: TypeId, span: Span) -> (Type, Vec<TyVarId>) {
    let params = p.ty(t).params.iter().map(|(_, v)| *v).collect::<Vec<_>>();
    let result = Type {
        kind: TypeKind::Named {
            ty: TypeRef::Custom(t),
            args: params
                .iter()
                .map(|v| Type {
                    kind: TypeKind::Var(*v),
                    span,
                })
                .collect(),
        },
        span,
    };
    let ty = Type {
        kind: TypeKind::Fn {
            params: Vec::new(),
            ret: Box::new(result),
            err: None,
            env: None,
        },
        span,
    };
    (ty, params)
}

pub(super) fn type_names(p: &Program, m: ModuleId) -> Vec<String> {
    let here = p.module(m);
    p.types
        .iter()
        .enumerate()
        .map(|(i, t)| {
            let id = TypeId(i as u32);
            if t.module == m || Some(t.module) == p.prelude || here.imported_types.contains(&id) {
                t.name.clone()
            } else if let Some((alias, _)) = here.import_names.iter().find(|x| x.1 == t.module) {
                format!("{alias}.{}", t.name)
            } else {
                format!("{}.{}", p.module(t.module).path, t.name)
            }
        })
        .collect()
}

/// `∀ (variables deeper than level). ty`. A name that is not generalized
/// has the level `u32::MAX`.
#[derive(Clone, Debug)]
pub(super) struct Scheme {
    pub level: u32,
    pub ty: Ty,
}

impl Scheme {
    pub fn mono(ty: Ty) -> Scheme {
        Scheme {
            level: u32::MAX,
            ty,
        }
    }
}

#[derive(Default)]
struct Effects {
    env: Vec<Ty>,
}

/// The built-in custom types that the rules use.
pub(super) struct Builtins {
    /// `True` and `False`, the members of `Bool = True | False`.
    pub true_: TypeRef,
    pub false_: TypeRef,
    /// `Bool` as the checker writes it.
    pub bool_: Ty,
    /// `()`, empty data: the unit type.
    pub unit: Ty,
    pub assert: TypeRef,
    pub fail: TypeRef,
}

struct PendingFailure {
    module: ModuleId,
    row: super::coverage::Pat,
    ty: Ty,
    env: Ty,
    span: Span,
}

struct PendingTyped {
    definition: DefId,
    module: ModuleId,
    span: Span,
    signature: Ty,
    argument_types: Vec<Ty>,
    input_spans: HashSet<Span>,
    locals: HashMap<VarId, Scheme>,
    known: HashMap<VarId, Knowledge>,
}

pub(crate) struct Checker<'a> {
    pub p: &'a Program,
    pub(super) sources: &'a Sources,
    pub s: Solver,
    pub diags: Vec<Diagnostic>,
    /// The module whose code is being typed, for the place of problems.
    pub module: ModuleId,
    pub locals: HashMap<VarId, Scheme>,
    pub(super) defs: HashMap<DefId, Scheme>,
    pub(super) reads: super::value_types::Reads,
    pub(super) recovery: bool,
    /// The solver variable of each type variable written in an annotation.
    pub tyvars: HashMap<TyVarId, Ty>,
    /// The rigid types made for written type parameters, and their
    /// parameters.
    rigid_params: HashMap<super::V, TyVarId>,
    row_value_allowed: bool,
    row_lacks: HashMap<super::V, Vec<TypeRef>>,
    row_supplies: HashMap<(ModuleId, Span), super::V>,
    row_capture_sites: HashMap<(ModuleId, Span), super::V>,
    /// The expression being typed is the callee of a call.
    in_callee: bool,
    recursive_bindings: HashSet<VarId>,
    /// The type written at the top of the pattern that binds a name: its
    /// type is shown as written.
    pub written: HashMap<VarId, Type>,
    /// The known type of each name, where it is used now.
    pub kvars: HashMap<VarId, Knowledge>,
    effects: Vec<Effects>,
    pub b: Builtins,
    alias_depth: u32,
    /// Fixed variables reached by the current written constraint, for diagnostics.
    fix_notes: Vec<super::V>,
    /// The names known to be made by a constructor, where they are
    /// used now.
    pub known: HashMap<VarId, CtorRef>,
    /// A subject name inside a clause `C(…)`: the type arguments of
    /// the pattern type at the top place, which its value is in there.
    pub known_args: HashMap<VarId, Vec<Ty>>,
    /// The type variables of known types that are generalized variables of
    /// type schemes: they stand for any type.
    pub kgen: HashSet<super::V>,
    /// The names of the group being typed.
    group_defs: HashSet<DefId>,
    /// What the code generator needs, gathered while typing.
    pub out: Typed,
    numeric_handles: HashMap<(ModuleId, Span), Ty>,
    numeric_param_handles: HashMap<(ModuleId, Span), Ty>,
    /// The operand types of each `==`/`!=`, kept for the code generator.
    comparison_handles: Vec<((ModuleId, Span), Ty, Ty)>,
    pub(super) query_binder_handles: HashMap<(ModuleId, Span), Ty>,
    /// The `case` expressions of the group being typed, whose coverage is
    /// checked with the types that inference finds.
    pub cases: Vec<super::pattern::PendingCase>,
    /// Keep the solver and the types of the local names (`Typed::locals`).
    pub keep_locals: bool,
    /// With `keep_locals`: for each `v.f`, by its span, the constructors
    /// that may have made `v` (`LocalTypes::field_ctors`).
    field_ctors: HashMap<(ModuleId, Span), Vec<CtorRef>>,
    coalescing_failed: bool,
    function_depth: usize,
    group_level: Option<u32>,
    pending_failures: Vec<PendingFailure>,
    pub shared_fields: HashMap<CtorRef, Vec<bool>>,
    /// The rule-11 cases typed in the binding being checked, by span: what
    /// a selection table is made from.
    pub(super) case_tables: HashMap<(ModuleId, Span), groups::CaseTable>,
    /// The selection tables of the names bound to a group function.
    pub(super) branch_tables: HashMap<ValueRef, std::rc::Rc<groups::BranchTable>>,
    /// The local names bound by `g = name` (direct aliases).
    pub(super) local_aliases: HashMap<VarId, ValueRef>,
    pending_typed: Vec<PendingTyped>,
    checked_holes: HashMap<Span, (Ty, Knowledge)>,
    expression_known: HashMap<(ModuleId, Span), Knowledge>,
    pub(super) expression_effects: HashMap<(ModuleId, Span), Ty>,
    pub(super) typed_handles: super::typed_macro::HandleArena,
    typed_generalized_roots: HashSet<super::V>,
    typed_depth: u16,
    typed_var_count: u32,
    typed_ty_var_count: u32,
    pub(super) coverage: std::cell::RefCell<super::coverage::Searches>,
}

impl<'a> Checker<'a> {
    pub fn new(p: &'a Program, sources: &'a Sources) -> Checker<'a> {
        Checker::with_needs(p, sources, false)
    }

    /// `keep_implicit` keeps the implicit services (`Await`, `Owner`, ...)
    /// in the shown types instead of hiding them.
    pub fn with_needs(p: &'a Program, sources: &'a Sources, keep_implicit: bool) -> Checker<'a> {
        let find = |name: &str| {
            p.types
                .iter()
                .position(|t| Some(t.module) == p.prelude && t.name == name)
                .map(|i| TypeRef::Custom(TypeId(i as u32)))
                .unwrap_or(TypeRef::Builtin(BuiltinType::Never))
        };
        let mut solver = Solver::new(variances(p), Vec::new());
        let (true_, false_) = (find("True"), find("False"));
        let b = Builtins {
            true_,
            false_,
            bool_: solver.union(vec![
                Ty::named(true_, Vec::new()),
                Ty::named(false_, Vec::new()),
            ]),
            unit: Ty::record(Vec::new()),
            assert: find("Assert"),
            fail: find("Fail"),
        };
        solver.row_params = row_parameters(p);
        if !keep_implicit {
            solver.hidden_needs = std::sync::Arc::new(p.implicit_services.clone());
        }
        Checker {
            p,
            sources,
            s: solver,
            diags: Vec::new(),
            module: ModuleId(0),
            locals: HashMap::new(),
            recursive_bindings: HashSet::new(),
            defs: HashMap::new(),
            reads: super::value_types::Reads::default(),
            recovery: false,
            tyvars: HashMap::new(),
            rigid_params: HashMap::new(),
            row_value_allowed: false,
            row_lacks: HashMap::new(),
            row_supplies: HashMap::new(),
            row_capture_sites: HashMap::new(),
            in_callee: false,
            written: HashMap::new(),
            kvars: HashMap::new(),
            effects: Vec::new(),
            b,
            alias_depth: 0,
            fix_notes: Vec::new(),
            known: HashMap::new(),
            known_args: HashMap::new(),
            kgen: HashSet::new(),
            group_defs: HashSet::new(),
            out: Typed::default(),
            numeric_handles: HashMap::new(),
            numeric_param_handles: HashMap::new(),
            comparison_handles: Vec::new(),
            query_binder_handles: HashMap::new(),
            cases: Vec::new(),
            keep_locals: false,
            field_ctors: HashMap::new(),
            coalescing_failed: false,
            function_depth: 0,
            group_level: None,
            pending_failures: Vec::new(),
            shared_fields: HashMap::new(),
            case_tables: HashMap::new(),
            branch_tables: HashMap::new(),
            local_aliases: HashMap::new(),
            pending_typed: Vec::new(),
            checked_holes: HashMap::new(),
            expression_known: HashMap::new(),
            expression_effects: HashMap::new(),
            typed_handles: super::typed_macro::HandleArena::new(),
            typed_generalized_roots: HashSet::new(),
            typed_depth: 0,
            typed_var_count: p.var_count,
            typed_ty_var_count: p.ty_var_count,
            coverage: Default::default(),
        }
    }

    // ---- The program ----

    pub fn run(self) -> (Typed, Vec<Diagnostic>) {
        self.run_selected(&[])
    }

    pub fn run_selected(mut self, selected: &[(DefId, bool)]) -> (Typed, Vec<Diagnostic>) {
        let p = self.p;
        self.prepare_aliases();
        // Declarations have their written types, generalized.
        for (mi, m) in p.modules.iter().enumerate() {
            self.set_module(ModuleId(mi as u32));
            // Field types are output places.
            for t in &m.types {
                if let TypeBody::Custom(ctors) = &p.ty(*t).body {
                    for c in ctors {
                        for f in &c.fields {
                            self.check_places(&f.ty, Pol::Pos, 0);
                        }
                    }
                }
            }
            for (di, d) in m.defs.iter().enumerate() {
                let accessor;
                let declared = match &d.kind {
                    DefKind::ServiceAccessor { ty } => {
                        accessor = service_accessor_type(p, *ty, d.span);
                        Some((&accessor.0, accessor.1.as_slice()))
                    }
                    kind => kind.declared(),
                };
                if let Some((ty, ty_vars)) = declared {
                    self.check_places(ty, Pol::Pos, 0);
                    self.s.level = 1;
                    self.new_tyvars(ty_vars, &[]);
                    let t = self.conv(ty, &HashMap::new());
                    self.s.level = 0;
                    let id = DefId {
                        module: ModuleId(mi as u32),
                        index: di as u32,
                    };
                    if let Some(implemented) = p.typed_macro_shapes.get(&id)
                        && let Ty::Fn(f) = &t
                    {
                        let parameter = self
                            .s
                            .normalize_mode(f.param.clone(), super::solve::Mode::Value);
                        let advertised: Option<Vec<_>> = known::members(&parameter)
                            .iter()
                            .map(|member| match member {
                                Ty::Con(Head::Shape(shape), _, _) => Some(*shape),
                                _ => None,
                            })
                            .collect();
                        if let Some(mut advertised) = advertised {
                            let mut implemented = implemented.clone();
                            // ShapeId allocation order is irrelevant to set equality.
                            advertised.sort_by_key(|s| s.keys());
                            advertised.dedup();
                            implemented.sort_by_key(|s| s.keys());
                            implemented.dedup();
                            if !advertised.iter().all(|shape| implemented.contains(shape)) {
                                self.error(code::ATTRIBUTE_PLACE, d.span,
                                    "a typed macro implementation must have one parameter for each signature parameter in every parameter-data shape, with matching explicit labels");
                            }
                        }
                    }
                    self.defs.insert(id, Scheme { level: 0, ty: t });
                }
            }
            for b in &m.bindings {
                self.note_binding(&b.binding);
            }
        }
        // Groups, in the order of their uses.
        self.initialize_reads();
        for module in crate::order::module_order(p) {
            self.set_module(module);
            self.complete_ready_reads();
            for group in p
                .order
                .groups
                .iter()
                .filter(|g| g.first().is_some_and(|b| b.module == module))
            {
                self.group(group);
            }
            self.complete_ready_reads();
        }
        self.report_coalescing(Span::default());
        self.entry_points(selected);
        self.boundary_exports();
        // The shown type schemes.
        let mut typed = std::mem::take(&mut self.out);
        let artifact_schemes = p
            .modules
            .iter()
            .enumerate()
            .flat_map(|(mi, module)| {
                module.defs.iter().enumerate().filter_map(move |(di, def)| {
                    (def.exported || def.kind.declared().is_some()).then_some(DefId {
                        module: ModuleId(mi as u32),
                        index: di as u32,
                    })
                })
            })
            .filter_map(|id| self.defs.get(&id).cloned())
            .collect::<Vec<_>>();
        let opts = display::Opts {
            mono: true,
            written: false,
        };
        let handles = std::mem::take(&mut self.comparison_handles);
        for ((module, span), lt, rt) in handles {
            let left = display::shown_and_scheme(&self.s, &lt, opts);
            let right = display::shown_and_scheme(&self.s, &rt, opts);
            if let (Ok((_, left)), Ok((_, right))) = (left, right) {
                typed.comparison_types.insert((module, span), (left, right));
            }
        }
        let mut artifact_catalog = None;
        let mut test_shaped = HashSet::new();
        for (mi, m) in p.modules.iter().enumerate() {
            self.set_module(ModuleId(mi as u32));
            for (di, d) in m.defs.iter().enumerate() {
                let id = DefId {
                    module: ModuleId(mi as u32),
                    index: di as u32,
                };
                let Some(scheme) = self.defs.get(&id).cloned() else {
                    self.s.coalescing_failed.set(true);
                    self.report_coalescing(d.span);
                    continue;
                };
                let opts = display::Opts {
                    mono: true,
                    written: d.kind.declared().is_some(),
                };
                // A partial result may omit a recursive scheme only after
                // the failure has been diagnosed.
                // The shown scheme is simplified once, for its text and for
                // the check of the types that it uses.
                let simplified = display::shown_and_scheme(&self.s, &scheme.ty, opts);
                let checked = self
                    .exported_type_needed(d)
                    .then(|| simplified.as_ref().map(|(t, _)| t.clone()).map_err(|_| ()));
                if let Ok((_, shown)) = simplified {
                    if matches!(&shown, super::ShownType::Fn(f) if !f.group && f.params.is_empty())
                    {
                        typed.nullary_functions.insert(id);
                    }
                    if let super::ShownType::Fn(f) = &shown
                        && f.params.is_empty()
                        && f.ret == super::ShownType::Tuple(Vec::new())
                    {
                        test_shaped.insert(id);
                    }
                    typed
                        .scheme_hovers
                        .insert(id, shown.text_limited(&self.s.type_names, 12));
                    typed.schemes.insert(id, shown.text(&self.s.type_names));
                    let catalog = artifact_catalog.get_or_insert_with(|| {
                        std::sync::Arc::new(super::scheme_wire::SchemeCatalog {
                            solver: std::sync::Mutex::new(self.s.scheme_snapshot()),
                            schemes: artifact_schemes.clone(),
                            externals: std::sync::OnceLock::new(),
                        })
                    });
                    let artifact = super::SchemeArtifact {
                        catalog: catalog.clone(),
                        scheme: scheme.clone(),
                    };
                    if d.exported || opts.written {
                        typed.scheme_artifacts.insert(id, artifact);
                    }
                    if d.exported
                        || opts.written
                        || selected.iter().any(|(target, _)| *target == id)
                    {
                        typed.scheme_types.insert(id, shown);
                    }
                } else {
                    self.report_coalescing(d.span);
                }
                if let Some(checked) = checked {
                    self.exported_type(d, checked);
                }
            }
        }
        if !self.recovery && !self.diags.iter().any(Diagnostic::is_error) {
            self.diags.extend(crate::unused::check(p, &test_shaped));
        }
        // Freeze only after all inference, completion, fixation, generalization,
        // entry checks and deferred diagnostics have finished. This reads the
        // original terms and never instantiates or constrains anything.
        if !self.diags.iter().any(Diagnostic::is_error) {
            for (handles, facts) in [
                (&self.numeric_handles, &mut typed.numeric),
                (&self.numeric_param_handles, &mut typed.numeric_params),
            ] {
                for (place, ty) in handles {
                    if let Some(fact) = numeric_fact(ty) {
                        let solved = display::shown(&self.s, ty, display::Opts::default())
                            .expect("accepted numeric fact must coalesce");
                        assert_eq!(
                            numeric_fact(&solved),
                            Some(fact),
                            "numeric fact disagrees with solved type"
                        );
                        facts.insert(*place, fact);
                    }
                }
            }
        }
        if self.keep_locals {
            // Query fallbacks are only recovery for a diagnosed program.
            // Check both sides, also for unused local values, before the
            // immutable query snapshot leaves the checker.
            for scheme in self.locals.values() {
                let both = Ty::Both(Box::new(scheme.ty.clone()), Box::new(scheme.ty.clone()));
                let _ = display::shown(&self.s, &both, display::Opts::default());
                let _ = display::shown(
                    &self.s,
                    &both,
                    display::Opts {
                        mono: true,
                        written: false,
                    },
                );
            }
            self.report_coalescing(Span::default());
            typed.locals = Some(std::sync::Arc::new(super::LocalTypes {
                diagnosed: self.diags.iter().any(Diagnostic::is_error),
                types: self.locals.into_iter().map(|(v, s)| (v, s.ty)).collect(),
                known: self.kvars.into_iter().map(|(v, k)| (v, k.fact)).collect(),
                fields: self.field_ctors,
                s: std::sync::Mutex::new(self.s),
            }));
        }
        typed.diagnosed = self.diags.iter().any(Diagnostic::is_error);
        if self.coalescing_failed {
            typed.coalescing_errors = self
                .diags
                .iter()
                .filter(|d| d.is_error())
                .cloned()
                .collect();
        }
        (typed, self.diags)
    }

    /// One group of top-level bindings: typed together, then
    /// generalized together when every value is a direct value.
    fn group(&mut self, group: &[BindingRef]) {
        let error_start = self.diags.len();
        if group.iter().any(|b| self.p.failed_type_groups.contains(b)) {
            // a dependency-cycle component is Failed before query inference.
            // Never is only recovery data; no fresh inferred alias is published.
            for d in group.iter().flat_map(|b| &self.p.binding(*b).defs) {
                self.defs.insert(*d, Scheme::mono(Ty::Never));
                self.reads
                    .completed
                    .insert(*d, Err(code::VALUE_TYPE_CIRCLE));
            }
            self.complete_ready_reads();
            return;
        }
        self.begin_reads(group);
        let p = self.p;
        let direct = group.iter().all(|b| p.binding(*b).binding.direct);
        self.s.level = u32::from(direct);
        self.group_level = Some(self.s.level);
        let outside = self.s.vars.len();
        let mut holders = Vec::new();
        self.group_defs = group
            .iter()
            .flat_map(|b| p.binding(*b).defs.iter().copied())
            .collect();
        for b in group {
            for d in &p.binding(*b).defs {
                let v = self.s.fresh();
                self.defs.insert(*d, Scheme::mono(v.clone()));
                holders.push((*d, v));
            }
        }
        // Inside the group, its names are known only from what is
        // written.
        for b in group {
            self.set_module(b.module);
            let binding = &p.binding(*b).binding;
            self.new_tyvars(&binding.ty_vars, &self.rigid_modes(binding));
            self.own_known(binding);
        }
        let mut knowns = Vec::new();
        for b in group {
            self.set_module(b.module);
            let top = p.binding(*b);
            let binding = &top.binding;
            let mark = self.occurs_mark();
            self.check_pattern_places(&binding.pattern, Pol::Pos);
            self.effects.push(Effects::default());
            let expected = self.binding_expected(binding);
            let (a, k) = self.infer_k(&binding.value, &expected);
            knowns.push(k);
            let before = self.diags.len();
            self.fit(&binding.pattern, &a);
            self.rigid_escapes(binding, outside);
            if let Some(hint) = self.binding_hint(&binding.pattern, &binding.value) {
                for diagnostic in &mut self.diags[before..] {
                    if diagnostic.code == code::TYPE_MISMATCH
                        && diagnostic.span == binding.pattern.span
                    {
                        diagnostic.message.push_str(&hint);
                    }
                }
            }
            if self.binding_may_fail(&binding.pattern, &a) {
                self.add_env(Ty::named(self.b.assert, Vec::new()));
            }
            let env = self.pop_effects(binding.span);
            // A top-level binding may not need services, except the
            // implicit ones the runtime gives during start.
            let env = self.s.ambient(&env);
            self.s.constrain(&env, &Ty::Never);
            if !self.s.failures.is_empty() {
                let f = self.s.failures.remove(0);
                self.s.failures.clear();
                self.error(
                    code::TOP_LEVEL_EFFECT,
                    binding.span,
                    format!(
                        "a top-level binding may not need an environment, but this one has `{}`",
                        display::show(&self.s, &f.lhs)
                    ),
                );
            }
            self.check_occurs(mark, binding.span);
        }
        self.s.level = 0;
        for b in group {
            self.release_rigid(&p.binding(*b).binding, u32::from(direct));
        }
        // The names of the group are linked to their values, all of
        // them, before any is generalized.
        let mark = self.occurs_mark();
        let mut types = Vec::new();
        for (d, holder) in &holders {
            let DefKind::Binding { var, binding } = p.def(*d).kind else {
                continue;
            };
            let span = p.module(d.module).bindings[binding as usize].binding.span;
            self.set_module(d.module);
            let t = self
                .locals
                .get(&var)
                .map(|s| s.ty.clone())
                .unwrap_or(Ty::Never);
            // The value has been checked: outside, the written type
            // parameters are type variables.
            let t = self.end_rigid(&t);
            self.sub(&t, holder, span);
            types.push((*d, var, t, span));
        }
        if let Some((d, _, _, span)) = types.first() {
            self.set_module(d.module);
            self.check_occurs(mark, *span);
        }
        // Settle every fitted binding with all group
        // values, in its original effect frame, before generalization.
        for pending in std::mem::take(&mut self.pending_failures) {
            self.set_module(pending.module);
            let fails = self
                .useful(
                    &[vec![pending.row.clone()]],
                    &[super::coverage::Pat::Wild(None)],
                    &[super::coverage::Col::of(pending.ty.clone())],
                )
                .is_some();
            self.out
                .may_fail
                .insert((pending.module, pending.span), fails);
            if fails {
                self.warn_never_matches(&pending.row, &pending.ty, pending.span);
                self.s
                    .constrain(&Ty::named(self.b.assert, Vec::new()), &pending.env);
                if let Some(f) = std::mem::take(&mut self.s.failures).into_iter().next() {
                    self.error(code::TYPE_MISMATCH, pending.span, format!("this pattern may fail, so it needs `Assert`, but `Assert` is not allowed here: `Assert` is not a subtype of `{}`",display::show(&self.s,&f.rhs)));
                }
            }
        }
        // Completion reads the principal type before generalization so its
        // batch constraints are included before publication.
        let candidates = types
            .iter()
            .map(|(d, _, t, _)| {
                let ty = if direct {
                    let simple =
                        display::simplify(&self.s, t, Some(0)).unwrap_or_else(|()| t.clone());
                    if has_both(&simple) { t.clone() } else { simple }
                } else {
                    t.clone()
                };
                (
                    *d,
                    Scheme {
                        level: if direct { 0 } else { u32::MAX },
                        ty,
                    },
                )
            })
            .collect();
        // Coverage can add ordinary constraints too. It precedes both the
        // completion batch and the final discharge of union obligations.
        for c in std::mem::take(&mut self.cases) {
            self.check_case(c);
        }
        self.finish_reads(group, &candidates);
        if self.pending_typed.is_empty() {
            // No typed call in this group: no barrier work.
        } else if !self.diags[error_start..].iter().any(Diagnostic::is_error) {
            let mut roots: Vec<_> = self
                .tyvars
                .values()
                .flat_map(super::typed_macro::variables)
                .collect();
            roots.extend(self.kgen.iter().copied());
            roots.extend(self.typed_generalized_roots.iter().copied());
            for scheme in self.defs.values() {
                roots.extend(super::typed_macro::variables(&scheme.ty));
            }
            for (_, _, t, _) in &types {
                roots.extend(super::typed_macro::variables(t));
            }
            let fixed = super::typed_macro::reachable(&self.s, roots);
            self.expand_typed_calls(fixed);
        } else {
            self.pending_typed.clear();
        }
        self.group_level = None;
        let holder_types: HashMap<DefId, Ty> =
            types.iter().map(|(d, _, t, _)| (*d, t.clone())).collect();
        for (d, _, t, span) in types {
            self.set_module(d.module);
            let scheme = if direct {
                Scheme {
                    level: 0,
                    ty: self.generalize(&t, 0, span),
                }
            } else {
                Scheme::mono(t)
            };
            self.defs.insert(d, scheme);
        }
        self.group_defs.clear();
        for b in group {
            let top = p.binding(*b);
            if let ([d], PatternKind::Var(_)) = (top.defs.as_slice(), &top.binding.pattern.kind)
                && let Some(t) = holder_types.get(d)
            {
                self.set_module(b.module);
                let generalized = direct.then_some(0);
                let (value, span) = (&top.binding.value, top.binding.span);
                self.keep_branches(ValueRef::Def(*d), value, t, generalized, span);
            }
        }
        self.case_tables.clear();
        for (b, k) in group.iter().zip(knowns) {
            let k = Knowledge {
                hint: self.end_rigid(&k.hint),
                fact: self.end_rigid(&k.fact),
            };
            self.out.generalized.insert(*b, direct);
            let top = p.binding(*b);
            self.set_module(b.module);
            self.fit_known(&top.binding.pattern, &k, false);
            if direct {
                // Outside its group, a generalized name has its type
                // scheme as its known type, with the parts of the known
                // type of its value for the variables that are not
                // generalized.
                for d in &top.defs {
                    let DefKind::Binding { var, .. } = p.def(*d).kind else {
                        continue;
                    };
                    let Some(s) = self.defs.get(d).cloned() else {
                        continue;
                    };
                    let value = self
                        .kvars
                        .get(&var)
                        .cloned()
                        .unwrap_or_else(Knowledge::unknown);
                    let k = self.scheme_known(&s.ty, 0, &value);
                    self.kvars.insert(var, k);
                }
            }
        }
        if self.s.coalescing_failed.get() {
            let b = group[0];
            self.set_module(b.module);
            self.report_coalescing(p.binding(b).binding.span);
        }
    }

    fn expand_typed_calls(&mut self, fixed: HashSet<super::V>) {
        let Some(expander) = self.p.typed_expander.clone() else {
            if let Some((module, span)) = self.pending_typed.first().map(|c| (c.module, c.span)) {
                self.set_module(module);
                self.error(
                    code::MACRO_RESERVED,
                    span,
                    "a typed macro needs the compiler expansion driver",
                );
            }
            return;
        };
        let mut calls = std::mem::take(&mut self.pending_typed);
        calls.sort_by_key(|c| (c.module, c.span.start, std::cmp::Reverse(c.span.end)));
        let snapshot = self.s.clone();
        let mut expanded_ancestors: Vec<(ModuleId, Span, HashSet<Span>)> = Vec::new();
        for call in calls {
            if expanded_ancestors
                .iter()
                .rev()
                .any(|(m, parent, retained)| {
                    *m == call.module
                        && parent.start <= call.span.start
                        && call.span.end <= parent.end
                        && !retained.contains(&call.span)
                })
            {
                continue;
            }
            if self.typed_depth == 256 {
                self.set_module(call.module);
                self.error(
                    code::MACRO_RESERVED,
                    call.span,
                    "typed macro expansion exceeds depth 256",
                );
                continue;
            }
            self.set_module(call.module);
            let expressions = self
                .numeric_handles
                .iter()
                .chain(&self.query_binder_handles)
                .filter(|((m, _), _)| *m == call.module)
                .map(|((_, span), ty)| (*span, ty.clone()))
                .collect();
            let query = std::sync::Arc::new(super::TypedMacroQuery::new(
                self,
                call.signature.clone(),
                expressions,
                fixed.clone(),
                call.span,
                &call.argument_types,
                &call.input_spans,
            ));
            let output = match expander.expand(
                crate::typed_macro::Invocation {
                    program: self.p,
                    module: call.module,
                    span: call.span,
                    definition: call.definition,
                    var_count: self.typed_var_count,
                    ty_var_count: self.typed_ty_var_count,
                },
                query.clone(),
            ) {
                Ok(o) => o,
                Err(ds) => {
                    self.diags.extend(ds);
                    continue;
                }
            };
            let mut trial = Checker::new(&output.resolution, self.sources);
            trial.typed_depth = self.typed_depth + 1;
            trial.typed_var_count = output.var_count;
            trial.typed_ty_var_count = output.ty_var_count;
            trial.module = call.module;
            trial.s = snapshot.clone();
            trial
                .s
                .vars
                .extend(self.s.vars[snapshot.vars.len()..].iter().cloned());
            trial.s.freeze();
            let boundary = trial.s.vars.len();
            trial.locals = call.locals;
            trial.kvars = call.known;
            trial.defs = self.defs.clone();
            trial.tyvars = self.tyvars.clone();
            trial.row_lacks = self.row_lacks.clone();
            trial.row_supplies = self.row_supplies.clone();
            trial.row_capture_sites = self.row_capture_sites.clone();
            trial.reads = self.reads.clone();
            trial.known = self.known.clone();
            trial.known_args = self.known_args.clone();
            trial.kgen = self.kgen.clone();
            trial.out = self.out.clone();
            trial.numeric_handles = self.numeric_handles.clone();
            trial.numeric_param_handles = self.numeric_param_handles.clone();
            trial.expression_known = self.expression_known.clone();
            trial.expression_effects = self.expression_effects.clone();
            trial.query_binder_handles = self.query_binder_handles.clone();
            trial.typed_handles = query.arena();
            for (index, t) in &trial.typed_handles.types {
                trial
                    .tyvars
                    .insert(TyVarId(0x8000_0000 | *index), t.clone());
            }
            trial.checked_holes = output
                .holes
                .iter()
                .filter_map(|(new, old)| {
                    Some((
                        *new,
                        (
                            self.numeric_handles.get(&(call.module, *old))?.clone(),
                            self.expression_known
                                .get(&(call.module, *old))
                                .cloned()
                                .unwrap_or_else(Knowledge::unknown),
                        ),
                    ))
                })
                .collect();
            trial.effects.push(Effects::default());
            let ty = trial.infer(&output.expression);
            let env = trial.pop_effects(call.span);
            if let Ty::Fn(f) = &call.signature {
                let before = trial.diags.len();
                trial.sub(&ty, &f.ret, call.span);
                let mut input_vars = HashSet::new();
                super::alias::map_vars(&f.param, &mut |v| {
                    input_vars.insert(v);
                    Ty::Var(v)
                });
                let mut result_only = false;
                super::alias::map_vars(&f.ret, &mut |v| {
                    result_only |= !input_vars.contains(&v);
                    Ty::Var(v)
                });
                for d in trial.diags[before..].iter_mut().filter(|d| d.is_error()) {
                    d.message = if result_only {
                        format!(
                            "a result-only signature variable has no lower evidence, so the output cannot choose its type: {}",
                            d.message
                        )
                    } else {
                        format!(
                            "the output does not have the declared result type; a call's type cannot depend on its expansion: {}",
                            d.message
                        )
                    };
                }
                trial.s.constrain_env(&env, &f.env);
                if !trial.s.failures.is_empty() {
                    trial.s.failures.clear();
                    trial.error(
                        code::TYPE_MISMATCH,
                        call.span,
                        "typed macro output needs an environment outside its signature",
                    );
                }
                let (exposed, actual) = {
                    let q = query.state.lock().expect("query snapshot");
                    (
                        super::typed_macro::substitute(&f.ret, &q.substitution),
                        super::typed_macro::substitute(&ty, &q.substitution),
                    )
                };
                trial.sub(&actual, &exposed, call.span);
            }
            for pending in std::mem::take(&mut trial.cases) {
                trial.check_case(pending);
            }
            if !trial.pending_typed.is_empty() {
                let nested_fixed = (0..boundary)
                    .map(|i| super::V(i as u32))
                    .chain(trial.typed_generalized_roots.iter().copied())
                    .collect();
                trial.expand_typed_calls(nested_fixed);
            }
            // Expansion diagnostics are attributed to the call; argument
            // warnings already came from the signature check.
            let mut errors: Vec<_> = trial
                .diags
                .into_iter()
                .filter(Diagnostic::is_error)
                .collect();
            for error in &mut errors {
                if let Some(origin) = output.scoped.origin(error.span) {
                    error.related.push(ilang_package::DiagnosticNote {
                        source: ilang_package::SourceId(origin.syntax.scope().module),
                        span: origin.syntax.span(),
                        message: "typed output originates here".into(),
                    });
                }
                error.span = call.span;
                error.message = format!("invalid typed macro expansion: {}", error.message);
            }
            if errors.is_empty() {
                assert_eq!(
                    &trial.s.vars[..boundary],
                    &self.s.vars[..boundary],
                    "typed output changed a snapshot variable"
                );
                self.s.vars.extend(trial.s.vars.into_iter().skip(boundary));
                for note in &output.notes {
                    self.diags.push(Diagnostic::note(
                        Some(self.p.module(call.module).source),
                        call.span,
                        note.clone(),
                    ));
                }
                self.typed_handles = trial.typed_handles;
                self.out = trial.out;
                self.numeric_handles = trial.numeric_handles;
                self.numeric_param_handles = trial.numeric_param_handles;
                self.typed_var_count = trial.typed_var_count;
                self.typed_ty_var_count = trial.typed_ty_var_count;
                let mut retained = HashSet::new();
                let mut tree = output.expression.clone();
                visit_expr_mut(&mut tree, &mut |e| {
                    retained.insert(e.span);
                    true
                });
                expanded_ancestors.push((call.module, call.span, retained));
                self.out
                    .typed_expansions
                    .insert((call.module, call.span), output);
            } else {
                self.diags.extend(errors);
            }
        }
    }

    /// The entry points of the compiled package: the program entry,
    /// the tests, and the host exports.
    fn entry_points(&mut self, selected: &[(DefId, bool)]) {
        let p = self.p;
        let Some(root) = p.root else {
            return;
        };
        let invalid: HashSet<_> = p
            .declared_entries
            .iter()
            .copied()
            .filter(|&d| matches!(p.def(d).kind, DefKind::Binding { .. }))
            .filter(|&d| !self.entry_value(d))
            .collect();
        let mut entries = Vec::new();
        for m in p.modules.iter().filter(|m| m.package == root) {
            for b in m.bindings.iter().filter(|b| b.main) {
                entries.extend(b.defs.first().map(|d| (*d, false, false)));
            }
        }
        entries.extend(p.host_exports.iter().map(|d| (*d, false, true)));
        entries.extend(selected.iter().map(|(d, unit)| (*d, *unit, false)));
        for (d, require_unit, export) in entries {
            if !invalid.contains(&d)
                && (export || p.declared_entries.contains(&d) || self.entry_value(d))
            {
                self.entry_point(d, require_unit, export);
            }
        }
    }

    /// Entries call initialized values, so shape validation belongs to typing.
    fn entry_value(&mut self, d: DefId) -> bool {
        self.set_module(d.module);
        let def = self.p.def(d);
        let (name, span) = (def.name.clone(), def.span);
        let Some(scheme) = self.defs.get(&d) else {
            return false;
        };
        let opts = display::Opts {
            mono: true,
            written: false,
        };
        let Ok(t) = display::shown(&self.s, &scheme.ty, opts) else {
            self.report_coalescing(span);
            return false;
        };
        let Ty::Fn(f) = display::both(&t) else {
            self.error(
                code::ENTRY_TYPE,
                span,
                format!("entry `{name}` must be a function value"),
            );
            return false;
        };
        if !matches!(&f.param, Ty::Con(Head::Shape(shape), _, _) if shape.is_empty()) {
            self.error(
                code::ENTRY_PARAMS,
                span,
                format!("entry `{name}` has no parameters but environment parameters"),
            );
            return false;
        }
        true
    }

    /// Entry checks use the inferred type: a test
    /// gives `()`; a host export takes and gives types that the host can
    /// take. The platform check of the target (`platform.rs`) reads its need.
    fn entry_point(&mut self, d: DefId, require_unit: bool, export: bool) {
        self.set_module(d.module);
        let def = self.p.def(d);
        let (name, span) = (def.name.clone(), def.span);
        let Some(scheme) = self.defs.get(&d) else {
            return;
        };
        let opts = display::Opts {
            mono: true,
            written: false,
        };
        let Ok(t) = display::shown(&self.s, &scheme.ty, opts) else {
            self.report_coalescing(span);
            return;
        };
        let show = |c: &Self, t: &Ty| display::show_known(&c.s, t);
        let Ty::Fn(f) = display::both(&t) else {
            if export {
                let t = show(self, &t);
                self.error(
                    code::ENTRY_TYPE,
                    span,
                    format!(
                        "`{name}` is a host export, so it is a function, but its type is `{t}`"
                    ),
                );
            }
            return;
        };
        match display::scheme(&self.s, &f.env, opts) {
            Ok(env) => {
                self.out.entry_provider_needs.insert(d, env);
            }
            Err(()) => {
                self.report_coalescing(span);
                return;
            }
        }
        let mut services = Vec::new();
        for m in known::members(&f.env) {
            if let Ty::Con(Head::Named(TypeRef::Custom(id)), _, _) = m {
                services.push(id);
            }
        }
        services.sort();
        services.dedup();
        self.out.entry_services.insert(d, services);
        let unit = matches!(&f.ret, Ty::Con(Head::Shape(shape), _, _) if shape.is_empty());
        if require_unit && !unit && f.ret != Ty::Never {
            let r = show(self, &f.ret);
            self.error(
                code::ENTRY_TYPE,
                span,
                format!("the selected entry `{name}` must give `()` for this consumer, but it gives `{r}`"),
            );
        }
        if !export {
            return;
        }
        // Host-boundary 5.5 (2) is the second pass on the shaped
        // signature; a part it reports is not reported again as E0521.
        let boundary = self.boundary_signature(d, span, &f, true);
        let parts = f
            .parts()
            .unwrap_or_default()
            .iter()
            .map(|p| ("a parameter", p, true))
            .chain([("the value", &f.ret, false)]);
        for (what, t, input) in parts {
            if boundary && self.boundary_bad(t, true) {
                continue;
            }
            if !self.host_type(t) || input && !t.values().is_all() {
                let suffix = if input
                    && let Some(b) = t.scalar()
                    && !t.values().is_all()
                {
                    format!(
                        "; the host gives this value, so it must be all of `{}`, not `{}`",
                        b.name(),
                        show(self, t)
                    )
                } else {
                    String::new()
                };
                let t = show(self, t);
                self.error(
                    code::ENTRY_TYPE,
                    span,
                    format!(
                        "`{name}` is a host export, so {what} must be a type that the host can take: `()`, `Bool`, `Int`, `Float`, `String`, `BitArray`, or a custom type with no constructors, but it is `{t}`{suffix}"
                    ),
                );
            }
        }
        // The errors of a host export are the argument of the
        // `Fail` of its need.
        let fail = known::members(&f.env).into_iter().find_map(|m| match m {
            Ty::Con(Head::Named(r), _, xs) if r == self.b.fail && xs.len() == 1 => {
                Some(xs[0].clone())
            }
            _ => None,
        });
        let fail = fail.unwrap_or(Ty::Never);
        let error_members = known::members(&fail);
        let errors_ok = error_members.iter().all(|m| {
            matches!(m, Ty::Con(Head::Shape(shape), _, _) if shape.is_empty()) || matches!(m, Ty::Con(Head::Named(r), _, xs) if xs.is_empty() && (*r == self.b.true_ || *r == self.b.false_ || matches!(r, TypeRef::Builtin(b) if host_builtin(*b))))
        });
        // The emitter needs the canonical wire signature rather than the source type.
        let params: Option<Vec<HostType>> = f
            .parts()
            .and_then(|ps| ps.iter().map(|p| self.host_part(p)).collect());
        let result = self.host_part(&f.ret);
        let mut errors: Option<Vec<HostType>> = error_members
            .iter()
            .filter(|m| **m != Ty::Never)
            .map(|m| self.host_part(m))
            .collect();
        if let Some(es) = &mut errors {
            es.sort();
            es.dedup();
        }
        if let (Some(params), Some(result), Some(errors), true) =
            (params, result, errors, errors_ok)
        {
            self.out.host_exports.insert(
                d,
                HostSignature {
                    params,
                    result,
                    errors,
                },
            );
        }
        if !errors_ok {
            let e = show(self, &fail);
            self.error(
                code::ENTRY_TYPE,
                span,
                format!(
                    "`{name}` is a host export, so its errors must be a union of `()`, `Bool`, `Int`, `Float`, `String`, and `BitArray`, but they are `{e}`"
                ),
            );
        }
    }

    /// The part of a host export signature for a type that the host can
    /// take.
    fn host_part(&self, t: &Ty) -> Option<HostType> {
        Some(match t {
            Ty::Union(_) if *t == self.b.bool_ => HostType::Bool,
            Ty::Con(Head::Shape(shape), _, _) if shape.is_empty() => HostType::Unit,
            Ty::Con(Head::Named(TypeRef::Builtin(b)), _, _) => match b {
                BuiltinType::Int => HostType::Int,
                BuiltinType::Float => HostType::Float,
                BuiltinType::String => HostType::String,
                BuiltinType::BitArray => HostType::BitArray,
                _ => return None,
            },
            Ty::Con(Head::Named(r @ TypeRef::Custom(id)), _, _) => {
                if *r == self.b.true_ || *r == self.b.false_ {
                    HostType::Bool
                } else if matches!(&self.p.ty(*id).body, TypeBody::Custom(cs) if cs.is_empty()) {
                    HostType::Opaque(*id)
                } else {
                    return None;
                }
            }
            _ => return None,
        })
    }

    /// A type that the host can take. `Never` is not one, as for
    /// the functions of host services and external functions.
    fn host_type(&self, t: &Ty) -> bool {
        match t {
            Ty::Union(_) => *t == self.b.bool_,
            Ty::Con(Head::Shape(shape), _, _) => shape.is_empty(),
            Ty::Con(Head::Named(TypeRef::Builtin(b)), _, _) => host_builtin(*b),
            Ty::Con(Head::Named(r @ TypeRef::Custom(id)), _, _) => {
                *r == self.b.true_
                    || *r == self.b.false_
                    || matches!(&self.p.ty(*id).body, TypeBody::Custom(cs) if cs.is_empty())
            }
            _ => false,
        }
    }

    /// The module exports of the dependencies with `hostcall = true`
    /// (`Program::boundary_exports`): each function among them is checked
    /// by [`Self::boundary_signature`].
    fn boundary_exports(&mut self) {
        let p = self.p;
        for &d in &p.boundary_exports {
            let Some(scheme) = self.defs.get(&d) else {
                continue;
            };
            let opts = display::Opts {
                mono: true,
                written: false,
            };
            // A type that cannot be simplified is reported where it is
            // shown.
            let Ok(t) = display::shown(&self.s, &scheme.ty, opts) else {
                continue;
            };
            if let Ty::Fn(f) = display::both(&t) {
                self.set_module(d.module);
                self.boundary_signature(d, p.def(d).span, &f, false);
            }
        }
    }

    /// Host-boundary 5.5 (2): a boundary-visible function's own row
    /// (its need, parameters and result) may not name the hostcall
    /// mechanics `Request` (`Call`), `Ticket`, `Wait` or `CallGroup`; in an
    /// `@export` (`export`), a parameter or the result may not take an
    /// implicit service either. Types are compared by identity; records and
    /// aliases are not looked into. The library `i` is exempt. Each name is
    /// reported once; whether one was.
    fn boundary_signature(&mut self, d: DefId, span: Span, f: &FnTy, export: bool) -> bool {
        let package = self.p.module(d.module).package;
        if self.p.package_identities.get(package)
            == Some(&crate::identity::PackageIdentity::Library)
        {
            return false;
        }
        let mut mechanics = Vec::new();
        let mut implicit = Vec::new();
        for t in [&f.param, &f.ret] {
            self.mechanics_in(t, &mut mechanics);
            if export {
                self.implicit_in(t, &mut implicit);
            }
        }
        self.mechanics_in(&f.env, &mut mechanics);
        let reported = !mechanics.is_empty() || !implicit.is_empty();
        for name in mechanics {
            self.error(
                code::MECHANICS_IN_SIGNATURE,
                span,
                format!(
                    "`{name}` is hostcall mechanics; a boundary-visible signature may not name it"
                ),
            );
        }
        for name in implicit {
            self.error(
                code::MECHANICS_IN_SIGNATURE,
                span,
                format!("`{name}` is an implicit service; an `@export` signature may not take it as a value"),
            );
        }
        reported
    }

    /// Whether [`Self::boundary_signature`] reports something in `t`.
    fn boundary_bad(&self, t: &Ty, export: bool) -> bool {
        let mut found = Vec::new();
        self.mechanics_in(t, &mut found);
        if export {
            self.implicit_in(t, &mut found);
        }
        !found.is_empty()
    }

    /// The names of the hostcall mechanics types in `t`, each once.
    fn mechanics_in(&self, t: &Ty, out: &mut Vec<String>) {
        self.named_in(t, true, out, &|p, r| match r {
            TypeRef::Builtin(b @ (BuiltinType::Request | BuiltinType::Ticket)) => {
                Some(b.name().to_string())
            }
            TypeRef::Custom(id) if p.mechanics_types.contains(id) => Some(p.ty(*id).name.clone()),
            _ => None,
        });
    }

    /// The names of the implicit services in a value place of `t`, each
    /// once: the need rows of function types in it are not looked into,
    /// as inference carries them there.
    fn implicit_in(&self, t: &Ty, out: &mut Vec<String>) {
        self.named_in(t, false, out, &|p, r| match r {
            TypeRef::Custom(id) if p.is_implicit_service(*id) => Some(p.ty(*id).name.clone()),
            _ => None,
        });
    }

    fn named_in(
        &self,
        t: &Ty,
        needs: bool,
        out: &mut Vec<String>,
        pick: &dyn Fn(&Program, &TypeRef) -> Option<String>,
    ) {
        match t {
            Ty::Con(h, _, xs) => {
                if let Head::Named(r) = h
                    && let Some(name) = pick(self.p, r)
                    && !out.contains(&name)
                {
                    out.push(name);
                }
                xs.iter().for_each(|x| self.named_in(x, needs, out, pick));
            }
            Ty::Union(xs) | Ty::Inter(xs) => {
                xs.iter().for_each(|x| self.named_in(x, needs, out, pick))
            }
            Ty::Fn(f) => {
                self.named_in(&f.param, needs, out, pick);
                self.named_in(&f.ret, needs, out, pick);
                if needs {
                    self.named_in(&f.env, needs, out, pick);
                }
            }
            // The removed members of a difference are not in the row.
            Ty::Diff(a, _) => self.named_in(a, needs, out, pick),
            Ty::Both(a, b) => {
                self.named_in(a, needs, out, pick);
                self.named_in(b, needs, out, pick);
            }
            Ty::Var(_) | Ty::Never | Ty::Top => {}
        }
    }

    /// The type parameters of the polymorphic type written as the
    /// annotation of `b`, which are rigid in the check of its value, rows
    /// too.
    fn rigid_params(&self, b: &Binding) -> Vec<TyVarId> {
        if known::top_written(&b.pattern).is_none() {
            return Vec::new();
        }
        b.rigid.clone()
    }

    /// [`Self::rigid_params`], each with its mode: a row is a rigid row.
    fn rigid_modes(&self, b: &Binding) -> Vec<(TyVarId, Mode)> {
        let Some(written) = known::top_written(&b.pattern) else {
            return Vec::new();
        };
        let mut modes = vec![Mode::Value; b.rigid.len()];
        let table = |id: TypeId| self.s.row_params.get(&id).cloned().unwrap_or_default();
        row_uses(written, Mode::Value, &b.rigid, &mut modes, &table);
        b.rigid.iter().copied().zip(modes).collect()
    }

    /// A rigid type of the annotation of `b` may not come to a variable made
    /// before the check of `b` (`outside`): the value would then use a type
    /// from outside as the type parameter, which stands for every type.
    fn rigid_escapes(&mut self, b: &Binding, outside: usize) {
        let rigid: Vec<(super::V, TyVarId)> = self
            .rigid_params(b)
            .into_iter()
            .filter_map(|id| match self.tyvars.get(&id) {
                Some(Ty::Con(Head::Rigid(v), _, _)) => Some((*v, id)),
                _ => None,
            })
            .collect();
        if rigid.is_empty() {
            return;
        }
        let mut reached = Vec::new();
        for st in &self.s.vars[..outside] {
            for t in st.lower.iter().chain(&st.upper) {
                rigid_heads(t, &mut reached);
            }
        }
        for (v, id) in rigid {
            if !reached.contains(&v) {
                continue;
            }
            let name = self
                .p
                .ty_var_names
                .get(id.0 as usize)
                .cloned()
                .unwrap_or_default();
            self.error(
                code::TYPE_MISMATCH,
                b.pattern.span,
                format!(
                    "the type parameter `{name}` of the written type stands for every type, but a value from outside this binding is used as an `{name}`: take that value as a parameter, or write its type in place of `{name}`"
                ),
            );
        }
    }

    /// The value of `b` has been checked: from now on each rigid type of
    /// its annotation is a type variable again, also in the state of the
    /// solver, so that each use of the name instantiates it. A rigid type
    /// that went outside has been reported; its type variable takes its
    /// place there too, so it gives no more errors.
    fn release_rigid(&mut self, b: &Binding, level: u32) {
        let mut map = HashMap::new();
        for id in self.rigid_params(b) {
            let Some(Ty::Con(Head::Rigid(r), _, _)) = self.tyvars.get(&id).cloned() else {
                continue;
            };
            let v = self.s.fresh_at(level);
            self.s.vars[v.0 as usize].input = true;
            self.s.vars[v.0 as usize].name = self.p.ty_var_names.get(id.0 as usize).cloned();
            self.tyvars.insert(id, Ty::Var(v));
            map.insert(r, Ty::Var(v));
        }
        if !map.is_empty() {
            self.s.map_states(&|t| {
                let mut found = Vec::new();
                rigid_heads(t, &mut found);
                found
                    .iter()
                    .any(|r| map.contains_key(r))
                    .then(|| replace_rigid(t, &map))
            });
        }
    }

    /// `t` with each released rigid type replaced by the type variable of
    /// its type parameter.
    fn end_rigid(&self, t: &Ty) -> Ty {
        let mut rigid = Vec::new();
        rigid_heads(t, &mut rigid);
        let map: HashMap<_, _> = rigid
            .into_iter()
            .filter_map(|r| {
                let id = self.rigid_params.get(&r)?;
                match self.tyvars.get(id)? {
                    v @ Ty::Var(_) => Some((r, v.clone())),
                    _ => None,
                }
            })
            .collect();
        if map.is_empty() {
            return t.clone();
        }
        replace_rigid(t, &map)
    }

    /// The type variables written in a binding's annotations. Those of
    /// `rigid` are rigid types until the value has been checked.
    pub fn new_tyvars(&mut self, ids: &[TyVarId], rigid: &[(TyVarId, Mode)]) {
        for id in ids {
            if let Some((_, mode)) = rigid.iter().find(|(r, _)| r == id) {
                let v = self.s.fresh_at(self.s.level);
                self.s.vars[v.0 as usize].name = self.p.ty_var_names.get(id.0 as usize).cloned();
                self.s.vars[v.0 as usize].rigid = true;
                self.s.vars[v.0 as usize].row = *mode;
                self.rigid_params.insert(v, *id);
                self.tyvars.insert(
                    *id,
                    Ty::Con(Head::Rigid(v), super::lits::ValueSet::ALL, Vec::new()),
                );
                continue;
            }
            let v = self.s.fresh_at(self.s.level);
            self.s.vars[v.0 as usize].input = true;
            self.s.vars[v.0 as usize].name = self.p.ty_var_names.get(id.0 as usize).cloned();
            self.tyvars.insert(*id, Ty::Var(v));
        }
    }

    // ---- Problems ----

    pub fn error(&mut self, code: &'static str, span: Span, message: impl Into<String>) {
        let source = self.p.module(self.module).source;
        let d = Diagnostic::error(code, Some(source), span, message);
        // One problem found two times at one place is reported once.
        if !self.diags.contains(&d) {
            self.diags.push(d);
        }
    }

    pub fn warning(&mut self, code: &'static str, span: Span, message: impl Into<String>) {
        let source = self.p.module(self.module).source;
        self.diags
            .push(Diagnostic::warning(code, Some(source), span, message));
    }

    /// The inferred type of an exported binding may not use a type
    /// of its module that is not exported. A written type at the top of
    /// its pattern is checked by name resolution.
    ///
    /// `shown` is the shown type of `d` (`display::shown`), when
    /// [`Self::exported_type_needed`]: it is simplified once for the text of
    /// the scheme too.
    fn exported_type(&mut self, d: &Def, shown: Result<Ty, ()>) {
        let Ok(shown) = shown else {
            // As simplifying it again would: the failure is noted again.
            self.s.coalescing_failed.set(true);
            self.report_coalescing(d.span);
            return;
        };
        let mut found = Vec::new();
        uses_types(&shown, &mut found);
        let mut names: Vec<(String, bool)> = Vec::new();
        for id in found {
            let def = self.p.ty(id);
            if !def.exported && !names.iter().any(|(name, _)| name == &def.name) {
                names.push((def.name.clone(), def.module == self.module));
            }
        }
        for (name, local) in names {
            let location = if local { " of this module" } else { "" };
            self.error(
                code::EXPORT_HIDDEN_TYPE,
                d.span,
                format!("`{}` is exported, but its inferred type uses the type `{name}`{location}, which is not exported", d.name),
            );
        }
    }

    /// Whether [`Self::exported_type`] checks `d`: an exported binding
    /// without a written type that fixes it.
    fn exported_type_needed(&self, d: &Def) -> bool {
        let DefKind::Binding { var, .. } = d.kind else {
            return false;
        };
        d.exported
            && !self
                .written
                .get(&var)
                .is_some_and(|t| !value_dependent(self.p, t))
    }

    /// In a written type, a union with two or more type variables as
    /// members may only be in an output place, and an intersection with a
    /// type variable only in an input place. `pol` is the place of `t`.
    pub(super) fn check_places(&mut self, t: &Type, pol: Pol, depth: u32) {
        if depth == 0 && value_dependent(self.p, t) {
            self.check_value_places(t, pol);
            return;
        }
        if depth > 64 {
            return;
        }
        match &t.kind {
            TypeKind::Named { ty, args } => {
                if let TypeRef::Custom(id) = ty
                    && matches!(self.p.ty(*id).body, TypeBody::Alias(_))
                {
                    let e = self.expand(t);
                    self.check_places(&e, pol, depth + 1);
                    return;
                }
                let vs = match ty {
                    TypeRef::Custom(id) => self.s.variance.get(id).cloned().unwrap_or_default(),
                    TypeRef::Builtin(b) => builtin_variance(*b),
                };
                for (i, a) in args.iter().enumerate() {
                    let v = vs.get(i).copied().unwrap_or(Variance::Inv);
                    self.check_places(a, pol.by(v), depth);
                }
            }
            TypeKind::Tuple(ts) => {
                for a in ts {
                    self.check_places(a, pol, depth);
                }
            }
            TypeKind::Record { fields } => {
                for (_, field) in fields {
                    self.check_places(field, pol, depth);
                }
            }
            TypeKind::Fn {
                params,
                ret,
                err: _,
                env,
            } => {
                for p in params {
                    self.check_places(&p.ty, pol.flip(), depth);
                }
                for x in [Some(&**ret), env.as_deref()].into_iter().flatten() {
                    self.check_places(x, pol, depth);
                }
            }
            TypeKind::Union(ts) => {
                let vars = ts
                    .iter()
                    .filter(|m| matches!(self.expand(m).kind, TypeKind::Var(_)))
                    .count();
                if vars >= 2 && pol != Pol::Pos {
                    self.error(
                        code::TYPE_PLACE,
                        t.span,
                        "a union with two or more type variables as members may only be in an output place: inference could not choose the variable for a value that comes here",
                    );
                }
                for a in ts {
                    self.check_places(a, pol, depth);
                }
            }
            TypeKind::Inter(ts) => {
                if pol != Pol::Neg
                    && ts
                        .iter()
                        .any(|m| matches!(self.expand(m).kind, TypeKind::Var(_)))
                {
                    self.error(
                        code::TYPE_PLACE,
                        t.span,
                        "an intersection with a type variable may only be in an input place: inference could not give a value that is in both",
                    );
                }
                for a in ts {
                    self.check_places(a, pol, depth);
                }
            }
            TypeKind::Diff(ts) => {
                if let Some((first, rest)) = ts.split_first() {
                    self.check_places(first, pol, depth);
                    for a in rest {
                        self.check_places(a, Pol::Both, depth);
                    }
                }
            }
            TypeKind::Lit(_)
            | TypeKind::Of { .. }
            | TypeKind::Var(_)
            | TypeKind::Hole
            | TypeKind::Error => {}
        }
    }

    /// `check_places` for the types written in a pattern of a binding
    /// (`Pos`) or a parameter (`Neg`).
    fn check_pattern_places(&mut self, q: &Pattern, pol: Pol) {
        match &q.kind {
            PatternKind::Typed { ty, .. } => self.check_places(ty, pol, 0),
            PatternKind::Named { pattern, .. } | PatternKind::Keyed { pattern, .. } => {
                self.check_pattern_places(pattern, pol)
            }
            PatternKind::Constructor { args: ps, .. }
            | PatternKind::Tuple(ps)
            | PatternKind::Data { parts: ps, .. }
            | PatternKind::Error(ps)
            | PatternKind::List { items: ps, .. } => {
                for x in ps {
                    self.check_pattern_places(x, pol);
                }
            }
            _ => {}
        }
    }

    /// Sets the module whose code is typed or shown: types of other modules
    /// are shown with the name of their module.
    pub fn set_module(&mut self, m: ModuleId) {
        if self.module == m && !self.s.type_names.is_empty() {
            return;
        }
        self.module = m;
        self.s.type_names = type_names(self.p, m);
    }

    /// Where the occurs check of a binding starts: the number of variables
    /// and of bounds given so far.
    pub fn occurs_mark(&self) -> (usize, usize) {
        (self.s.vars.len(), self.s.touched.len())
    }

    /// Reports a type that has itself inside it, among the variables
    /// made or given bounds since `mark`.
    pub fn check_occurs(&mut self, mark: (usize, usize), span: Span) {
        let mut roots: Vec<super::V> = (mark.0..self.s.vars.len())
            .map(|i| super::V(i as u32))
            .collect();
        roots.extend(self.s.touched[mark.1..].iter().copied());
        if self.s.occurs(roots) {
            self.error(
                code::TYPE_OCCURS,
                span,
                "this type has itself inside it, through a type variable",
            );
        }
        let failures = self.s.failures.len();
        self.s.check_need_meets();
        if self.s.failures.len() > failures {
            self.flush(span, None);
        }
        self.report_coalescing(span);
    }

    /// Unknown-type and partial-scheme fallbacks are only recovery after
    /// a diagnostic. A successful checker result must never contain one.
    fn report_coalescing(&mut self, span: Span) {
        if self.s.coalescing_failed.replace(false) {
            self.coalescing_failed = true;
            if !self.diags.iter().any(Diagnostic::is_error) {
                self.error(
                    code::TYPE_OCCURS,
                    span,
                    "this type has itself inside it, through a type variable",
                );
            }
        }
    }

    fn position(&self, span: Span) -> String {
        self.position_in(self.module, span, false)
    }

    /// Notes follow the same source-origin rule as primary diagnostics.
    /// A virtual expansion offset is never a bare position in the user's file.
    fn position_in(&self, module: ModuleId, span: Span, qualified: bool) -> String {
        let m = self.p.module(module);
        if let Some(origin) = self.p.origin(module, span) {
            let file = self.sources.get(origin.source);
            let (line, col) = LineIndex::new(&file.text).line_col(origin.span.start);
            return format!("{}:{line}:{col}", file.display);
        }
        let (line, col) = LineIndex::new(&self.sources.get(m.source).text).line_col(span.start);
        if qualified {
            format!("{}:{line}:{col}", m.path)
        } else {
            format!("{line}:{col}")
        }
    }

    /// `l <: r`, with problems reported at `span`.
    pub fn sub(&mut self, l: &Ty, r: &Ty, span: Span) {
        self.fix_notes = self.fixed_reached(l, r);
        self.s.constrain(l, r);
        self.flush(span, None);
    }

    /// Hold failures that the match coverage check reports
    /// instead: value-set failures, and a labelled type of the subject that no
    /// pattern at the place takes while a pattern takes another member of a
    /// union it is declared in (see `uncovered_member`).
    pub fn sub_case(&mut self, l: &Ty, r: &Ty, span: Span) -> Vec<(super::solve::Failure, Span)> {
        self.s.constrain(l, r);
        let failures = std::mem::take(&mut self.s.failures);
        let (held, ordinary): (Vec<_>, Vec<_>) = failures
            .into_iter()
            .partition(|f| f.kind == FailKind::Values || self.uncovered_member(f));
        self.s.failures = ordinary;
        self.flush(span, None);
        held.into_iter().map(|f| (f, span)).collect()
    }

    /// Missing members of a fitted match are coverage failures, so they must
    /// reach `defer_failure` rather than produce an extra subtype error.
    pub fn sub_fitted_match(&mut self, l: &Ty, r: &Ty, span: Span) {
        self.fix_notes = self.fixed_reached(l, r);
        self.s.constrain(l, r);
        let failures = std::mem::take(&mut self.s.failures);
        self.s.failures = failures
            .into_iter()
            .filter(|f| !self.uncovered_member(f))
            .collect();
        self.flush(span, None);
    }

    /// A failure `C <: P` of a match subject where `C` is a labelled type
    /// that no pattern at the place takes, and some pattern there takes
    /// another member of a declared union with `C` (`True` against `False`,
    /// both in `Bool = True | False`). Missing members of that union must
    /// produce only the coverage error. A labelled type with no union in common with the
    /// patterns (`Some` against `Ok`) is still a type error.
    pub(crate) fn uncovered_member(&self, f: &super::solve::Failure) -> bool {
        if f.kind != FailKind::Mismatch {
            return false;
        }
        let Some(h @ Head::Named(TypeRef::Custom(_))) = f.lhs.head() else {
            return false;
        };
        let mut ms = Vec::new();
        super::solve::flatten_union(std::slice::from_ref(&f.rhs), &mut ms);
        if ms.iter().any(|m| m.head() == Some(h)) {
            return false;
        }
        ms.iter().filter_map(Ty::head).any(|g| {
            self.s
                .alias_folds
                .iter()
                .any(|a| a.has_head(h) && a.has_head(g))
        })
    }

    /// `l <: r`, where `r` comes from the written type at `other`.
    pub fn sub2(&mut self, l: &Ty, r: &Ty, span: Span, other: Span) {
        self.fix_notes = self.fixed_reached(l, r);
        self.s.constrain(l, r);
        self.flush(span, Some(other));
    }

    /// Reports the first problem the solver found since the last flush.
    pub fn flush(&mut self, span: Span, other: Option<Span>) {
        if self.s.failures.is_empty() {
            self.fix_notes.clear();
            return;
        }
        // needs denote sets of environments. A same-key
        // conjunction is the ordinary intersection of whole service values,
        // not a demand that every covariant argument be inhabited. In
        // particular Read(Never), whose field is () -> Never, is inhabited
        // by a stopping or diverging function. The solver does not
        // have nominal bodies; use the ordinary coverage test here.
        let failures = std::mem::take(&mut self.s.failures);
        let f = failures.into_iter().find(|f| {
            if f.kind != FailKind::NeedMeet {
                return true;
            }
            let left = display::known_shown(&self.s, &f.lhs);
            let right = display::known_shown(&self.s, &f.rhs);
            let meet = self.s.inter(vec![left, right]);
            self.useful(
                &[],
                &[super::coverage::Pat::Wild(None)],
                &[super::coverage::Col::of(meet)],
            )
            .is_none()
        });
        let Some(f) = f else {
            self.fix_notes.clear();
            return;
        };
        let (l, r) = (
            display::show(&self.s, &f.lhs),
            display::show(&self.s, &f.rhs),
        );
        let (code, mut message) = match &f.kind {
            FailKind::Mismatch | FailKind::Values => (
                code::TYPE_MISMATCH,
                format!("`{l}` is not a subtype of `{r}`"),
            ),
            FailKind::Invariant => (
                code::TYPE_INVARIANT,
                format!(
                    "`{l}` and `{r}` must be equal: they are arguments of two forms of one type constructor whose parameter does not change, which are put together"
                ),
            ),
            FailKind::RowKey => (
                code::ENV_FORMS,
                format!(
                    "the need's row `{l}` has no entry for `{r}`, so providing `{r}` here would silently replace a `{r}` that the caller passes in `{l}`: state the entry, as `(..{l}, {r})`"
                ),
            ),
            FailKind::NeedMeet => (
                code::ENV_FORMS,
                format!(
                    "the service requirements `{l}` and `{r}` have an empty intersection and cannot be satisfied"
                ),
            ),
            FailKind::EnvForms => (
                code::ENV_FORMS,
                format!(
                    "`{l}` and `{r}` do not agree: a service in an environment meets a need when it is a subtype of the needed form as a value, and two forms of one type constructor are one entry, so arguments whose parameter does not change must be equal"
                ),
            ),
            FailKind::Ambiguous if constructor_member(&f.lhs, &f.rhs) => (
                code::TYPE_AMBIGUOUS,
                format!(
                    "cannot infer a principal type: a value of `{l}` could go to the member of `{r}` with its type constructor or to a type variable of it, and the two give different types"
                ),
            ),
            FailKind::Ambiguous => (
                code::TYPE_AMBIGUOUS,
                format!("a value of `{l}` could go to more than one type variable of `{r}`"),
            ),
            FailKind::NonPrincipalIntersection => (
                code::TYPE_AMBIGUOUS,
                format!(
                    "cannot infer a principal type for `{l} <: {r}`: different intersection members admit different bounds"
                ),
            ),
        };
        if let Some(o) = other {
            message.push_str(&format!(" (the type at {} needs it)", self.position(o)));
        }
        if code == code::TYPE_MISMATCH
            && f.lhs.head() == Some(Head::Shape(super::ShapeId::positional(1)))
            && scalar_requirement(&f.rhs)
            && let Some(hint) = self.parenthesized_data_hint(span)
        {
            message.push_str(&hint);
        }
        if matches!(f.kind, FailKind::Mismatch | FailKind::Values)
            && let Some(hint) = self.constructor_call_hint(&f.lhs, span)
        {
            message.push_str(&hint);
        }
        if let Some(fixed) = self.fix_notes.iter().find_map(|v| self.reads.fixed.get(v)) {
            message.push_str(&format!(
                " (this type was fixed here: {})",
                self.position_in(fixed.module, fixed.span, true)
            ));
        }
        self.fix_notes.clear();
        self.error(code, span, message);
    }

    /// The hint for a mismatch at a binding `pattern = value`.
    fn binding_hint(&self, pattern: &Pattern, value: &Expr) -> Option<String> {
        self.constructor_hint_value(value)
            .or_else(|| self.chain_annotation_hint(pattern, value))
    }

    /// `k : ((B1) -> R1) & ((B2) -> R2) = (B1) { … } & (B2) { … }`. An
    /// intersection of function types takes every parameter to every
    /// result, so it is not the type of a chain: the type of a chain is
    /// one function type, from the union of the parameters to the union of
    /// the results.
    fn chain_annotation_hint(&self, pattern: &Pattern, value: &Expr) -> Option<String> {
        if !matches!(value.kind, ExprKind::Fn(_) | ExprKind::Multi(_)) {
            return None;
        }
        let written = known::top_written(pattern)?;
        let TypeKind::Inter(members) = &written.kind else {
            return None;
        };
        let text = &self.sources.get(self.p.module(self.module).source).text;
        let source = |span: Span| text.get(span.start as usize..span.end as usize);
        let mut params = Vec::new();
        let mut results = Vec::new();
        for m in members {
            // `((Up) -> 1)` is one-item data of a function: the grouping
            // that was meant is `{ (Up) -> 1 }`.
            let m = match &m.kind {
                TypeKind::Tuple(items) if items.len() == 1 => &items[0],
                _ => m,
            };
            let TypeKind::Fn {
                params: ps,
                ret,
                err: None,
                env: None,
            } = &m.kind
            else {
                return None;
            };
            let [FnParamType { label: None, ty }] = ps.as_slice() else {
                return None;
            };
            params.push(source(ty.span)?);
            results.push(source(ret.span)?);
        }
        Some(format!(
            ". An intersection of function types is not the type of a chain; write one function type: `({}) -> {{ {} }}`",
            params.join(" | "),
            results.join(" | ")
        ))
    }

    /// The same hint for a value written as a bare zero-field constructor,
    /// when the mismatch is reported at its binding rather than at the value.
    fn constructor_hint_value(&self, e: &Expr) -> Option<String> {
        let ExprKind::Name(ValueRef::Ctor(c)) = &e.kind else {
            return None;
        };
        let TypeBody::Custom(ctors) = &self.p.ty(c.ty).body else {
            return None;
        };
        if !ctors
            .get(c.index as usize)
            .is_some_and(|d| d.fields.is_empty())
        {
            return None;
        }
        let text = &self.sources.get(self.p.module(self.module).source).text;
        let source = text.get(e.span.start as usize..e.span.end as usize)?;
        Some(format!(
            ". `{source}` is a constructor function; call it: `{source}()`"
        ))
    }

    /// A bare zero-field constructor written where its result is expected:
    /// the value is the constructor function, so offer the call.
    fn constructor_call_hint(&self, lhs: &Ty, span: Span) -> Option<String> {
        let Ty::Fn(ft) = lhs else {
            return None;
        };
        if ft.parts() != Some(&[]) || ft.env != Ty::Never {
            return None;
        }
        let Ty::Con(Head::Named(TypeRef::Custom(id)), _, _) = &ft.ret else {
            return None;
        };
        let TypeBody::Custom(ctors) = &self.p.ty(*id).body else {
            return None;
        };
        let [ctor] = ctors.as_slice() else {
            return None;
        };
        if !ctor.fields.is_empty() {
            return None;
        }
        let text = &self.sources.get(self.p.module(self.module).source).text;
        let source = text.get(span.start as usize..span.end as usize)?;
        let segments: Vec<&str> = source.split('.').collect();
        let word = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_alphanumeric() || c == '_');
        if segments.len() > 2 || !segments.iter().all(|s| word(s)) {
            return None;
        }
        if segments.last() != Some(&ctor.name.as_str()) {
            return None;
        }
        Some(format!(
            ". `{source}` is a constructor function; call it: `{source}()`"
        ))
    }

    /// Only offer a grouping repair for written, one-position data at the
    /// diagnostic's expression span, never for call arguments or type syntax.
    fn parenthesized_data_hint(&self, span: Span) -> Option<String> {
        use ilang_syntax::{ast, parse::parse_expr, print::print_expr};
        let text = &self.sources.get(self.p.module(self.module).source).text;
        let source = text.get(span.start as usize..span.end as usize)?;
        if !source.starts_with('(') {
            return None;
        }
        let expression = parse_expr(source).ok()?;
        let ast::ExprKind::Data(items) = &expression.kind else {
            return None;
        };
        let [ast::DItem::Pos(inner)] = items.as_slice() else {
            return None;
        };
        Some(format!(
            ". Parentheses construct one-item data. Use braces `{{ }}` to group an expression: `{{ {} }}`.",
            print_expr(inner)
        ))
    }

    pub fn union(&mut self, ms: Vec<Ty>, span: Span) -> Ty {
        let t = self.s.union(ms);
        self.flush(span, None);
        t
    }

    /// The union of environments.
    fn env_union(&mut self, ms: Vec<Ty>, span: Span) -> Ty {
        let t = self.s.env_union(ms);
        self.flush(span, None);
        t
    }

    /// `N` in `M` for two environments, with problems reported
    /// at `span`, and `other` the place of the written type.
    fn sub_env(&mut self, l: &Ty, r: &Ty, span: Span, other: Option<Span>) {
        self.fix_notes = self.fixed_reached(l, r);
        self.s.constrain_env(l, r);
        self.flush(span, other);
    }

    // ---- Effects ----

    pub fn add_env(&mut self, t: Ty) {
        self.s.mark_row(&t);
        if t != Ty::Never
            && let Some(e) = self.effects.last_mut()
        {
            e.env.push(t);
        }
    }

    /// The need of an entry of the effect stack.
    fn pop_effects(&mut self, span: Span) -> Ty {
        let e = self.effects.pop().unwrap_or_default();
        self.env_union(e.env, span)
    }

    // ---- Written types ----

    /// A written type in inference: `_` is a new variable, and a
    /// type variable is the variable of its binding. `local` gives the type
    /// parameters of a definition.
    pub fn conv(&mut self, t: &Type, local: &HashMap<TyVarId, Ty>) -> Ty {
        self.conv_mode(t, local, Mode::Value)
    }

    fn conv_mode(&mut self, t: &Type, local: &HashMap<TyVarId, Ty>, mode: Mode) -> Ty {
        let result = match &t.kind {
            TypeKind::Lit(v) => Ty::literal(v),
            TypeKind::Named { ty, args } => {
                if let TypeRef::Custom(id) = ty
                    && let TypeBody::Alias(body) = &self.p.ty(*id).body
                {
                    if self.reads.templates.contains_key(id) || value_dependent(self.p, body) {
                        let modes = self.s.rows(Head::Named(*ty), args.len());
                        let args = args
                            .iter()
                            .zip(modes)
                            .map(|(a, row)| self.conv_mode(a, local, row))
                            .collect();
                        return self.instantiate_alias(*id, args, mode);
                    }
                    if self.alias_depth > 64 {
                        return self.s.fresh();
                    }
                    let params = self.p.ty(*id).params.clone();
                    let mut map = HashMap::new();
                    let modes = self.s.rows(Head::Named(*ty), args.len());
                    for (((_, tv), a), row) in params.iter().zip(args).zip(modes) {
                        let a = self.conv_mode(a, local, row);
                        map.insert(*tv, a);
                    }
                    self.alias_depth += 1;
                    let r = self.conv_mode(body, &map, mode);
                    self.alias_depth -= 1;
                    return r;
                }
                if *ty == TypeRef::Builtin(BuiltinType::Never) {
                    return Ty::Never;
                }
                let modes = self.s.rows(Head::Named(*ty), args.len());
                let args = args
                    .iter()
                    .zip(modes)
                    .map(|(a, row)| self.conv_mode(a, local, row))
                    .collect();
                Ty::named(*ty, args)
            }
            TypeKind::Var(tv) => {
                if let Some(t) = local.get(tv).or_else(|| self.tyvars.get(tv)).cloned() {
                    if mode != Mode::Value {
                        self.s.mark_mode(&t, mode);
                    }
                    return t;
                }
                let v = self.s.fresh_input();
                if let Ty::Var(x) = v {
                    self.s.vars[x.0 as usize].name =
                        self.p.ty_var_names.get(tv.0 as usize).cloned();
                }
                self.tyvars.insert(*tv, v.clone());
                v
            }
            TypeKind::Of { value, site, .. } => self.read_annotation(*value, *site),
            TypeKind::Hole | TypeKind::Error => self.s.fresh_input(),
            TypeKind::Tuple(ts) => Ty::tuple(ts.iter().map(|a| self.conv(a, local)).collect()),
            TypeKind::Record { fields } => Ty::record(
                fields
                    .iter()
                    .map(|(label, ty)| (label.name.clone(), self.conv(ty, local)))
                    .collect(),
            ),
            TypeKind::Fn {
                params,
                ret,
                err: _,
                env,
            } => {
                let params = params
                    .iter()
                    .map(|p| {
                        (
                            p.label.as_ref().map(|l| l.name.clone()),
                            self.conv(&p.ty, local),
                        )
                    })
                    .collect();
                let ret = self.conv(ret, local);
                let env = match env {
                    Some(e) if !matches!(e.kind, TypeKind::Hole) => {
                        self.conv_mode(e, local, Mode::Env)
                    }
                    _ => Ty::Never,
                };
                Ty::Fn(Box::new(FnTy::new(params, ret, env)))
            }
            TypeKind::Union(ts) => {
                let ms: Vec<Ty> = ts.iter().map(|a| self.conv_mode(a, local, mode)).collect();
                if mode == Mode::Env {
                    self.note_row_lacks(&ms);
                }
                let r = self.s.union_mode(ms, mode);
                self.flush(t.span, None);
                r
            }
            TypeKind::Inter(ts) => {
                let ms = ts.iter().map(|a| self.conv_mode(a, local, mode)).collect();
                let r = self.s.normalize_mode(Ty::Inter(ms), mode);
                self.flush(t.span, None);
                r
            }
            TypeKind::Diff(ts) => {
                let mut a = self.conv_mode(&ts[0], local, mode);
                for part in &ts[1..] {
                    let h = self.conv_mode(part, local, mode);
                    let mut members = Vec::new();
                    super::solve::flatten_union(std::slice::from_ref(&h), &mut members);
                    if members
                        .iter()
                        .any(|m| m.head().is_none() && *m != Ty::Never)
                    {
                        self.error(
                            code::TYPE_DIFF_VAR,
                            part.span,
                            "the right side of `-` may only have members with a type constructor",
                        );
                        continue;
                    }
                    a = self.s.normalize_mode(Ty::Diff(Box::new(a), members), mode);
                    self.flush(t.span, None);
                }
                a
            }
        };
        if mode != Mode::Value {
            self.s.mark_mode(&result, mode);
        }
        result
    }

    /// `t` with the aliases at its top expanded.
    pub fn expand(&self, t: &Type) -> Type {
        let mut cur = t.clone();
        for _ in 0..64 {
            let TypeKind::Named {
                ty: TypeRef::Custom(id),
                args,
            } = &cur.kind
            else {
                break;
            };
            let def = self.p.ty(*id);
            let TypeBody::Alias(body) = &def.body else {
                break;
            };
            let map: HashMap<TyVarId, &Type> = def.params.iter().map(|p| p.1).zip(args).collect();
            cur = subst(body, &map);
        }
        cur
    }

    /// Notes the type written at the top of the pattern of a binding.
    fn note_binding(&mut self, b: &Binding) {
        let mut p = &b.pattern;
        let mut names = Vec::new();
        loop {
            match &p.kind {
                PatternKind::Named { binder, pattern } => {
                    names.push(binder.var);
                    p = pattern;
                }
                PatternKind::Typed {
                    binder: Some(binder),
                    ty,
                } => {
                    names.push(binder.var);
                    for v in names {
                        self.written.insert(v, ty.clone());
                    }
                    break;
                }
                _ => break,
            }
        }
    }

    // ---- Names and constructors ----

    pub(super) fn instantiate(&mut self, s: &Scheme) -> Ty {
        if s.level == u32::MAX {
            return s.ty.clone();
        }
        self.s.freshen(&s.ty, s.level, &mut HashMap::new())
    }

    /// The field types of a constructor, with `targs` for the type
    /// parameters of its type.
    pub fn ctor_fields(&mut self, c: CtorRef, targs: &[Ty]) -> Vec<(Option<String>, Ty)> {
        let def = self.p.ty(c.ty);
        let map: HashMap<TyVarId, Ty> = def
            .params
            .iter()
            .map(|p| p.1)
            .zip(targs.iter().cloned())
            .collect();
        let TypeBody::Custom(ctors) = &def.body else {
            return Vec::new();
        };
        let Some(ctor) = ctors.get(c.index as usize) else {
            return Vec::new();
        };
        ctor.fields
            .iter()
            .map(|f| {
                (
                    f.label.as_ref().map(|l| l.name.clone()),
                    self.conv(&f.ty, &map),
                )
            })
            .collect()
    }

    pub fn fresh_args(&mut self, t: TypeId) -> Vec<Ty> {
        self.s
            .rows(Head::Named(TypeRef::Custom(t)), self.p.ty(t).params.len())
            .map(|row| {
                let a = self.s.fresh();
                if row != Mode::Value {
                    self.s.mark_mode(&a, row);
                }
                a
            })
            .collect()
    }

    /// A constructor is a function from its fields to its type, with
    /// the field labels; with no fields it is a value.
    fn ctor_value(&mut self, c: CtorRef) -> Ty {
        let targs = self.fresh_args(c.ty);
        let fields = self.ctor_fields(c, &targs);
        let t = Ty::named(TypeRef::Custom(c.ty), targs);
        Ty::Fn(Box::new(FnTy::new(fields, t, Ty::Never)))
    }

    fn prim(&self, b: BuiltinType) -> Ty {
        Ty::named(TypeRef::Builtin(b), Vec::new())
    }

    pub fn bool_ty(&self) -> Ty {
        self.b.bool_.clone()
    }

    // ---- Expressions ----

    pub fn infer(&mut self, e: &Expr) -> Ty {
        self.infer_k(e, &Knowledge::unknown()).0
    }

    /// The type of `e`, and its known type, `Top` when it has none.
    /// `expected` is the expected type of its place, `Top` for none.
    pub fn infer_k(&mut self, e: &Expr, expected: &Knowledge) -> (Ty, Knowledge) {
        if let Some((ty, known)) = self.checked_holes.get(&e.span).cloned() {
            return (ty, known);
        }
        // A frame per node retains the argument's effects independently of
        // where an expansion later places or drops that checked node.
        let observe = !self.p.typed_macros.is_empty();
        if observe {
            self.effects.push(Effects::default());
        }
        let row_allowed = std::mem::take(&mut self.row_value_allowed);
        let result = self.infer_k_inner(e, expected);
        if self.s.mode(&result.0) == Mode::Env && !row_allowed {
            self.error(code::ENV_TYPE, e.span, "an environment row may only be bound, captured or provided after `<-`; it is not ordinary data");
        }
        self.row_value_allowed = row_allowed;
        // A name with a selection table, where a function type is expected.
        let result = match self.select_by_expected(e, expected) {
            Some(selected) => selected,
            None => result,
        };
        if observe {
            let effects = self.pop_effects(e.span);
            self.add_env(effects.clone());
            self.expression_effects
                .insert((self.module, e.span), effects);
            self.expression_known
                .insert((self.module, e.span), result.1.clone());
        }
        self.numeric_handles
            .insert((self.module, e.span), result.0.clone());
        result
    }

    fn infer_k_inner(&mut self, e: &Expr, expected: &Knowledge) -> (Ty, Knowledge) {
        let same = |t: Ty| (t.clone(), Knowledge::certain(t));
        match &e.kind {
            ExprKind::Int(n) => same(known::scalar_literal(BuiltinType::Int, n.to_string())),
            ExprKind::Float(_) => same(self.prim(BuiltinType::Float)),
            ExprKind::String(s) => same(known::scalar_literal(BuiltinType::String, s.clone())),
            ExprKind::Name(ValueRef::Local(v)) => {
                self.note_use(*v, e.span);
                let t = match self.locals.get(v).cloned() {
                    Some(s) => self.instantiate(&s),
                    None => self.s.fresh_input(),
                };
                (
                    t,
                    self.kvars
                        .get(v)
                        .cloned()
                        .unwrap_or_else(Knowledge::unknown),
                )
            }
            ExprKind::Name(ValueRef::Def(d)) => {
                if self.p.typed_macros.contains(d) && !self.in_callee {
                    self.error(
                        code::MACRO_RESERVED,
                        e.span,
                        "a typed macro is allowed only as an expression call, not as a value",
                    );
                }
                let scheme = self.defs.get(d).cloned();
                let k = match self.p.def(*d).kind {
                    // An imported name, and a member `m.x` of an
                    // imported module, have their type scheme.
                    DefKind::Binding { var, .. }
                        if d.module != self.module && !self.group_defs.contains(d) =>
                    {
                        self.note_use(var, e.span);
                        // A displayed weak type can reflect only earlier callers'
                        // lower bounds. Preserve the definition's facts across imports.
                        let fact = self.kvars.get(&var).map_or(Ty::Top, |k| k.fact.clone());
                        Knowledge {
                            hint: scheme.map_or(Ty::Top, |s| self.other_known(&s.ty)),
                            fact,
                        }
                    }
                    DefKind::Binding { var, .. } => {
                        self.note_use(var, e.span);
                        self.kvars
                            .get(&var)
                            .cloned()
                            .unwrap_or_else(Knowledge::unknown)
                    }
                    DefKind::External { .. }
                    | DefKind::Runtime { .. }
                    | DefKind::ServiceAccessor { .. } => {
                        Knowledge::certain(scheme.map_or(Ty::Top, |s| {
                            let k = display::known(&self.s, &s.ty, s.level);
                            self.note_general(&k);
                            k
                        }))
                    }
                };
                let t = match self.defs.get(d).cloned() {
                    Some(s) => self.instantiate(&s),
                    None => self.s.fresh_input(),
                };
                (t, k)
            }
            ExprKind::Name(ValueRef::Ctor(c)) => {
                let t = self.ctor_value(*c);
                (t, Knowledge::certain(self.ctor_known(*c)))
            }
            ExprKind::Tuple(items) => {
                // A part has the matching part of the expected type.
                let shape = super::ShapeId::positional(items.len() as u32);
                let data = expected.member(Head::Shape(shape));
                let parts: Vec<_> = (0..items.len()).map(|i| data.part(i)).collect();
                let (ts, ks) = items
                    .iter()
                    .zip(&parts)
                    .map(|(x, p)| self.infer_k(x, p))
                    .unzip();
                (Ty::tuple(ts), Knowledge::tuple(ks))
            }
            ExprKind::Record { base, fields } => {
                // Closed labelled data. A spread `..e` gives
                // every key of `e`, whose known type has one data member.
                if base.is_none() && fields.is_empty() {
                    self.out.empty_records.insert((self.module, e.span));
                }
                let base_types = base
                    .as_ref()
                    .map(|b| (b, self.infer_k(b, &Knowledge::unknown())));
                let base_shape = match &base_types {
                    Some((b, (_, bk))) => {
                        let data: Vec<_> = known::members(&bk.hint)
                            .into_iter()
                            .filter(|m| matches!(m.head(), Some(Head::Shape(_))))
                            .collect();
                        match (known::members(&bk.hint).len(), data.as_slice()) {
                            (1, [Ty::Con(Head::Shape(shape), _, _)]) => Some(*shape),
                            _ => {
                                let k = display::show_known(&self.s, &bk.hint);
                                self.error(
                                    code::NEEDS_KNOWN_TYPE,
                                    b.span,
                                    format!(
                                        "a spread `..e` needs a known type for `e` with exactly one member, which is data, but it has `{k}`"
                                    ),
                                );
                                return (self.s.fresh(), Knowledge::unknown());
                            }
                        }
                    }
                    None => None,
                };
                let mut names = HashSet::new();
                let mut given: Vec<(String, Ty, Knowledge)> = Vec::new();
                let expected_data = match known::members(&expected.hint).as_slice() {
                    [Ty::Con(Head::Shape(shape), _, _)] => {
                        Some((*shape, expected.member(Head::Shape(*shape))))
                    }
                    _ => None,
                };
                for (name, value) in fields {
                    if !names.insert(name.name.clone()) {
                        self.error(
                            code::DUPLICATE_RECORD_LABEL,
                            name.span,
                            format!("the record label `{}` is repeated", name.name),
                        );
                    }
                    let expected_field = match &expected_data {
                        Some((shape, xs)) => shape
                            .label_index(&name.name)
                            .map_or_else(Knowledge::unknown, |i| xs.part(i)),
                        None => Knowledge::unknown(),
                    };
                    let (ty, known) = self.infer_k(value, &expected_field);
                    if !given.iter().any(|(g, _, _)| *g == name.name) {
                        given.push((name.name.clone(), ty, known));
                    }
                }
                let (mut keys, mut types, mut knowns): (
                    Vec<Option<String>>,
                    Vec<Ty>,
                    Vec<Knowledge>,
                ) = (Vec::new(), Vec::new(), Vec::new());
                if let (Some(shape), Some((b, (bt, bk)))) = (base_shape, &base_types) {
                    let parts: Vec<Ty> = (0..shape.len()).map(|_| self.s.fresh()).collect();
                    self.sub(bt, &Ty::data(shape, parts.clone()), b.span);
                    let kparts: Vec<_> = (0..shape.len()).map(|i| bk.part(i)).collect();
                    for ((key, t), k) in shape.keys().into_iter().zip(parts).zip(kparts) {
                        if key
                            .as_ref()
                            .is_some_and(|l| given.iter().any(|(g, _, _)| g == l))
                        {
                            continue;
                        }
                        keys.push(key);
                        types.push(t);
                        knowns.push(k);
                    }
                }
                for (label, t, k) in given {
                    keys.push(Some(label));
                    types.push(t);
                    knowns.push(k);
                }
                let positions = keys.iter().filter(|k| k.is_none()).count() as u32;
                let shape = super::ShapeId::new(positions, keys.iter().flatten().cloned());
                // Canonical order: positions, then labels in byte order.
                let mut order: Vec<usize> = (0..keys.len()).collect();
                order.sort_by(|&a, &b| keys[a].cmp(&keys[b]));
                let t = Ty::data(shape, order.iter().map(|&i| types[i].clone()).collect());
                let ordered: Vec<_> = order.iter().map(|&i| knowns[i].clone()).collect();
                let k = Knowledge {
                    hint: Ty::data(shape, ordered.iter().map(|k| k.hint.clone()).collect()),
                    fact: Ty::data(shape, ordered.iter().map(|k| k.fact.clone()).collect()),
                };
                self.out
                    .data_shapes
                    .insert((self.module, e.span), (shape, base_shape));
                (t, k)
            }
            ExprKind::List { items, rest } => {
                let head = Head::Named(TypeRef::Builtin(BuiltinType::List));
                let (item_exp, list_exp) = match known::members(&expected.hint).as_slice() {
                    [m @ Ty::Con(_, _, xs)] if m.head() == Some(head) && xs.len() == 1 => {
                        (expected.member(head).part(0), expected.member(head))
                    }
                    _ => (Knowledge::unknown(), Knowledge::unknown()),
                };
                let t = self.s.fresh();
                let mut ks = Vec::new();
                for x in items {
                    let (xt, xk) = self.infer_k(x, &item_exp);
                    self.sub(&xt, &t, x.span);
                    ks.push(xk);
                }
                let list = Ty::named(TypeRef::Builtin(BuiltinType::List), vec![t]);
                if let Some(r) = rest {
                    let (rt, rk) = self.infer_k(r, &list_exp);
                    self.sub(&rt, &list, r.span);
                    ks.push(rk.member(head).part(0));
                }
                let k = self
                    .kunion_knowledge(ks)
                    .map(|t| Ty::named(TypeRef::Builtin(BuiltinType::List), vec![t.clone()]));
                (list, k)
            }
            ExprKind::BitArray(segs) => {
                for s in segs {
                    let want = self.format(s.format.as_ref(), s.span);
                    let t = self.infer(&s.value);
                    self.sub(&t, &want, s.value.span);
                }
                same(self.prim(BuiltinType::BitArray))
            }
            ExprKind::Block(b) => self.block(&b.stmts, b.span, expected),
            ExprKind::Fn(f) => self.function(f, expected),
            ExprKind::Multi(gs) => self.multi(gs, expected, e.span),
            ExprKind::Case { subject, clauses } => self.case(subject, clauses, e.span, expected),
            ExprKind::Call { callee, args } => self.call(callee, None, args, e.span),
            ExprKind::Field { target, name } => self.field(target, name, e.span),
            ExprKind::TupleIndex {
                target,
                index,
                index_span,
            } => self.tuple_index(
                target,
                index.to_u32().unwrap_or(u32::MAX),
                *index_span,
                e.span,
            ),
            ExprKind::RecordUpdate {
                ctor,
                ctor_span,
                base,
                fields,
            } => self.record_update(*ctor, *ctor_span, base, fields),
            ExprKind::Unary { op, expr } => {
                let want = self.prim(match op {
                    UnOp::Neg => BuiltinType::Int,
                    UnOp::NegFloat => BuiltinType::Float,
                });
                let t = self.infer(expr);
                self.sub(&t, &want, expr.span);
                if *op == UnOp::Neg
                    && let Some(n) = known::neg_literal(expr)
                {
                    same(known::scalar_literal(BuiltinType::Int, n))
                } else {
                    same(want)
                }
            }
            ExprKind::Binary { op, lhs, rhs } => self.binary(*op, lhs, rhs, e.span),
            ExprKind::Error => (self.s.fresh_input(), Knowledge::unknown()),
        }
    }

    /// Types a binary operator expression, including the pipe.
    fn binary(&mut self, op: BinOp, lhs: &Expr, rhs: &Expr, span: Span) -> (Ty, Knowledge) {
        use BinOp::*;
        if op == Pipe {
            // `a |> f(b)` is `f(a, b)`, and `a |> f` is `f(a)`: `a` is the
            // first argument, with its expected type.
            let first = Some(lhs);
            return match &rhs.kind {
                ExprKind::Call { callee, args } => self.call(callee, first, args, span),
                _ => self.call(rhs, first, &[], span),
            };
        }
        let (operand, result) = match op {
            Or | And => (Some(self.bool_ty()), self.bool_ty()),
            Eq | NotEq => (None, self.bool_ty()),
            Lt | LtEq | Gt | GtEq => (Some(self.prim(BuiltinType::Int)), self.bool_ty()),
            LtFloat | LtEqFloat | GtFloat | GtEqFloat => {
                (Some(self.prim(BuiltinType::Float)), self.bool_ty())
            }
            Concat => (
                Some(self.prim(BuiltinType::String)),
                self.prim(BuiltinType::String),
            ),
            Add | Sub | Mul | Div | Rem => (
                Some(self.prim(BuiltinType::Int)),
                self.prim(BuiltinType::Int),
            ),
            AddFloat | SubFloat | MulFloat | DivFloat => (
                Some(self.prim(BuiltinType::Float)),
                self.prim(BuiltinType::Float),
            ),
            Pipe => unreachable!(),
        };
        let (lt, lk) = self.infer_k(lhs, &Knowledge::unknown());
        let (rt, rk) = self.infer_k(rhs, &Knowledge::unknown());
        // `==` on values of disjoint known types would always give the
        // same result.
        if matches!(op, Eq | NotEq) && known::disjoint(&lk.fact, &rk.fact) {
            let (l, r) = (
                display::show_known(&self.s, &lk.fact),
                display::show_known(&self.s, &rk.fact),
            );
            let (operator, result) = if op == Eq {
                ("==", "False")
            } else {
                ("!=", "True")
            };
            let finite = |t: &Ty| {
                let ms = known::members(t);
                !ms.is_empty()
                    && ms
                        .iter()
                        .all(|m| m.scalar().is_some() && m.values().is_finite())
            };
            let single = |t: &Ty| {
                let ms = known::members(t);
                ms.len() == 1 && ms[0].values().is_finite() && ms[0].values().items().count() == 1
            };
            let message = if single(&lk.fact) && single(&rk.fact) {
                format!(
                    "both sides are constants, `{l}` and `{r}`, which can never be equal, so `{operator}` is always `{result}`"
                )
            } else if finite(&lk.fact) && finite(&rk.fact) {
                format!(
                    "the values `{l}` and `{r}` can never be equal, so `{operator}` is always `{result}`"
                )
            } else {
                format!(
                    "the two sides have the known types `{l}` and `{r}`, which can never be equal, so `{operator}` is always `{result}`"
                )
            };
            self.warning(code::EQ_DISJOINT, span, message);
        }
        if matches!(op, Eq | NotEq) {
            self.comparison_handles
                .push(((self.module, span), lt.clone(), rt.clone()));
        }
        if let Some(want) = operand {
            self.sub(&lt, &want, lhs.span);
            self.sub(&rt, &want, rhs.span);
        }
        (result.clone(), Knowledge::certain(result))
    }

    fn call(
        &mut self,
        callee: &Expr,
        first: Option<&Expr>,
        args: &[Arg],
        span: Span,
    ) -> (Ty, Knowledge) {
        let was_callee = std::mem::replace(&mut self.in_callee, true);
        let (f, kf) = self.infer_k(callee, &Knowledge::unknown());
        self.in_callee = was_callee;
        let typed_definition = match callee.kind {
            ExprKind::Name(ValueRef::Def(d)) if self.p.typed_macros.contains(&d) => Some(d),
            _ => None,
        };
        let typed_signature = f.clone();
        let kfn = known::one_fn(&kf.hint).filter(|k| !groups::is_multi(k));
        // A call with labels through a value constrains
        // the argument data, whose shape is read from the call, against the
        // member of that shape.
        if kfn.is_none()
            && args.iter().any(|a| a.label.is_some())
            && !matches!(callee.kind, ExprKind::Name(ValueRef::Ctor(_)))
        {
            return self.shaped_call(&f, first, args, span, typed_definition);
        }
        let skip = usize::from(first.is_some());
        let n = skip + args.len();
        // The parameter that each argument goes to.
        let ctor = matches!(callee.kind, ExprKind::Name(ValueRef::Ctor(_)));
        if !ctor && let Some(a) = args.iter().find_map(|a| a.label.as_ref()) {
            self.error(
                code::CALL_LABELS,
                a.span,
                "an argument by label may only be given to a constructor; give the arguments of a function by position",
            );
        }
        let to: Option<Vec<usize>> = if args.iter().any(|a| a.label.is_some()) {
            match &kfn {
                None if !ctor => None,
                None => {
                    self.error(
                        code::NEEDS_KNOWN_TYPE,
                        callee.span,
                        "a call with an argument by label needs a known function type for the function; write the type of the function, or give the arguments by position",
                    );
                    None
                }
                Some(k) => {
                    let labels: Vec<Option<String>> =
                        (0..k.arity().unwrap_or(0)).map(|i| k.label(i)).collect();
                    let given: Vec<(Option<&Ident>, Span)> = first
                        .iter()
                        .map(|x| (None, x.span))
                        .chain(args.iter().map(|a| (a.label.as_ref(), a.value.span)))
                        .collect();
                    self.place(&labels, &given, span)
                }
            }
        } else {
            Some((0..n).collect())
        };
        // An argument has the expected type of its parameter, with the
        // type variables that matching the other arguments fixes. Function
        // expressions with a parameter with no written type are typed after
        // the others, and are left out of that matching.
        let params: Option<Vec<Ty>> = match (&kfn, &to) {
            (Some(k), Some(to)) => Some(
                to.iter()
                    .map(|i| {
                        k.parts()
                            .and_then(|ps| ps.get(*i))
                            .map_or(Ty::Top, Ty::clone)
                    })
                    .collect(),
            ),
            _ => None,
        };
        let values: Vec<&Expr> = first
            .into_iter()
            .chain(args.iter().map(|a| &a.value))
            .collect();
        let spans: Vec<Span> = values.iter().map(|a| a.span).collect();
        let mut typed: Vec<Option<(Ty, Knowledge)>> = vec![None; n];
        let mut sigma = known::Sigma::new();
        let mut fact_sigma = known::Sigma::new();
        let fact_fn = known::one_fn(&kf.fact);
        let fact_hidden = fact_fn
            .as_ref()
            .map_or_else(Vec::new, |k| self.hidden_inputs(k));
        let hidden = kfn
            .as_ref()
            .map_or_else(Vec::new, |k| self.hidden_inputs(k));
        for later in [false, true] {
            for (i, a) in values.iter().enumerate() {
                if (params.is_some() && (known::open_fn(a) || self.selects(a))) != later {
                    continue;
                }
                let expected = match &params {
                    Some(ps) => Knowledge {
                        hint: self
                            .ksubst(&ps[i], &self.whole_sigma(&sigma, &hidden), true)
                            .unwrap_or(Ty::Top),
                        fact: fact_fn
                            .as_ref()
                            .and_then(|f| f.parts())
                            .and_then(|ps| ps.get(to.as_ref()?[i]))
                            .and_then(|p| {
                                self.ksubst(p, &self.fact_sigma(&fact_sigma, &fact_hidden), true)
                            })
                            .unwrap_or(Ty::Top),
                    },
                    None => Knowledge::unknown(),
                };
                // A need variable can also name a function parameter's
                // type. Binding that same row value to
                // another row-typed parameter is forwarding, not inspecting
                // or spreading it as ordinary data. Use the actual
                // formal type; a structural hint is not evidence.
                let saved_row = self.row_value_allowed;
                self.row_value_allowed = !ctor
                    && matches!((&f, &to), (Ty::Fn(ft), Some(to))
                        if ft.parts().and_then(|ps| ps.get(to[i]))
                            .is_some_and(|p| self.s.mode(p) == Mode::Env));
                let (t, k) = self.infer_k(a, &expected);
                self.row_value_allowed = saved_row;
                if let (Some(ps), false) = (&params, later) {
                    self.match_k(&ps[i], &k.hint, &mut sigma, 0);
                    if let Some(p) = fact_fn
                        .as_ref()
                        .and_then(|f| f.parts())
                        .and_then(|ps| ps.get(to.as_ref().unwrap()[i]))
                    {
                        self.match_k(p, &k.fact, &mut fact_sigma, 0);
                    }
                }
                typed[i] = Some((t, k));
            }
        }
        let typed: Vec<(Ty, Knowledge)> = typed.into_iter().flatten().collect();
        let Some(to) = to else {
            return (self.s.fresh(), Knowledge::unknown());
        };
        if crate::syn3_facts::on()
            && let Some(k) = &kfn
        {
            self.syn3_call_fact(callee, first, args, span, ctor, k, &to);
        }
        // `order[p]` is the argument that goes to the parameter `p`.
        let mut order = vec![0u32; n];
        for (g, p) in to.iter().enumerate() {
            order[*p] = g as u32;
        }
        self.out.args.insert((self.module, span), order.clone());
        let placed: Vec<(Ty, Span)> = order
            .iter()
            .map(|g| (typed[*g as usize].0.clone(), spans[*g as usize]))
            .collect();
        let known = match &kfn {
            Some(k) if k.arity() == Some(n) => {
                let ks: Vec<Knowledge> =
                    order.iter().map(|g| typed[*g as usize].1.clone()).collect();
                self.call_known(&kf, &ks)
            }
            _ => Knowledge::unknown(),
        };
        // A direct call of a name with a selection
        // table has the type of the branches that the known types of the
        // arguments select.
        let selection = if args.iter().all(|a| a.label.is_none()) {
            let ks: Vec<Ty> = typed.iter().map(|x| x.1.fact.clone()).collect();
            self.select_at_call(callee, &ks, span)
        } else {
            Ok(None)
        };
        let (f, no_branch) = match selection {
            Ok(selected) => (selected.unwrap_or(f), None),
            Err(message) => (f, Some(message)),
        };
        let mut argument_mismatch = false;
        let typed_argument_types =
            typed_definition.map(|_| placed.iter().map(|(t, _)| t.clone()).collect());
        let t = match &f {
            Ty::Fn(ft) if !groups::is_multi(ft) && ft.arity() == Some(placed.len()) => {
                let parts = ft.parts().expect("data parameter").to_vec();
                for (i, ((t, s), p)) in placed.iter().zip(&parts).enumerate() {
                    let argument_diagnostics = self.diags.len();
                    self.sub2(t, p, *s, callee.span);
                    if no_branch.is_some()
                        && self.diags[argument_diagnostics..].iter().any(|diagnostic| {
                            diagnostic.code == code::TYPE_MISMATCH && diagnostic.span == *s
                        })
                    {
                        let given = display::show(&self.s, t);
                        let accepted = display::show(&self.s, p);
                        let grouping_hint = (t.head()
                            == Some(Head::Shape(super::ShapeId::positional(1)))
                            && scalar_requirement(p))
                        .then(|| self.parenthesized_data_hint(*s))
                        .flatten();
                        let text = &self.sources.get(self.p.module(self.module).source).text;
                        let name = text
                            .get(callee.span.start as usize..callee.span.end as usize)
                            .filter(|name| !name.is_empty())
                            .unwrap_or("this function");
                        for diagnostic in &mut self.diags[argument_diagnostics..] {
                            if diagnostic.code == code::TYPE_MISMATCH && diagnostic.span == *s {
                                argument_mismatch = true;
                                // Keep the solver's constraint and argument
                                // location; only replace its explanation.
                                diagnostic.message = if t.values().is_finite() {
                                    format!(
                                        "`{given}` is not one of the values `{name}` accepts for argument {}: `{accepted}`",
                                        i + 1
                                    )
                                } else {
                                    format!(
                                        "`{name}` does not accept argument {} with type `{given}`; this argument must be `{accepted}`",
                                        i + 1
                                    )
                                };
                                if let Some(hint) = &grouping_hint {
                                    diagnostic.message.push_str(hint);
                                }
                            }
                        }
                    }
                }
                self.add_env(ft.env.clone());
                ft.ret.clone()
            }
            Ty::Fn(ft) => {
                // The argument data of another shape is a
                // mismatch of the parameter.
                let data = Ty::tuple(placed.iter().map(|(t, _)| t.clone()).collect());
                self.sub2(&data, &ft.param, span, callee.span);
                self.add_env(ft.env.clone());
                ft.ret.clone()
            }
            _ => {
                // The function may be a parameter: what it gives back may
                // come from outside.
                let (r, n) = (self.s.fresh_input(), self.s.fresh_input());
                let want = Ty::Fn(Box::new(FnTy::new(
                    placed.into_iter().map(|(t, _)| (None, t)).collect(),
                    r.clone(),
                    n.clone(),
                )));
                self.sub(&f, &want, span);
                self.add_env(n);
                r
            }
        };
        if let Some(message) = no_branch
            && !argument_mismatch
        {
            self.error(code::NO_BRANCH_SELECTED, span, message);
        }
        if let Some(definition) = typed_definition {
            let mut input_spans = HashSet::new();
            for value in &values {
                let mut e = (*value).clone();
                visit_expr_mut(&mut e, &mut |e| {
                    input_spans.insert(e.span);
                    true
                });
                for binder in expression_binders(value) {
                    input_spans.insert(binder.span);
                }
            }
            self.pending_typed.push(PendingTyped {
                definition,
                module: self.module,
                span,
                signature: typed_signature,
                argument_types: typed_argument_types.expect("typed call arguments retained"),
                input_spans,
                locals: self.locals.clone(),
                known: self.kvars.clone(),
            });
        }
        (t, known)
    }

    /// A call through a value with labelled arguments: the argument data
    /// has the shape that the call writes, with its parts in canonical
    /// order.
    fn shaped_call(
        &mut self,
        f: &Ty,
        first: Option<&Expr>,
        args: &[Arg],
        span: Span,
        typed_definition: Option<DefId>,
    ) -> (Ty, Knowledge) {
        let mut positions: Vec<Ty> = Vec::new();
        let mut labelled: Vec<(String, Ty)> = Vec::new();
        if let Some(first) = first {
            positions.push(self.infer_k(first, &Knowledge::unknown()).0);
        }
        for a in args {
            let t = self.infer_k(&a.value, &Knowledge::unknown()).0;
            match &a.label {
                None => positions.push(t),
                Some(l) if labelled.iter().any(|(g, _)| *g == l.name) => {
                    self.error(
                        code::CALL_LABELS,
                        l.span,
                        format!("the label `{}` is given twice", l.name),
                    );
                }
                Some(l) => labelled.push((l.name.clone(), t)),
            }
        }
        labelled.sort_by(|a, b| a.0.cmp(&b.0));
        let shape = super::ShapeId::new(
            positions.len() as u32,
            labelled.iter().map(|(l, _)| l.clone()),
        );
        let mut parts = positions;
        parts.extend(labelled.into_iter().map(|(_, t)| t));
        let (r, n) = (self.s.fresh_input(), self.s.fresh_input());
        let want = groups::with_data(groups::group_data(shape, &parts), r.clone(), n.clone());
        self.sub(f, &Ty::Fn(Box::new(want)), span);
        self.add_env(n);
        if let Some(definition) = typed_definition {
            let values: Vec<_> = first
                .into_iter()
                .chain(args.iter().map(|a| &a.value))
                .collect();
            let mut input_spans = HashSet::new();
            for value in &values {
                let mut expression = (*value).clone();
                visit_expr_mut(&mut expression, &mut |e| {
                    input_spans.insert(e.span);
                    true
                });
                for binder in expression_binders(value) {
                    input_spans.insert(binder.span);
                }
            }
            let mut order: Vec<_> = first
                .into_iter()
                .map(|_| None)
                .chain(
                    args.iter()
                        .map(|a| a.label.as_ref().map(|l| l.name.as_str())),
                )
                .enumerate()
                .collect();
            order.sort_by(|(i, a), (j, b)| a.cmp(b).then(i.cmp(j)));
            self.out.args.insert(
                (self.module, span),
                order.into_iter().map(|(i, _)| i as u32).collect(),
            );
            self.pending_typed.push(PendingTyped {
                definition,
                module: self.module,
                span,
                signature: f.clone(),
                argument_types: parts,
                input_spans,
                locals: self.locals.clone(),
                known: self.kvars.clone(),
            });
        }
        (r, Knowledge::unknown())
    }

    /// A multi-shape function value. With an
    /// expected type that is one function type whose shape the value has,
    /// it is the function of that shape group. In every other place it has
    /// the type `{ B_g1 | … | B_gm } -> R_all` over its groups, and no
    /// known type.
    fn multi(&mut self, gs: &[MultiGroup], expected: &Knowledge, span: Span) -> (Ty, Knowledge) {
        if let [Ty::Fn(want)] = known::members(&expected.hint).as_slice()
            && !groups::is_multi(want)
            && let Some(n) = want.arity()
        {
            let shape = super::ShapeId::positional(n as u32);
            if let Some(i) = gs.iter().position(|g| g.shape == shape) {
                self.out
                    .selected_groups
                    .insert((self.module, span), i as u32);
                return self.infer_k(&gs[i].value, expected);
            }
        }
        let (ret, env) = (self.s.fresh(), self.s.fresh());
        let mut data = Vec::new();
        for g in gs {
            let (t, _) = self.infer_k(&g.value, &Knowledge::unknown());
            let parts: Vec<Ty> = match &t {
                Ty::Fn(f) if f.arity() == Some(g.shape.len()) => {
                    f.parts().expect("data parameter").to_vec()
                }
                _ => (0..g.shape.len()).map(|_| self.s.fresh_input()).collect(),
            };
            // The results and the needs of every group are those of the
            // value (the need is shared by all branches).
            let part = FnTy::new(
                parts.iter().map(|p| (None, p.clone())).collect(),
                ret.clone(),
                env.clone(),
            );
            data.push(groups::group_data(g.shape, &parts));
            self.sub(&t, &Ty::Fn(Box::new(part)), g.value.span);
        }
        let param = if data.len() == 1 {
            data.pop().unwrap()
        } else {
            Ty::Union(data)
        };
        (
            Ty::Fn(Box::new(groups::with_data(param, ret, env))),
            Knowledge::unknown(),
        )
    }

    /// Records a call for the resolver-aware label migration (`syn3_facts`).
    #[allow(clippy::too_many_arguments)]
    fn syn3_call_fact(
        &self,
        callee: &Expr,
        first: Option<&Expr>,
        args: &[Arg],
        span: Span,
        ctor: bool,
        k: &FnTy,
        to: &[usize],
    ) {
        use crate::syn3_facts::{ArgFact, Fact, direct, record};
        let params: Vec<Option<String>> = (0..k.arity().unwrap_or(0)).map(|i| k.label(i)).collect();
        let skip = usize::from(first.is_some());
        let wanted = if ctor {
            args.iter().enumerate().any(|(i, a)| {
                a.label.is_none() && params.get(to[skip + i]).is_some_and(Option::is_some)
            })
        } else {
            args.iter().any(|a| a.label.is_some())
        };
        if !wanted || to.len() != params.len() {
            return;
        }
        record(Fact::Call {
            file: crate::syn3_facts::File::of(self.sources, self.p.module(self.module).source),
            span,
            callee: callee.span,
            callee_direct: direct(callee) || matches!(callee.kind, ExprKind::Field { .. }),
            ctor,
            first: first.map(|f| (f.span, direct(f))),
            args: args
                .iter()
                .map(|a| ArgFact {
                    label: a.label.as_ref().map(|l| l.span),
                    value: a.value.span,
                    direct: direct(&a.value),
                })
                .collect(),
            params,
            to: to.to_vec(),
        });
    }

    /// Arguments by position go to the first parameters, and
    /// arguments by label to the parameter with that label. Gives the
    /// parameter of each argument.
    fn place(
        &mut self,
        labels: &[Option<String>],
        given: &[(Option<&Ident>, Span)],
        span: Span,
    ) -> Option<Vec<usize>> {
        let mut slots: Vec<bool> = vec![false; labels.len()];
        let mut to = Vec::new();
        let mut pos = 0;
        let mut ok = true;
        for (label, s) in given {
            let i = match label {
                None => {
                    pos += 1;
                    (pos <= labels.len()).then_some(pos - 1)
                }
                Some(l) => labels
                    .iter()
                    .position(|x| x.as_deref() == Some(l.name.as_str())),
            };
            match (i, label) {
                (Some(i), _) if !slots[i] => {
                    slots[i] = true;
                    to.push(i);
                }
                (Some(_), Some(l)) => {
                    ok = false;
                    self.error(
                        code::CALL_LABELS,
                        l.span,
                        format!("the parameter `{}` gets more than one argument", l.name),
                    );
                }
                (None, Some(l)) => {
                    ok = false;
                    self.error(
                        code::CALL_LABELS,
                        l.span,
                        format!("the function has no parameter with the label `{}`", l.name),
                    );
                }
                (_, None) => {
                    ok = false;
                    self.error(
                        code::FN_ARITY,
                        *s,
                        format!("the function has only {} parameters", labels.len()),
                    );
                }
            }
        }
        if ok && slots.iter().any(|s| !s) {
            let missing: Vec<String> = labels
                .iter()
                .zip(&slots)
                .enumerate()
                .filter(|(_, (_, s))| !**s)
                .map(|(i, (l, _))| match l {
                    Some(l) => format!("`{l}`"),
                    None => format!("{}", i + 1),
                })
                .collect();
            self.error(
                code::CALL_LABELS,
                span,
                format!(
                    "every parameter must get one argument, but {} get{} none",
                    missing.join(", "),
                    if missing.len() == 1 { "s" } else { "" }
                ),
            );
            return None;
        }
        ok.then_some(to)
    }

    /// Records a use of a name that is known to be made by a
    /// constructor.
    fn note_use(&mut self, v: VarId, span: Span) {
        if let Some(c) = self.known.get(&v) {
            self.out.known_ctors.insert((self.module, span), *c);
        }
    }

    /// The variable of a name that is bound by a pattern.
    fn name_var(&self, e: &Expr) -> Option<VarId> {
        match &e.kind {
            ExprKind::Name(ValueRef::Local(v)) => Some(*v),
            ExprKind::Name(ValueRef::Def(d)) => match self.p.def(*d).kind {
                DefKind::Binding { var, .. } => Some(var),
                DefKind::External { .. }
                | DefKind::Runtime { .. }
                | DefKind::ServiceAccessor { .. } => None,
            },
            _ => None,
        }
    }

    /// The constructor that the name `e` is known to be made by, if any.
    fn known_ctor(&self, e: &Expr) -> Option<CtorRef> {
        self.known.get(&self.name_var(e)?).copied()
    }

    /// The type arguments of the value of the name `e` inside a clause that
    /// makes it known to be made by a constructor.
    fn known_ctor_args(&self, e: &Expr) -> Option<Vec<Ty>> {
        self.known_args.get(&self.name_var(e)?).cloned()
    }

    fn ctor_name(&self, c: CtorRef) -> String {
        match &self.p.ty(c.ty).body {
            TypeBody::Custom(cs) => cs[c.index as usize].name.clone(),
            TypeBody::Alias(_) => String::new(),
        }
    }

    /// For editors: the constructors that may have made the value of `v` in
    /// `v.f`, whose fields may be written after the dot, whatever `f` is.
    fn note_field_ctors(&mut self, known_ctor: Option<CtorRef>, kv: &Knowledge, span: Span) {
        let ctors = match known_ctor {
            Some(c) => vec![c],
            None if kv.hint == Ty::Top => return,
            None => {
                let mut out = Vec::new();
                for m in known::members(&kv.hint) {
                    match &m {
                        Ty::Con(Head::Named(TypeRef::Custom(id)), _, _) => {
                            if let TypeBody::Custom(cs) = &self.p.ty(*id).body {
                                out.extend(
                                    (0..cs.len() as u32).map(|index| CtorRef { ty: *id, index }),
                                );
                            }
                        }
                        _ => return,
                    }
                }
                out
            }
        };
        self.field_ctors.insert((self.module, span), ctors);
    }

    /// Types `v.f`: every constructor that may have made `v`
    /// has a field with the label `f`, and `v.f` has the union of their
    /// types.
    fn field(&mut self, target: &Expr, name: &Ident, span: Span) -> (Ty, Knowledge) {
        let (t, kv) = self.infer_k(target, &Knowledge::unknown());
        let members = known::members(&kv.hint);
        let known_ctor = self.known_ctor(target);
        // `d.f` on data reads the part with the label `f`.
        if known_ctor.is_none()
            && !members.is_empty()
            && members
                .iter()
                .all(|m| matches!(m.head(), Some(Head::Shape(_))))
        {
            return self.data_part(target, &t, &kv, Err(&name.name), name.span, span);
        }
        // The constructors that may have made `v`, each with the arguments
        // of its type in the known type of `v`, when they are known.
        let mut ctors: Vec<(CtorRef, Option<Vec<Ty>>)> = Vec::new();
        if self.keep_locals {
            self.note_field_ctors(known_ctor, &kv, span);
        }
        if let Some(c) = known_ctor {
            let args = match known::member(&kv.hint, Some(Head::Named(TypeRef::Custom(c.ty)))) {
                Some(Ty::Con(_, _, xs)) => Some(xs),
                _ => None,
            };
            ctors.push((c, args));
        } else {
            if kv.hint == Ty::Top {
                self.error(
                    code::NEEDS_KNOWN_TYPE,
                    name.span,
                    format!(
                        "`.{}` needs a known type for its value; write the parameter's type, for example `(u : User) {{ u.name }}`, or give the function where a type is expected, for example `get_name : (User) -> String = (u) {{ u.name }}`. An inferred type is solved from constraints; a known type comes from written types and earlier known facts, including the expected type, before solving",
                        name.name
                    ),
                );
                return (self.s.fresh(), Knowledge::unknown());
            }
            for m in known::members(&kv.hint) {
                let custom = match &m {
                    Ty::Con(Head::Named(TypeRef::Custom(id)), _, xs) => {
                        match &self.p.ty(*id).body {
                            TypeBody::Custom(cs) => Some((*id, xs.clone(), cs.len())),
                            TypeBody::Alias(_) => None,
                        }
                    }
                    _ => None,
                };
                let Some((id, xs, count)) = custom else {
                    let (k, m) = (
                        display::show_known(&self.s, &kv.hint),
                        display::show_known(&self.s, &m),
                    );
                    self.error(
                        code::NO_FIELD,
                        name.span,
                        format!(
                            "`.{}` needs every member of the known type `{k}` of its value to be a custom type, but `{m}` is not one",
                            name.name
                        ),
                    );
                    return (self.s.fresh(), Knowledge::unknown());
                };
                if count == 0 {
                    let tname = &self.p.ty(id).name;
                    self.error(
                        code::NO_FIELD,
                        name.span,
                        format!("`{tname}` has no constructors, so its values have no fields"),
                    );
                    return (self.s.fresh(), Knowledge::unknown());
                }
                for i in 0..count {
                    let c = CtorRef {
                        ty: id,
                        index: i as u32,
                    };
                    ctors.push((c, Some(xs.clone())));
                }
            }
        }
        // Selection takes apart this constructor's value.
        if let Some((c, _)) = ctors.iter().find(|(c, _)| {
            let ty = self.p.ty(c.ty);
            ty.module != self.module && !ty.constructors_exported
        }) {
            let ty = self.p.ty(c.ty);
            self.error(
                code::NOT_EXPORTED,
                name.span,
                format!(
                    "cannot select field `{}`: the constructors of `{}` are not exported from `{}`",
                    name.name,
                    ty.name,
                    self.p.module(ty.module).path
                ),
            );
            // Keep the ordinary field type and access metadata for error
            // recovery. The diagnostic still rejects the program.
        }
        let mut found: Vec<(CtorRef, u32)> = Vec::new();
        for (c, _) in &ctors {
            let TypeBody::Custom(cs) = &self.p.ty(c.ty).body else {
                continue;
            };
            let at = cs[c.index as usize]
                .fields
                .iter()
                .position(|f| f.label.as_ref().is_some_and(|l| l.name == name.name));
            match at {
                Some(i) => found.push((*c, i as u32)),
                None => {
                    let message = if known_ctor.is_some() {
                        format!(
                            "the constructor `{}`, which made this value, has no field with the label `{}`",
                            self.ctor_name(*c),
                            name.name
                        )
                    } else {
                        format!(
                            "not every constructor of `{}` has a field with the label `{}`",
                            self.p.ty(c.ty).name,
                            name.name
                        )
                    };
                    self.error(code::NO_FIELD, name.span, message);
                    return (self.s.fresh(), Knowledge::unknown());
                }
            }
        }
        // The type of `v` is a subtype of its known type, and of
        // the type of the constructor that made it. The field types are
        // those of the forms of these types in that bound. Inside a clause
        // that makes the subject `v` known to be made by `C`, the
        // value is in the pattern type of the clause, and the type of `v`
        // is not changed, because outside the clause it may have values of
        // other types.
        let narrowed = known_ctor.and_then(|_| self.known_ctor_args(target));
        let mut forms: Vec<Ty> = match &kv.hint {
            Ty::Top => Vec::new(),
            _ => known::members(&kv.hint)
                .iter()
                .map(|m| self.known_bound(m))
                .collect(),
        };
        let mut parts = Vec::new();
        for (c, i) in &found {
            let h = Some(Head::Named(TypeRef::Custom(c.ty)));
            let targs = match (&narrowed, forms.iter().find(|f| f.head() == h)) {
                (Some(a), _) => a.clone(),
                (None, Some(Ty::Con(_, _, xs))) => xs.clone(),
                (None, _) => {
                    let a = self.fresh_args(c.ty);
                    forms.push(Ty::named(TypeRef::Custom(c.ty), a.clone()));
                    a
                }
            };
            parts.push(self.ctor_fields(*c, &targs)[*i as usize].1.clone());
        }
        if !forms.is_empty() {
            let bound = self.union(forms, target.span);
            self.sub(&t, &bound, target.span);
        }
        let ks = ctors
            .iter()
            .zip(&found)
            .map(|((c, args), (_, i))| {
                let fact = kv.fact.clone();
                Knowledge {
                    hint: self.field_known(*c, *i as usize, args.as_deref()),
                    fact: match known::member(&fact, Some(Head::Named(TypeRef::Custom(c.ty)))) {
                        Some(Ty::Con(_, _, xs)) => self.field_known(*c, *i as usize, Some(&xs)),
                        _ => Ty::Top,
                    },
                }
            })
            .collect();
        let k = self.kunion_knowledge(ks);
        self.out
            .access
            .insert((self.module, span), super::Access::Field(found));
        (self.union(parts, name.span), k)
    }

    /// Projection `v.k` requires every member of the known type of `v` is data
    /// with more than k positions.
    fn tuple_index(
        &mut self,
        target: &Expr,
        k: u32,
        index_span: Span,
        span: Span,
    ) -> (Ty, Knowledge) {
        let (t, kv) = self.infer_k(target, &Knowledge::unknown());
        if kv.hint == Ty::Top {
            self.error(
                code::NEEDS_KNOWN_TYPE,
                index_span,
                "`.k` needs a known type for its value; write its type, such as `x: (A, B)`",
            );
            return (self.s.fresh(), Knowledge::unknown());
        }
        self.data_part(target, &t, &kv, Ok(k), index_span, span)
    }

    /// For `.k` (`Ok(k)`) and `.f` (`Err(f)`) on data, every member of
    /// the known type `kv` of the value is data with
    /// that key, at one place in canonical order; the value has the union
    /// of those parts.
    fn data_part(
        &mut self,
        target: &Expr,
        t: &Ty,
        kv: &Knowledge,
        key: Result<u32, &str>,
        key_span: Span,
        span: Span,
    ) -> (Ty, Knowledge) {
        let key_text = match key {
            Ok(k) => k.to_string(),
            Err(f) => f.to_string(),
        };
        let mut forms = Vec::new();
        let mut parts = Vec::new();
        let mut kparts = Vec::new();
        let mut index: Option<usize> = None;
        for m in known::members(&kv.hint) {
            let found = match (&m, key) {
                (Ty::Con(Head::Shape(shape), _, _), Ok(k)) => {
                    (k < shape.positions()).then_some(k as usize)
                }
                (Ty::Con(Head::Shape(shape), _, _), Err(f)) => shape.label_index(f),
                _ => {
                    let (whole, m) = (
                        display::show_known(&self.s, &kv.hint),
                        display::show_known(&self.s, &m),
                    );
                    self.error(
                        code::NO_FIELD,
                        key_span,
                        format!(
                            "`.{key_text}` needs every member of the known type `{whole}` of its value to be data, but `{m}` is not"
                        ),
                    );
                    return (self.s.fresh(), Knowledge::unknown());
                }
            };
            let Some(i) = found else {
                let m = display::show_known(&self.s, &m);
                self.error(
                    code::NO_FIELD,
                    key_span,
                    format!("the data `{m}` has no part `{key_text}`"),
                );
                return (self.s.fresh(), Knowledge::unknown());
            };
            if index.is_some_and(|j| j != i) {
                let whole = display::show_known(&self.s, &kv.hint);
                self.error(
                    code::NO_FIELD,
                    key_span,
                    format!(
                        "the part `{key_text}` is at different places in the members of `{whole}`; read it after a type test"
                    ),
                );
                return (self.s.fresh(), Knowledge::unknown());
            }
            index = Some(i);
            kparts.push(kv.member(m.head().unwrap()).part(i));
            let form = self.known_bound(&m);
            if let Ty::Con(_, _, ys) = &form {
                parts.push(ys[i].clone());
            }
            forms.push(form);
        }
        let Some(index) = index else {
            self.error(
                code::NEEDS_KNOWN_TYPE,
                key_span,
                format!("`.{key_text}` needs a known type for its value"),
            );
            return (self.s.fresh(), Knowledge::unknown());
        };
        let bound = self.union(forms, target.span);
        self.sub(t, &bound, target.span);
        self.out
            .access
            .insert((self.module, span), super::Access::Part(index as u32));
        (self.union(parts, key_span), self.kunion_knowledge(kparts))
    }

    /// Types the record update `C(..base, f: e)`.
    fn record_update(
        &mut self,
        ctor: CtorRef,
        ctor_span: Span,
        base: &Expr,
        fields: &[(Ident, Expr)],
    ) -> (Ty, Knowledge) {
        let (bt, bk) = self.infer_k(base, &Knowledge::unknown());
        let TypeBody::Custom(ctors) = &self.p.ty(ctor.ty).body else {
            return (self.s.fresh(), Knowledge::unknown());
        };
        if ctors.len() != 1 && self.known_ctor(base) != Some(ctor) {
            let cname = ctors[ctor.index as usize].name.clone();
            self.error(
                code::NOT_KNOWN_CTOR,
                ctor_span,
                format!(
                    "`{cname}(..v, …)` needs `v` to be known to be made by `{cname}`: its type has other constructors, so `v` must be a name matched with `{cname}(…)`"
                ),
            );
        }
        // Inside a clause that makes the subject `v` known to be made by `C`,
        // the value is in the pattern type of the clause, whose
        // arguments are `old`; the type of `v` is not changed (as in
        // `field`).
        let narrowed = match self.known_ctor(base) {
            Some(c) if c == ctor => self.known_ctor_args(base),
            _ => None,
        };
        let new = self.fresh_args(ctor.ty);
        let old = match narrowed {
            Some(a) => a,
            None => {
                let old = self.fresh_args(ctor.ty);
                self.sub(
                    &bt,
                    &Ty::named(TypeRef::Custom(ctor.ty), old.clone()),
                    base.span,
                );
                old
            }
        };
        let old_fields = self.ctor_fields(ctor, &old);
        let new_fields = self.ctor_fields(ctor, &new);
        let mut given: Vec<Option<Knowledge>> = vec![None; new_fields.len()];
        for (label, e) in fields {
            let (t, k) = self.infer_k(e, &Knowledge::unknown());
            match new_fields
                .iter()
                .position(|f| f.0.as_deref() == Some(&label.name))
            {
                Some(i) if given[i].is_none() => {
                    given[i] = Some(k);
                    self.sub(&t, &new_fields[i].1, e.span);
                }
                Some(_) => self.error(
                    code::CALL_LABELS,
                    label.span,
                    format!("the field `{}` is given more than once", label.name),
                ),
                None => self.error(
                    code::NO_FIELD,
                    label.span,
                    format!(
                        "the constructor has no field with the label `{}`",
                        label.name
                    ),
                ),
            }
        }
        for (i, g) in given.iter().enumerate() {
            if g.is_none() {
                self.sub(&old_fields[i].1, &new_fields[i].1, base.span);
            }
        }
        // The known type of the call of `C` with the given fields and
        // the other fields of `v`.
        let base = bk.member(Head::Named(TypeRef::Custom(ctor.ty)));
        let ks: Vec<Knowledge> = given
            .into_iter()
            .enumerate()
            .map(|(i, g)| {
                g.unwrap_or_else(|| {
                    base.map(|t| match t {
                        Ty::Con(_, _, xs) => self.field_known(ctor, i, Some(xs)),
                        _ => Ty::Top,
                    })
                })
            })
            .collect();
        let ctor_k = Knowledge::certain(self.ctor_known(ctor));
        let k = self.call_known(&ctor_k, &ks);
        (Ty::named(TypeRef::Custom(ctor.ty), new), k)
    }

    /// The type of the value of a segment.
    pub fn format(&mut self, f: Option<&Format>, span: Span) -> Ty {
        let Some(f) = f else {
            return self.prim(BuiltinType::Int);
        };
        let name = f.name.name.as_str();
        let Some(ty) = known::format_prim(name) else {
            self.error(
                code::BAD_FORMAT,
                f.name.span,
                format!("there is no bit array format `{name}`"),
            );
            return self.s.fresh();
        };
        // Whether the format needs a length, has none, or may have one.
        let arg = match name {
            "u" | "i" => Some(true),
            "bits" | "bytes" => None,
            _ => Some(false),
        };
        match (arg, &f.arg) {
            (Some(true), None) => self.error(
                code::BAD_FORMAT,
                f.name.span,
                format!("the format `{name}` needs a length: `{name}(n)`"),
            ),
            (Some(false), Some(_)) => self.error(
                code::BAD_FORMAT,
                f.name.span,
                format!("the format `{name}` has no length"),
            ),
            _ => {}
        }
        if let Some(a) = &f.arg {
            let t = self.infer(a);
            let int = self.prim(BuiltinType::Int);
            self.sub(&t, &int, a.span);
        }
        let _ = span;
        self.prim(ty)
    }

    // ---- Blocks, functions, and bindings ----

    /// For `{ s1 … sn e }`, The last expression has the expected type
    /// of the block, and the block has its known type.
    pub fn block(&mut self, stmts: &[Stmt], span: Span, expected: &Knowledge) -> (Ty, Knowledge) {
        for (i, s) in stmts.iter().enumerate() {
            match s {
                Stmt::Bind(b) => self.local_binding(b),
                Stmt::Expr(e) if i + 1 == stmts.len() => return self.infer_k(e, expected),
                Stmt::Expr(e) => {
                    self.infer(e);
                    if has_no_effect(e) {
                        self.warning(
                            code::VALUE_NOT_USED,
                            e.span,
                            "this value is not used, and working it out does nothing",
                        );
                    }
                }
                Stmt::Env {
                    spread: true,
                    value,
                    span,
                    group,
                    ..
                } => {
                    let saved = self.row_value_allowed;
                    self.row_value_allowed = true;
                    let (v, k) = self.infer_k(value, &Knowledge::unknown());
                    self.row_value_allowed = saved;
                    self.effects.push(Effects::default());
                    let a = self.block(&stmts[i + 1..], *span, expected);
                    let env = self.pop_effects(*span);
                    let rest = if self.s.mode(&v) == Mode::Env {
                        let outside = self.lacks_of(&v);
                        let rest = self.s.env_without_row(&env, &v, &outside).unwrap_or_else(|()| {
                            self.error(code::ENV_TYPE, value.span, "an opaque callback need must use the captured row parameter when other keys are excluded; write that row and its explicit service keys");
                            env.clone()
                        });
                        let mut keys = self.s.env_keys(&rest);
                        if let Ty::Var(v) = v {
                            self.row_supplies.insert((self.module, *span), v);
                        }
                        for key in outside {
                            if !keys.contains(&key) {
                                keys.push(key);
                            }
                        }
                        self.out
                            .env_supplies
                            .insert((self.module, *span), super::EnvSupply::Row(keys));
                        rest
                    } else if let Ty::Con(Head::Shape(shape), _, parts) = &k.hint
                        && !shape.has_labels()
                    {
                        let mut keys = Vec::new();
                        for part in parts {
                            if let Some(Head::Named(r)) = part.head() {
                                if keys.contains(&r) {
                                    self.error(
                                        code::ENV_TYPE,
                                        value.span,
                                        "provided data has two parts with one service key",
                                    );
                                }
                                keys.push(r);
                            } else {
                                self.error(
                                    code::ENV_TYPE,
                                    value.span,
                                    "each provided part must have one known service type",
                                );
                            }
                        }
                        self.out
                            .env_supplies
                            .insert((self.module, *span), super::EnvSupply::Data(keys));
                        self.s.env_diff(env, parts.clone())
                    } else {
                        self.error(
                            code::ENV_TYPE,
                            value.span,
                            "a whole provide needs positional data or a captured environment row",
                        );
                        env
                    };
                    self.flush(*span, None);
                    self.add_env(rest);
                    self.check_provided_duplicates(&stmts[i + 1..], *group, *span);
                    return a;
                }
                Stmt::Env {
                    ty,
                    value,
                    span,
                    group,
                    ..
                } if matches!(ty.kind, TypeKind::Hole) => {
                    // For `r <- (e1)`: the key is the
                    // type constructor of the known type of `e1`.
                    let (v, k) = self.infer_k(value, &Knowledge::unknown());
                    let provider = [&v, &k.hint].into_iter().find_map(|t| match t {
                        Ty::Con(super::Head::Named(r), ..) => Some((*r, t.clone())),
                        _ => None,
                    });
                    let Some((r, provided)) = provider else {
                        self.error(
                            code::ENV_TYPE,
                            value.span,
                            "a provided service is keyed by its type, and the type of this value is not known to be one service type: give it a written type",
                        );
                        return self.block(&stmts[i + 1..], *span, expected);
                    };
                    self.out.services.insert((self.module, *span), r);
                    self.effects.push(Effects::default());
                    let a = self.block(&stmts[i + 1..], *span, expected);
                    let env = self.pop_effects(*span);
                    // Subtract the actual provider form, preserving
                    // its directed obligation for future instantiations.
                    self.sub2(&v, &provided, value.span, value.span);
                    let rest = self.s.env_diff(env, vec![provided]);
                    self.flush(*span, None);
                    self.add_env(rest);
                    self.check_provided_duplicates(&stmts[i + 1..], *group, *span);
                    return a;
                }
                Stmt::Env {
                    ty, value, span, ..
                } => {
                    // `! T = e1` and the rest `r`: `A ^ E ! N1 | M - T`.
                    self.check_places(ty, Pol::Pos, 0);
                    let t = self.conv_mode(ty, &HashMap::new(), Mode::Env);
                    if let Some(super::Head::Named(r)) = t.head() {
                        self.out.services.insert((self.module, *span), r);
                    }
                    let v = self.infer(value);
                    self.sub2(&v, &t, value.span, ty.span);
                    self.effects.push(Effects::default());
                    let a = self.block(&stmts[i + 1..], *span, expected);
                    let env = self.pop_effects(*span);
                    let rest = self.s.env_diff(env, vec![t]);
                    self.flush(*span, None);
                    self.add_env(rest);
                    return a;
                }
            }
        }
        // The last statement is not an expression: reported by the parser.
        let _ = span;
        let unit = self.b.unit.clone();
        (unit.clone(), Knowledge::certain(unit))
    }

    /// Handling: a row excludes every key written beside it. Keep this
    /// information even when a nested provide has already removed a key
    /// from the current body's need.
    fn note_row_lacks(&mut self, members: &[Ty]) {
        let mut flat = Vec::new();
        super::solve::flatten_union(members, &mut flat);
        let keys: Vec<TypeRef> = flat
            .iter()
            .filter_map(|t| match t.head() {
                Some(Head::Named(r)) => Some(r),
                _ => None,
            })
            .collect();
        for member in flat {
            if let Ty::Con(Head::Rigid(n), _, _) = member {
                let lacks = &mut self.s.vars[n.0 as usize].lacks;
                for key in &keys {
                    if !lacks.contains(key) {
                        lacks.push(*key);
                    }
                }
                continue;
            }
            let Ty::Var(v) = member else {
                continue;
            };
            let excluded = self.row_lacks.entry(v).or_default();
            for key in &keys {
                if !excluded.contains(key) {
                    excluded.push(*key);
                }
            }
            for (site, row) in &self.row_supplies {
                if *row == v
                    && let Some(super::EnvSupply::Row(keep)) = self.out.env_supplies.get_mut(site)
                {
                    for key in &keys {
                        if !keep.contains(key) {
                            keep.push(*key);
                        }
                    }
                }
            }
            for (site, row) in &self.row_capture_sites {
                if *row == v {
                    let excluded = self.out.env_captures.entry(*site).or_default();
                    for key in &keys {
                        if !excluded.contains(key) {
                            excluded.push(*key);
                        }
                    }
                }
            }
        }
    }

    /// The keys that the row `row` has no entry for: those written beside
    /// it.
    fn lacks_of(&self, row: &Ty) -> Vec<TypeRef> {
        match row {
            Ty::Var(v) => self.row_lacks.get(v).cloned().unwrap_or_default(),
            Ty::Con(Head::Rigid(n), _, _) => self.s.vars[n.0 as usize].lacks.clone(),
            _ => Vec::new(),
        }
    }

    fn note_type_row_lacks(&mut self, ty: &Ty) {
        match ty {
            Ty::Fn(f) => {
                self.note_row_lacks(std::slice::from_ref(&f.env));
                self.note_type_row_lacks(&f.param);
                self.note_type_row_lacks(&f.ret);
            }
            Ty::Con(_, _, parts) | Ty::Union(parts) | Ty::Inter(parts) => {
                for part in parts {
                    self.note_type_row_lacks(part);
                }
            }
            Ty::Diff(base, _) => self.note_type_row_lacks(base),
            Ty::Both(a, b) => {
                self.note_type_row_lacks(a);
                self.note_type_row_lacks(b);
            }
            _ => {}
        }
    }

    /// Duplicate-key validation applies to the items of one written provide, never to
    /// nested provides, whose later value intentionally replaces a key.
    fn check_provided_duplicates(&mut self, rest: &[Stmt], group: Option<Span>, span: Span) {
        let Some(group) = group else {
            return;
        };
        let supplied = |this: &Self, site| {
            if let Some(supply) = this.out.env_supplies.get(&(this.module, site)) {
                match supply {
                    super::EnvSupply::Data(keys) => (true, false, keys.clone()),
                    super::EnvSupply::Row(keep) => (true, true, keep.clone()),
                }
            } else {
                (
                    false,
                    false,
                    this.out
                        .services
                        .get(&(this.module, site))
                        .copied()
                        .into_iter()
                        .collect(),
                )
            }
        };
        let (spread, row, keys) = supplied(self, span);
        for stmt in rest {
            let Stmt::Env {
                group: Some(other),
                span: other_span,
                ..
            } = stmt
            else {
                break;
            };
            if *other != group {
                break;
            }
            let (other_spread, other_row, other_keys) = supplied(self, *other_span);
            if spread != other_spread {
                continue;
            }
            let duplicate = match (row, other_row) {
                (false, false) => keys.iter().any(|k| other_keys.contains(k)),
                (true, false) => other_keys.iter().any(|k| !keys.contains(k)),
                (false, true) => keys.iter().any(|k| !other_keys.contains(k)),
                (true, true) => true,
            };
            if duplicate {
                self.error(
                    code::ENV_TYPE,
                    span,
                    "two explicit services or two spreads in provided data have one service key",
                );
                break;
            }
        }
    }

    /// A function expression, and its known type. With an
    /// expected function type with as many parameters, a parameter with no
    /// type written at its top gets the known type of the matching
    /// parameter.
    fn function(&mut self, f: &Function, expected: &Knowledge) -> (Ty, Knowledge) {
        self.note_type_row_lacks(&expected.hint);
        let count = f
            .params
            .iter()
            .filter(|p| matches!(p, Param::Pattern { .. }))
            .count();
        let expected: Vec<Knowledge> = match known::members(&expected.hint).as_slice() {
            [Ty::Fn(g)] if g.arity() == Some(count) => (0..count)
                .map(|i| {
                    expected.map(|t| {
                        known::one_fn(t)
                            .and_then(|g| g.parts().and_then(|ps| ps.get(i)).cloned())
                            .unwrap_or(Ty::Top)
                    })
                })
                .collect(),
            _ => Vec::new(),
        };
        let mut params = Vec::new();
        let mut env_tys = Vec::new();
        let has_rest = f
            .params
            .iter()
            .any(|p| matches!(p, Param::Env { rest: true, .. }));
        let mut rest_env = false;
        let mut fails = false;
        for p in &f.params {
            match p {
                Param::Pattern { pattern, label } => {
                    // The values of a parameter come from the calls.
                    let start = self.s.vars.len();
                    let t = self.param(pattern);
                    self.numeric_param_handles
                        .insert((self.module, pattern.span), t.clone());
                    self.s.mark_inputs(start);
                    fails |= self.binding_may_fail(pattern, &t);
                    let k = match known::top_written(pattern) {
                        Some(ty) => Knowledge::certain(self.kconv(ty, &HashMap::new())),
                        None => expected
                            .get(params.len())
                            .cloned()
                            .unwrap_or_else(Knowledge::unknown),
                    };
                    self.fit_known(pattern, &k, false);
                    // A rest head closes its body need now. Link the
                    // parameter's expected type before checking that body,
                    // as the enclosing function subtype will do later.
                    if has_rest
                        && let Some(expected) = expected.get(params.len())
                        && expected.hint != Ty::Top
                    {
                        self.sub(&expected.hint, &t, pattern.span);
                    }
                    params.push((label.clone(), t));
                }
                Param::Env {
                    var,
                    name,
                    ty,
                    rest,
                } => {
                    rest_env |= rest;
                    self.check_places(ty, Pol::Pos, 0);
                    let t = self.conv_mode(ty, &HashMap::new(), Mode::Env);
                    if let Some(super::Head::Named(r)) = t.head() {
                        self.out.services.insert((self.module, name.span), r);
                    }
                    let k = Knowledge::certain(if *rest {
                        t.clone()
                    } else {
                        self.kconv(ty, &HashMap::new())
                    });
                    self.kvars.insert(*var, k);
                    self.locals.insert(*var, Scheme::mono(t.clone()));
                    env_tys.push(t);
                }
            }
        }
        self.note_row_lacks(&env_tys);
        for p in &f.params {
            if let Param::Env {
                rest: true,
                var,
                name,
                ..
            } = p
                && let Some(ty) = self.locals.get(var).map(|s| s.ty.clone())
            {
                let site = (self.module, name.span);
                let lacks = self.lacks_of(&ty);
                match ty {
                    Ty::Var(v) => {
                        self.row_capture_sites.insert(site, v);
                    }
                    Ty::Con(Head::Rigid(_), _, _) => {}
                    _ => continue,
                }
                self.out.env_captures.insert(site, lacks);
            }
        }
        for p in &f.params {
            if let Param::Pattern { pattern, .. } = p {
                self.check_pattern_places(pattern, Pol::Neg);
            }
        }
        if let Some(r) = &f.ret {
            for t in [Some(&r.value), r.env.as_ref()].into_iter().flatten() {
                self.check_places(t, Pol::Pos, 0);
            }
        }
        // A hole in the HIR need row preserves a written
        // result whose needs are left to inference.
        let hole = |t: &Option<Type>| matches!(t, Some(t) if matches!(t.kind, TypeKind::Hole));
        let inferred_needs = f.ret.as_ref().is_some_and(|r| hole(&r.env));
        let ret = f.ret.as_ref().map(|r| {
            let value = self.conv(&r.value, &HashMap::new());
            if inferred_needs {
                return (value, Ty::Never);
            }
            let env = r
                .env
                .as_ref()
                .map_or(Ty::Never, |t| self.conv_mode(t, &HashMap::new(), Mode::Env));
            (value, env)
        });
        // The body of a function with a written `->` part has that
        // type as its expected type.
        let body_expected = f.ret.as_ref().map_or_else(Knowledge::unknown, |r| {
            Knowledge::certain(self.kconv(&r.value, &HashMap::new()))
        });
        self.effects.push(Effects::default());
        self.function_depth += 1;
        let (a, body_known) = self.block(&f.body.stmts, f.body.span, &body_expected);
        self.function_depth -= 1;
        let known = self.fn_known(f, &expected, body_known);
        let mut env = self.pop_effects(f.span);
        // A written need takes the implicit services of the body as
        // ambient (`sub_env`). When that need is open (it forwards a row
        // of the caller), the function still needs them, so that its
        // callers, and in the end the entry, give them. A closed written
        // need keeps them ambient, as a closed function type does.
        let mut implicit = self.s.implicit_part(&env);
        for t in &env_tys {
            implicit.extend(self.s.implicit_part(t));
        }
        let forwards = Solver::open_row;
        let assert = Ty::named(self.b.assert, Vec::new());
        if rest_env {
            let declared = self.env_union(env_tys.clone(), f.span);
            if fails {
                env = self.env_union(vec![env, assert.clone()], f.span);
            }
            self.sub_env(&env, &declared, f.body.span, Some(f.span));
            env = if forwards(&declared) {
                self.env_union(implicit.clone(), f.span)
            } else {
                Ty::Never
            };
            fails = false;
        }
        let t = match (ret, &f.ret) {
            (Some((value, _)), Some(written)) if inferred_needs => {
                let body_span = match f.body.stmts.last() {
                    Some(Stmt::Expr(e)) => e.span,
                    _ => f.body.span,
                };
                self.sub2(&a, &value, body_span, written.value.span);
                let mut envs = vec![env];
                envs.extend(env_tys);
                if fails {
                    envs.push(assert);
                }
                let env = self.env_union(envs, f.span);
                Ty::Fn(Box::new(FnTy::new(params, value, env)))
            }
            (Some((value, mut renv)), Some(written)) => {
                // A function with a written value type carries the implicit
                // services its body may use.
                let mut row = vec![renv];
                if let Ty::Union(ms) = &env {
                    for id in &self.p.implicit_services {
                        let t = Ty::named(TypeRef::Custom(*id), Vec::new());
                        if ms.contains(&t) {
                            row.push(t);
                        }
                    }
                }
                renv = self.env_union(row, f.span);
                // The written `->` part is the type after the
                // parameters; `! N` has the environment parameters and
                // `Assert` when a parameter may fail.
                let body_span = match f.body.stmts.last() {
                    Some(Stmt::Expr(e)) => e.span,
                    _ => f.body.span,
                };
                let wspan = written.value.span;
                let nspan = written.env.as_ref().map_or(wspan, |t| t.span);
                self.sub2(&a, &value, body_span, wspan);
                self.sub_env(&env, &renv, f.body.span, Some(nspan));
                for t in &env_tys {
                    self.sub_env(t, &renv, nspan, None);
                }
                if fails {
                    self.sub_env(&assert, &renv, nspan, None);
                }
                if !implicit.is_empty() && forwards(&renv) {
                    let mut row = vec![renv];
                    row.extend(implicit);
                    renv = self.env_union(row, f.span);
                }
                Ty::Fn(Box::new(FnTy::new(params, value, renv)))
            }
            _ => {
                let mut envs = vec![env];
                envs.extend(env_tys);
                if fails {
                    envs.push(assert);
                }
                let env = self.env_union(envs, f.span);
                Ty::Fn(Box::new(FnTy::new(params, a, env)))
            }
        };
        (t, known)
    }

    /// Local bindings generalize only after their dependencies have been checked.
    fn local_binding(&mut self, b: &Binding) {
        let mark = self.occurs_mark();
        let direct = b.direct;
        if direct {
            self.s.level += 1;
        }
        self.check_pattern_places(&b.pattern, Pol::Pos);
        let before = self.diags.len();
        let outside = self.s.vars.len();
        self.new_tyvars(&b.ty_vars, &self.rigid_modes(b));
        let mut binders = Vec::new();
        super::pattern::binders(&b.pattern, &mut binders);
        if direct {
            self.recursive_bindings.extend(binders.iter().copied());
        }
        let mut holders = Vec::new();
        if direct {
            // Inside its own value, a name is not general, and it is
            // known only from what is written.
            for v in &binders {
                let h = self.s.fresh();
                self.locals.insert(*v, Scheme::mono(h.clone()));
                holders.push((*v, h));
            }
            self.own_known(b);
        }
        let expected = self.binding_expected(b);
        let saved = self.row_value_allowed;
        self.row_value_allowed = matches!(
            b.pattern.kind,
            PatternKind::Var(_) | PatternKind::Typed { .. }
        );
        let (a, k) = self.infer_k(&b.value, &expected);
        self.row_value_allowed = saved;
        if direct {
            for binder in &binders {
                self.recursive_bindings.remove(binder);
            }
        }
        self.fit(&b.pattern, &a);
        self.binding_failure(&b.pattern, &a);
        for (v, h) in holders {
            if let Some(s) = self.locals.get(&v).cloned() {
                self.sub(&s.ty, &h, b.pattern.span);
            }
        }
        self.rigid_escapes(b, outside);
        self.check_occurs(mark, b.pattern.span);
        // The value has been checked: outside, the written type
        // parameters are type variables.
        self.release_rigid(b, self.s.level);
        let k = Knowledge {
            hint: self.end_rigid(&k.hint),
            fact: self.end_rigid(&k.fact),
        };
        for v in &binders {
            if let Some(s) = self.locals.get(v).cloned() {
                let ty = self.end_rigid(&s.ty);
                self.locals.insert(*v, Scheme { ty, ..s });
            }
        }
        self.fit_known(&b.pattern, &k, false);
        if let (
            PatternKind::Var(binder),
            ExprKind::Name(to @ (ValueRef::Def(_) | ValueRef::Local(_))),
        ) = (&b.pattern.kind, &b.value.kind)
        {
            self.local_aliases.insert(binder.var, *to);
        }
        if direct {
            self.s.level -= 1;
            let level = self.s.level;
            if let PatternKind::Var(binder) = &b.pattern.kind
                && let Some(s) = self.locals.get(&binder.var).cloned()
            {
                self.keep_branches(
                    ValueRef::Local(binder.var),
                    &b.value,
                    &s.ty,
                    Some(level),
                    b.pattern.span,
                );
            }
            for v in &binders {
                if let Some(s) = self.locals.get(v).cloned() {
                    let ty = self.generalize(&s.ty, level, b.pattern.span);
                    // A generalized name has its type scheme, with the
                    // parts of the known type of its value for the
                    // variables that are not generalized.
                    let value = self
                        .kvars
                        .get(v)
                        .cloned()
                        .unwrap_or_else(Knowledge::unknown);
                    let known = self.scheme_known(&ty, level, &value);
                    self.kvars.insert(*v, known);
                    self.locals.insert(*v, Scheme { level, ty });
                }
            }
        }
        self.report_coalescing(b.pattern.span);
        // A mismatch at the binding may come from a form that is near the
        // right one: offer that form as well.
        if let Some(hint) = self.binding_hint(&b.pattern, &b.value) {
            for diagnostic in &mut self.diags[before..] {
                if diagnostic.code == code::TYPE_MISMATCH && diagnostic.span == b.pattern.span {
                    diagnostic.message.push_str(&hint);
                }
            }
        }
    }

    /// A fitted failure is decided in its own frame after holder linking.
    fn binding_failure(&mut self, pattern: &Pattern, ty: &Ty) {
        if self.function_depth > 0
            && self.group_level.is_some()
            && !super::pattern::catch_all(pattern)
        {
            let row = super::coverage::fit_pat(self.p, pattern);
            self.defer_failure(row, ty.clone(), pattern.span);
        } else if self.binding_may_fail(pattern, ty) {
            self.add_env(Ty::named(self.b.assert, Vec::new()));
        }
    }

    pub fn defer_failure(&mut self, row: super::coverage::Pat, ty: Ty, span: Span) {
        if let Some(level) = self.group_level
            && self.function_depth > 0
        {
            let env = Ty::Var(self.s.fresh_at(level));
            self.add_env(env.clone());
            self.pending_failures.push(PendingFailure {
                module: self.module,
                row,
                ty,
                env,
                span,
            });
        } else {
            let fails = self
                .useful(
                    &[vec![row.clone()]],
                    &[super::coverage::Pat::Wild(None)],
                    &[super::coverage::Col::of(ty.clone())],
                )
                .is_some();
            self.out.may_fail.insert((self.module, span), fails);
            if fails {
                self.warn_never_matches(&row, &ty, span);
                self.add_env(Ty::named(self.b.assert, Vec::new()));
            }
        }
    }

    /// A fitted pattern that no value of the known type `ty` matches can
    /// never match; it gives
    /// warning W0505. A constructor pattern is warned about once, when it is
    /// fitted (`fit`).
    fn warn_never_matches(&mut self, row: &super::coverage::Pat, ty: &Ty, span: Span) {
        let matches_some = self
            .useful(
                &[],
                std::slice::from_ref(row),
                &[super::coverage::Col::of(ty.clone())],
            )
            .is_some();
        if matches_some {
            return;
        }
        let source = self.p.module(self.module).source;
        let warned = self.diags.iter().any(|d| {
            d.code == code::PATTERN_DISJOINT
                && d.source == Some(source)
                && d.span.start < span.end.max(span.start + 1)
                && span.start < d.span.end.max(d.span.start + 1)
        });
        if !warned {
            self.warning(
                code::PATTERN_DISJOINT,
                span,
                "this pattern never matches: no value of the known type of what it is fitted to matches it",
            );
        }
    }

    pub(super) fn generalize(&mut self, t: &Ty, level: u32, span: Span) -> Ty {
        if !self.p.typed_macros.is_empty() {
            self.typed_generalized_roots.extend(
                super::typed_macro::variables(t)
                    .into_iter()
                    .filter(|v| self.s.vars[v.0 as usize].level > level),
            );
        }
        let simple = match display::simplify(&self.s, t, Some(level)) {
            Ok(simple) => simple,
            Err(()) => {
                self.report_coalescing(span);
                return t.clone();
            }
        };
        for service in self.s.hidden_handlers(&simple, level) {
            self.error(code::ENV_FORMS, span, format!(
                "the type hides the environment statement's obligation for `{}`: every instance must use the same service form",
                display::show(&self.s, &service)));
        }
        if has_both(&simple) || self.s.has_obligations(t) {
            // An argument that does not change, with different bounds as
            // an output and as an input: keep the bounds.
            return t.clone();
        }
        let mut map = HashMap::new();
        self.rebuild(&simple, level, &mut map, false)
    }

    /// A simplified type as a solver type: each variable that is
    /// generalized is a new variable with no bounds, and `Top` is a new
    /// variable.
    fn rebuild(&mut self, t: &Ty, level: u32, map: &mut HashMap<super::V, Ty>, in_h: bool) -> Ty {
        let mut go = |c: &mut Self, x: &Ty| c.rebuild(x, level, map, in_h);
        match t {
            Ty::Var(v)
                if self
                    .s
                    .vars
                    .get(v.0 as usize)
                    .is_some_and(|x| x.level <= level) =>
            {
                t.clone()
            }
            Ty::Var(v) => {
                if let Some(n) = map.get(v) {
                    return n.clone();
                }
                let n = self.s.fresh_at(level + 1);
                self.s.vars[n.0 as usize].name =
                    self.s.vars.get(v.0 as usize).and_then(|x| x.name.clone());
                self.s.vars[n.0 as usize].row = self.s.vars[v.0 as usize].row;
                map.insert(*v, Ty::Var(n));
                Ty::Var(n)
            }
            // Only the type constructors of `H` matter in `A - H`, so a part
            // of `H` with no effect stays `Top`.
            Ty::Top if in_h => Ty::Top,
            Ty::Top => Ty::Var(self.s.fresh_at(level + 1)),
            Ty::Diff(a, h) => {
                let a = go(self, a);
                let h: Vec<Ty> = h
                    .iter()
                    .map(|x| self.rebuild(x, level, map, true))
                    .collect();
                // The scheme keeps the constraint of the difference:
                // a new variable has no bounds, so it is given again.
                if let Ty::Var(v) = &a
                    && self.s.vars[v.0 as usize].level > level
                {
                    let hs: Vec<Ty> = h.iter().map(|x| self.s.no_top(x, level + 1)).collect();
                    self.s.diff_bound(&a, &hs, false);
                }
                Ty::Diff(Box::new(a), h)
            }
            Ty::Con(h, values, args) => Ty::Con(
                *h,
                values.clone(),
                args.iter().map(|a| go(self, a)).collect(),
            ),
            Ty::Union(ms) => Ty::Union(ms.iter().map(|a| go(self, a)).collect()),
            Ty::Inter(ms) => Ty::Inter(ms.iter().map(|a| go(self, a)).collect()),
            Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
                param: go(self, &f.param),
                labels: f.labels.clone(),
                ret: go(self, &f.ret),
                env: go(self, &f.env),
            })),
            Ty::Never | Ty::Both(..) => t.clone(),
        }
    }
}

/// The custom types that a type uses.
fn uses_types(t: &Ty, out: &mut Vec<TypeId>) {
    match t {
        Ty::Con(h, _, xs) => {
            if let super::Head::Named(TypeRef::Custom(id)) = h
                && !out.contains(id)
            {
                out.push(*id);
            }
            xs.iter().for_each(|x| uses_types(x, out));
        }
        Ty::Union(xs) | Ty::Inter(xs) => xs.iter().for_each(|x| uses_types(x, out)),
        Ty::Fn(f) => {
            uses_types(&f.param, out);
            [&f.ret, &f.env]
                .into_iter()
                .for_each(|x| uses_types(x, out));
        }
        Ty::Diff(a, h) => {
            uses_types(a, out);
            h.iter().for_each(|x| uses_types(x, out));
        }
        Ty::Both(a, b) => {
            uses_types(a, out);
            uses_types(b, out);
        }
        _ => {}
    }
}

fn has_both(t: &Ty) -> bool {
    match t {
        Ty::Both(..) => true,
        Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => xs.iter().any(has_both),
        Ty::Fn(f) => has_both(&f.param) || [&f.ret, &f.env].into_iter().any(has_both),
        Ty::Diff(a, _) => has_both(a),
        _ => false,
    }
}

/// The built-in types that the host can take.
fn host_builtin(b: BuiltinType) -> bool {
    matches!(
        b,
        BuiltinType::Int | BuiltinType::Float | BuiltinType::String | BuiltinType::BitArray
    )
}

/// Raise the mode in `acc` of each of `params` that `t` uses as a row:
/// where a need is written, or as an argument of a type whose parameter
/// is a row (`table`).
fn row_uses(
    t: &Type,
    row: Mode,
    params: &[TyVarId],
    acc: &mut [Mode],
    table: &dyn Fn(TypeId) -> Vec<Mode>,
) {
    match &t.kind {
        TypeKind::Var(v) if row != Mode::Value => {
            if let Some(i) = params.iter().position(|x| x == v) {
                acc[i] = acc[i].max(row);
            }
        }
        TypeKind::Named { ty, args } => {
            let modes = match ty {
                TypeRef::Custom(id) => table(*id),
                TypeRef::Builtin(BuiltinType::Continuation) => {
                    vec![Mode::Value, Mode::Value, Mode::Env]
                }
                TypeRef::Builtin(BuiltinType::Boundary) => vec![Mode::Value, Mode::Env],
                _ => vec![Mode::Value; args.len()],
            };
            for (a, mode) in args.iter().zip(modes) {
                row_uses(a, mode, params, acc, table);
            }
        }
        TypeKind::Fn {
            params: ps,
            ret,
            err: _,
            env,
        } => {
            for x in ps {
                row_uses(&x.ty, Mode::Value, params, acc, table);
            }
            row_uses(ret, Mode::Value, params, acc, table);
            if let Some(x) = env {
                row_uses(x, Mode::Env, params, acc, table);
            }
        }
        TypeKind::Tuple(ts) => {
            for x in ts {
                row_uses(x, Mode::Value, params, acc, table);
            }
        }
        TypeKind::Union(ts) | TypeKind::Inter(ts) | TypeKind::Diff(ts) => {
            for x in ts {
                row_uses(x, row, params, acc, table);
            }
        }
        _ => {}
    }
}

/// A parameter used as a need stays a row through
/// other constructors and aliases. The finite mode table grows
/// to a fixed point, independently of declaration order.
fn row_parameters(p: &Program) -> HashMap<TypeId, Vec<Mode>> {
    let mut table: HashMap<_, _> = p
        .types
        .iter()
        .enumerate()
        .map(|(i, t)| (TypeId(i as u32), vec![Mode::Value; t.params.len()]))
        .collect();
    loop {
        let mut changed = false;
        for (i, t) in p.types.iter().enumerate() {
            if t.params.is_empty() {
                continue;
            }
            let id = TypeId(i as u32);
            let mut acc = table[&id].clone();
            let params: Vec<TyVarId> = t.params.iter().map(|x| x.1).collect();
            let modes = |id: TypeId| table[&id].clone();
            match &t.body {
                TypeBody::Custom(cs) => {
                    for c in cs {
                        for f in &c.fields {
                            row_uses(&f.ty, Mode::Value, &params, &mut acc, &modes);
                        }
                    }
                }
                TypeBody::Alias(body) => row_uses(body, Mode::Value, &params, &mut acc, &modes),
            }
            if acc != table[&id] {
                table.insert(id, acc);
                changed = true;
            }
        }
        if !changed {
            return table;
        }
    }
}

/// The variance of every parameter of every custom
/// type, from the definitions, by a fixpoint over all of them.
pub(super) fn variances(p: &Program) -> HashMap<TypeId, Vec<Variance>> {
    let rows = row_parameters(p);
    let mut table: HashMap<TypeId, Vec<Variance>> = HashMap::new();
    for (i, t) in p.types.iter().enumerate() {
        table.insert(TypeId(i as u32), vec![Variance::Bi; t.params.len()]);
    }
    loop {
        let mut changed = false;
        for (i, t) in p.types.iter().enumerate() {
            let TypeBody::Custom(ctors) = &t.body else {
                continue;
            };
            let id = TypeId(i as u32);
            let mut acc = table[&id].clone();
            for c in ctors {
                for f in &c.fields {
                    walk_variance(
                        p,
                        &f.ty,
                        Variance::Co,
                        &t.params,
                        &mut acc,
                        &VarianceTables {
                            values: &table,
                            rows: &rows,
                        },
                        0,
                    );
                }
            }
            if acc != table[&id] {
                table.insert(id, acc);
                changed = true;
            }
        }
        if !changed {
            break;
        }
    }
    table
}

// Variances of whole rows use the solver's "fits in" direction. When
// a row argument is an actual service type, visit its entries as inputs.
struct VarianceTables<'a> {
    values: &'a HashMap<TypeId, Vec<Variance>>,
    rows: &'a HashMap<TypeId, Vec<Mode>>,
}

fn walk_variance(
    p: &Program,
    t: &Type,
    v: Variance,
    params: &[(String, TyVarId)],
    acc: &mut [Variance],
    tables: &VarianceTables<'_>,
    depth: u32,
) {
    let go = |t: &Type, v: Variance, acc: &mut [Variance]| {
        walk_variance(p, t, v, params, acc, tables, depth)
    };
    match &t.kind {
        TypeKind::Var(tv) => {
            if let Some(i) = params.iter().position(|x| x.1 == *tv) {
                acc[i] = acc[i].join(v);
            }
        }
        TypeKind::Named { ty, args } => {
            if let TypeRef::Custom(id) = ty
                && let TypeBody::Alias(body) = &p.ty(*id).body
            {
                if depth < 64 {
                    let def = p.ty(*id);
                    let map: HashMap<TyVarId, &Type> =
                        def.params.iter().map(|x| x.1).zip(args).collect();
                    let expanded = subst(body, &map);
                    walk_variance(p, &expanded, v, params, acc, tables, depth + 1);
                }
                return;
            }
            let vs = match ty {
                TypeRef::Custom(id) => tables.values[id].clone(),
                TypeRef::Builtin(b) => builtin_constraint_variance(*b).to_vec(),
            };
            let rows = match ty {
                TypeRef::Custom(id) => tables.rows[id].clone(),
                TypeRef::Builtin(BuiltinType::Continuation) => {
                    vec![Mode::Value, Mode::Value, Mode::Env]
                }
                TypeRef::Builtin(BuiltinType::Boundary) => vec![Mode::Value, Mode::Env],
                _ => vec![Mode::Value; args.len()],
            };
            for ((a, w), row) in args.iter().zip(vs).zip(rows) {
                let pv = match w {
                    Variance::Bi => continue,
                    Variance::Co => v,
                    Variance::Contra => v.flip(),
                    Variance::Inv => Variance::Inv,
                };
                if row == Mode::Env {
                    walk_env_variance(p, a, pv, params, acc, tables, depth);
                } else {
                    go(a, pv, acc);
                }
            }
        }
        TypeKind::Tuple(ts) | TypeKind::Union(ts) | TypeKind::Inter(ts) => {
            ts.iter().for_each(|a| go(a, v, acc))
        }
        TypeKind::Record { fields } => {
            for (_, field) in fields {
                go(field, v, acc);
            }
        }
        TypeKind::Diff(ts) => {
            go(&ts[0], v, acc);
            ts[1..].iter().for_each(|a| go(a, Variance::Inv, acc));
        }
        TypeKind::Fn {
            params: ps,
            ret,
            err: _,
            env,
        } => {
            ps.iter().for_each(|x| go(&x.ty, v.flip(), acc));
            go(ret, v, acc);
            env.iter()
                .for_each(|x| walk_env_variance(p, x, v, params, acc, tables, depth));
        }
        TypeKind::Lit(_) | TypeKind::Of { .. } | TypeKind::Hole | TypeKind::Error => {}
    }
}

/// The variance of the parameters in an environment of a function type at
/// variance `v`: a row variable goes with `v`, and the arguments of a member
/// `C(…)` go the other way round from values (a need is met by a
/// form that is a subtype of it).
fn walk_env_variance(
    p: &Program,
    t: &Type,
    v: Variance,
    params: &[(String, TyVarId)],
    acc: &mut [Variance],
    tables: &VarianceTables<'_>,
    depth: u32,
) {
    match &t.kind {
        TypeKind::Union(ts) | TypeKind::Inter(ts) => ts
            .iter()
            .for_each(|a| walk_env_variance(p, a, v, params, acc, tables, depth)),
        TypeKind::Diff(ts) => {
            walk_env_variance(p, &ts[0], v, params, acc, tables, depth);
            ts[1..]
                .iter()
                .for_each(|a| walk_variance(p, a, Variance::Inv, params, acc, tables, depth));
        }
        TypeKind::Named { .. } => walk_variance(p, t, v.flip(), params, acc, tables, depth),
        _ => walk_variance(p, t, v, params, acc, tables, depth),
    }
}

/// Whether working out an expression can do nothing but make its value: it
/// has no call, no `case`, no block, and no operation that may stop.
/// Such an expression is a mistake as a statement that is not the last, as
/// in `assert 1 + 1 == 3`, which is the two statements `assert` and
/// `1 + 1 == 3`.
fn has_no_effect(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::String(_)
        | ExprKind::Name(_)
        | ExprKind::Fn(_) => true,
        ExprKind::Multi(groups) => groups.iter().all(|g| has_no_effect(&g.value)),
        ExprKind::Tuple(items) => items.iter().all(has_no_effect),
        ExprKind::Record { base, fields } => {
            base.as_deref().is_none_or(has_no_effect)
                && fields.iter().all(|(_, value)| has_no_effect(value))
        }
        ExprKind::List { items, rest } => {
            items.iter().all(has_no_effect) && rest.as_deref().is_none_or(has_no_effect)
        }
        ExprKind::Field { target, .. } | ExprKind::TupleIndex { target, .. } => {
            has_no_effect(target)
        }
        ExprKind::Unary { op, expr } => *op == UnOp::Neg && has_no_effect(expr),
        ExprKind::Binary { op, lhs, rhs } => {
            !matches!(
                op,
                BinOp::Pipe | BinOp::AddFloat | BinOp::SubFloat | BinOp::MulFloat | BinOp::DivFloat
            ) && has_no_effect(lhs)
                && has_no_effect(rhs)
        }
        ExprKind::Call { callee, args } => {
            matches!(callee.kind, ExprKind::Name(ValueRef::Ctor(_)))
                && args.iter().all(|a| has_no_effect(&a.value))
        }
        ExprKind::BitArray(_)
        | ExprKind::Block(_)
        | ExprKind::Case { .. }
        | ExprKind::RecordUpdate { .. }
        | ExprKind::Error => false,
    }
}

/// Unknown solver handles deliberately remain Value. This first export uses
/// only closed scalar terms; it does not turn a consumer's expected type into
/// a fact about an expression, or guess at unions containing unknown members.
fn numeric_fact(ty: &Ty) -> Option<super::NumericFact> {
    use super::NumericFact;
    match ty {
        Ty::Con(Head::Named(TypeRef::Builtin(BuiltinType::Float)), _, args) if args.is_empty() => {
            Some(NumericFact::FiniteF64)
        }
        Ty::Con(Head::Named(TypeRef::Builtin(BuiltinType::Int)), values, args)
            if args.is_empty() && values.is_finite() =>
        {
            let mut bounds: Option<(i32, i32)> = None;
            for item in values.items() {
                let value: i32 = item.parse().ok()?;
                if !(-(1 << 30)..(1 << 30)).contains(&value) {
                    return None;
                }
                bounds = Some(bounds.map_or((value, value), |(min, max)| {
                    (min.min(value), max.max(value))
                }));
            }
            bounds.map(|(min, max)| NumericFact::SmallInt { min, max })
        }
        _ => None,
    }
}

/// The rigid types in `t`.
fn rigid_heads(t: &Ty, out: &mut Vec<super::V>) {
    match t {
        Ty::Con(Head::Rigid(id), _, _) => {
            if !out.contains(id) {
                out.push(*id);
            }
        }
        Ty::Con(_, _, xs) | Ty::Union(xs) | Ty::Inter(xs) => {
            xs.iter().for_each(|x| rigid_heads(x, out))
        }
        Ty::Fn(f) => [&f.param, &f.ret, &f.env]
            .into_iter()
            .for_each(|x| rigid_heads(x, out)),
        Ty::Diff(a, hs) => {
            rigid_heads(a, out);
            hs.iter().for_each(|h| rigid_heads(h, out));
        }
        Ty::Both(a, b) => {
            rigid_heads(a, out);
            rigid_heads(b, out);
        }
        Ty::Var(_) | Ty::Never | Ty::Top => {}
    }
}

/// `t` with each rigid type of `map` replaced by its type.
fn replace_rigid(t: &Ty, map: &HashMap<super::V, Ty>) -> Ty {
    let go = |x: &Ty| replace_rigid(x, map);
    match t {
        Ty::Con(Head::Rigid(r), _, _) => map.get(r).cloned().unwrap_or_else(|| t.clone()),
        Ty::Con(h, values, xs) => Ty::Con(*h, values.clone(), xs.iter().map(go).collect()),
        Ty::Union(xs) => Ty::Union(xs.iter().map(go).collect()),
        Ty::Inter(xs) => Ty::Inter(xs.iter().map(go).collect()),
        Ty::Fn(f) => Ty::Fn(Box::new(FnTy {
            param: go(&f.param),
            labels: f.labels.clone(),
            ret: go(&f.ret),
            env: go(&f.env),
        })),
        Ty::Diff(a, hs) => Ty::Diff(Box::new(go(a)), hs.iter().map(go).collect()),
        Ty::Both(a, b) => Ty::Both(Box::new(go(a)), Box::new(go(b))),
        Ty::Var(_) | Ty::Never | Ty::Top => t.clone(),
    }
}
