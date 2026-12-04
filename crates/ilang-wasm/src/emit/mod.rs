//! From the intermediate form to a Wasm module: WAT text with the runtime
//! of `runtime/mod.rs`, assembled to a binary, with the `ilang.abi` custom
//! section.

use crate::ir::*;
use crate::runtime;
use num_bigint::{BigInt, Sign};
use std::collections::{BTreeSet, HashMap};
use std::fmt::Write as _;

mod control;
mod host;
pub(crate) mod numeric;
mod wasi;
mod workers;

/// Support functions of the generated code, for tests in patterns.
const SUPPORT: &str = r#"
(func $is_data (param $v eqref) (param $set i32) (param $n i32) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 4))
    (then (i32.and
      (i32.eq (struct.get $obj 1 (ref.cast (ref $obj) (local.get $v))) (local.get $set))
      (i32.eq (array.len (ref.as_non_null (struct.get $obj 5 (ref.cast (ref $obj) (local.get $v)))))
        (local.get $n))))
    (else (i32.const 0))))
(func $is_ctor (param $v eqref) (param $c i32) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 5))
    (then (i32.eq (struct.get $obj 1 (ref.cast (ref $obj) (local.get $v))) (local.get $c)))
    (else (i32.const 0))))
(func $is_type (param $v eqref) (param $t i64) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 5))
    (then (i64.eq (struct.get $obj 2 (ref.cast (ref $obj) (local.get $v))) (local.get $t)))
    (else (i32.const 0))))
(func $is_bool (param $v eqref) (param $b i32) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 1))
    (then (i32.eq (struct.get $obj 1 (ref.cast (ref $obj) (local.get $v))) (local.get $b)))
    (else (i32.const 0))))
(func $is_int (param $v eqref) (param $n eqref) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 8))
    (then (i32.eqz (call $int_compare (local.get $v) (local.get $n))))
    (else (i32.const 0))))
(func $is_float (param $v eqref) (param $x f64) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 2))
    (then (f64.eq (struct.get $obj 3 (ref.cast (ref $obj) (local.get $v))) (local.get $x)))
    (else (i32.const 0))))
(func $is_string (param $v eqref) (param $s eqref) (result i32)
  (if (result i32) (i32.eq (call $value_tag (local.get $v)) (i32.const 3))
    (then (i32.eqz (call $string_compare (local.get $v) (local.get $s))))
    (else (i32.const 0))))
(func $is_tuple (param $v eqref) (param $n i32) (result i32)
  (call $is_data (local.get $v) (i32.const 0) (local.get $n)))
"#;

/// The `fail` of the `Assert` and the `raise` of the `Fail` of entry points,
/// after the host part.
const ENTRY: &str = r#"
;; The `raise` of the platform's `Fail` (§9.3): the error goes to the
;; entry point, which stops, or to the host of a host export.
(func $entry_fail_raise (type $fn1) (param $clo (ref null $obj)) (param $env (ref null $env)) (param $error eqref) (result eqref)
  (throw $error (local.get $error)))

;; The raise of the `Fail` of `env` (slot 1, `FAIL_SERVICE`): the glue for
;; the errors of host functions.
(func $fail_env (param $error eqref) (param $env (ref null $env)) (result eqref)
  (drop (call $call1 (call $field (call $service_force
    (array.get $env (ref.as_non_null (local.get $env)) (i32.const 1)) (local.get $env))
    (i32.const 0)) (local.get $error) (local.get $env)))
  (unreachable))

;; The `fail` of the `Assert` of an entry point (§9.6, §11.7).
(func $entry_assert_fail (type $fn1) (param $clo (ref null $obj)) (param $env (ref null $env)) (param $failure eqref) (result eqref)
  (call $stop_assertion (call $field (local.get $failure) (i32.const 0)))
  (unreachable))
"#;

/// The runtime functions whose references are taken.
const DECLARED: &[&str] = &[
    "$entry_assert_fail",
    "$entry_fail_raise",
    "$ensure_reenter",
    "$final_reenter",
    "$boundary_reenter",
    "$light_reenter",
    "$cancel_reenter",
    "$control_unpend",
    "$adapter_pin_call",
    "$adapter_pin_reenter",
    "$request_handoff",
    "$wait_requests_reenter",
];

/// The WAT text of the whole module.
pub fn wat(p: &Program) -> String {
    wat_inner(p, false)
}

/// WAT for an isolated compiler macro run, including logical accounting.
pub fn wat_metered(p: &Program) -> (String, crate::budget::StaticCharge) {
    let raw = crate::runtime::portable_macro_hash(&wat_inner(p, true));
    let cost = crate::budget::static_charge(&raw);
    (crate::budget::instrument(&raw), cost)
}

fn wat_inner(p: &Program, metered: bool) -> String {
    let mut e = Emitter {
        p,
        metered,
        numeric_enabled: false,
        numeric_plan: numeric::Plan::default(),
        worker: None,
        self_loop: None,
        pending: Vec::new(),
        deferring: false,
        carry: false,
        joins: HashMap::new(),
        split: Default::default(),
        mismatch: Default::default(),
        dead: false,
        arities: BTreeSet::new(),
        ctors: BTreeSet::new(),
        strings: HashMap::new(),
        data: String::new(),
        out: String::new(),
        dispatch: BTreeSet::new(),
        call_locals: BTreeSet::new(),
        blocks: 0,
        lights: 0,
        lazy_calls: BTreeSet::new(),
    };
    e.arities.insert(0);
    e.arities.insert(1);
    let mut async_funcs = Vec::new();
    for (i, f) in p.funcs.iter().enumerate() {
        let at = e.out.len();
        e.func(FuncId(i as u32), f);
        if e.out[at..].contains("(call $req_start") {
            async_funcs.push(i);
        }
    }
    for i in 0..p.points.len() {
        e.point(i as PointId);
    }
    for i in 0..p.joins.len() {
        e.join(i as JoinId);
    }
    if let Some(start) = &p.start {
        e.code("$start", start, None);
    }
    e.start();
    e.exports();
    e.resume_exports();
    e.out.push_str(&eq_plans_text(p));
    // The worker operations bring the multicore codec and transport imports.
    let uses_workers = e.out.contains("(call $worker_");
    // `$call0` and `$call1` of the runtime dispatch too.
    e.dispatch.extend([0, 1]);
    let dispatchers: String = e.dispatch.iter().map(|&n| dispatcher(n)).collect();
    e.out.push_str(&dispatchers);
    let mut m = String::from("(module\n");
    for decision in &p.numeric_log {
        let _ = writeln!(m, ";; numeric: {}", decision.replace('\n', " "));
    }
    // A host reference can come into the program only through an import or
    // an export whose types have one.
    let references = p
        .imports
        .iter()
        .map(|x| &x.abi)
        .chain(p.exports.iter().filter_map(|e| e.abi.as_ref()))
        .any(|abi| {
            abi.params
                .iter()
                .chain(&abi.errors)
                .chain([&abi.result])
                .any(|t| matches!(t, AbiType::Externref(_)))
        });
    m.push_str(&runtime::types_for_host_references(references));
    m.push_str("(type $env (array (mut eqref)))\n");
    m.push_str(control::TYPES);
    m.push_str(host::TYPES);
    for n in &e.arities {
        let params = " eqref".repeat(*n as usize);
        let _ = writeln!(
            m,
            "(type $fn{n} (func (param (ref null $obj) (ref null $env){params}) (result eqref)))\n\
             (type $clo{n} (sub final $clo (struct (field (mut i32)) (field i32) (field i64) (field f64) \
             (field (ref null $bytes)) (field (ref null $values)) (field (ref null $limbs)) \
             (field (ref null $call)) (field (mut i64)) (field (ref $fn{n})))))"
        );
    }
    let wasi = p.target == Target::Wasi;
    if wasi {
        m.push_str(runtime::WASI_HOST);
        if references {
            m.push_str(runtime::WASI_REFERENCE_ID_IMPORT);
        }
    } else {
        m.push_str(runtime::HOST);
        if uses_workers {
            m.push_str(workers::IMPORTS);
        }
    }
    if p.imports.iter().any(|x| x.kind == ImportKind::AsyncService) {
        m.push_str("(import \"ilang:host/v1\" \"cancel\" (func $host_cancel (param i32)))\n");
    }
    // Imports must precede definitions to keep Wasm function indexes stable.
    for (i, x) in p.imports.iter().enumerate() {
        if matches!(x.kind, ImportKind::WasiStdout | ImportKind::WasiAdapter) {
            continue;
        }
        let mut params: Vec<&str> = x
            .abi
            .params
            .iter()
            .flat_map(|t| abi_in(*t).0.iter().copied())
            .collect();
        if x.kind == ImportKind::AsyncService {
            params.insert(0, "i32");
        }
        let results = if x.kind == ImportKind::AsyncService {
            String::new()
        } else {
            result_list(&import_results(&x.abi))
        };
        let _ = writeln!(
            m,
            "(import \"{}\" \"{}\" (func $imp{i}{}{results}))",
            wat_string(&x.module),
            wat_string(&x.name),
            if params.is_empty() {
                String::new()
            } else {
                format!(" (param {})", params.join(" "))
            }
        );
    }
    if wasi {
        m.push_str(&wasi::imports(p));
        m.push_str(&runtime::WASI_RUNTIME.replace(
            "(call $wasi_proc_exit",
            &format!("{} (call $wasi_proc_exit", wasi::teardown(p)),
        ));
        m.push_str(&wasi::runtime(p));
        if !references {
            m.push_str(runtime::WASI_REFERENCE_ID);
        }
        for (i, x) in p.imports.iter().enumerate() {
            if x.kind == ImportKind::WasiStdout {
                let _ = writeln!(
                    m,
                    "(func $imp{i} (param i32 i32) (call $wasi_line (i32.const 1) (local.get 0) (local.get 1)))"
                );
            }
        }
        if let Some(entry) = &p.entry {
            let _ = writeln!(
                m,
                "(func (export \"_start\") (call $ilang_start) {} (call $entry_{}) {})",
                wasi::start(p),
                export_id(entry),
                wasi::teardown(p)
            );
        }
    }
    if !p.imports.iter().any(|x| x.kind == ImportKind::AsyncService) {
        m.push_str("(func $host_cancel (param i32) unreachable)\n");
    }
    m.push_str(runtime::wat_for_expansion_sites(
        references,
        p.site_notes.iter().any(Option::is_some),
    ));
    m.push_str(SUPPORT);
    m.push_str(control::EFFECTS);
    for &n in &e.lazy_calls {
        m.push_str(&control::lazy_call(n, &ShapeId::from(n).to_string()));
    }
    m.push_str(&host::effects());
    m.push_str(ENTRY);
    if uses_workers {
        if wasi {
            m.push_str(workers::WASI_STUBS);
        }
        m.push_str(workers::WAT);
        m.push_str(&workers::closures(&e.arities, p.funcs.len(), &async_funcs));
    } else {
        // Without workers no other instance mirrors a group.
        m.push_str("(func $mc_group_closed (param eqref) (param i32))\n");
    }
    m.push_str(&e.data);
    for (ctor, ty) in &e.ctors {
        let _ = writeln!(
            m,
            "(global $k{ctor}_{ty} eqref (struct.new $obj (i32.const 5) (i32.const {ctor}) \
             (i64.const {ty}) (f64.const 0) (ref.null $bytes) (ref.null $values) (ref.null $limbs) \
             (ref.null $call)))"
        );
    }
    for g in 0..p.globals {
        let _ = writeln!(m, "(global $g{g} (mut eqref) (ref.null eq))");
    }
    // The Wasm values of the parameters and results of each import.
    for (i, x) in p.imports.iter().enumerate() {
        let params = x
            .abi
            .params
            .iter()
            .flat_map(|t| abi_in(*t).0.iter().copied());
        for (j, t) in params.enumerate() {
            let _ = writeln!(m, "(global $hp{i}_{j} (mut {t}) {})", zero(t));
        }
        for (j, t) in import_results(&x.abi).into_iter().enumerate() {
            let _ = writeln!(m, "(global $hr{i}_{j} (mut {t}) {})", zero(t));
        }
    }
    for &f in &p.constants {
        let n = p.funcs[f.0 as usize].arity();
        // The function that makes a lazily provided value keeps the code
        // of its fields in its captures, which it does not read
        // (`$lazy_call{n}`).
        let captures = match p.lazy_fields.get(&f) {
            Some(fields) => {
                let parts: String = fields
                    .iter()
                    .map(|field| match field {
                        Some(g) => format!(
                            " {}",
                            closure(
                                p.funcs[g.0 as usize].arity(),
                                p.func_shape(*g),
                                *g,
                                "(ref.null $values)",
                                false
                            )
                        ),
                        None => " (ref.null eq)".to_string(),
                    })
                    .collect();
                format!("(array.new_fixed $values {}{parts})", fields.len())
            }
            None => "(ref.null $values)".to_string(),
        };
        let _ = writeln!(
            m,
            "(global $c{} (ref $clo{n}) {})",
            f.0,
            closure_with_id(n, p.func_shape(f), f, &captures, false, constant_id(f))
        );
    }
    m.push_str(&e.out);
    // The runtime calls these library functions written in i. An
    // intermediate program made without lowering has no library.
    if p.runtime_calls.is_empty() {
        m.push_str(runtime::LIBRARY_ABSENT);
    }
    for (wat, f) in &p.runtime_calls {
        let arity = p.funcs[f.0 as usize].arity();
        let params: String = (0..arity)
            .map(|i| format!(" (param $p{i} eqref)"))
            .collect();
        let args: String = (0..arity).map(|i| format!(" (local.get $p{i})")).collect();
        let _ = writeln!(
            m,
            "(func {wat}{params} (result eqref) \
             (call $f{} (global.get $c{}) (ref.null $env){args}))",
            f.0, f.0
        );
    }
    let mut declared: Vec<String> = (0..p.funcs.len()).map(|i| format!("$f{i}")).collect();
    declared.extend((0..p.points.len()).map(|i| format!("$r{i}")));
    declared.extend(DECLARED.iter().map(|d| d.to_string()));
    let _ = writeln!(m, "(elem declare func {})", declared.join(" "));
    m.push_str(")\n");
    m
}

/// A closure of the function `f`: field 2 is the id of its shape,
/// which is its arity when it has no labels.
fn closure(arity: u32, shape: ShapeId, f: FuncId, captures: &str, patched: bool) -> String {
    closure_with_id(arity, shape, f, captures, patched, 0)
}

/// The identity of the constant function value of `f` (`$c{f}`). Every
/// instance of a module makes its constants with the same id, so a copy of
/// one decoded on another worker is the same function as that worker's own
/// constant (multicore D6). `hostcall.call` relies on this: it tells an
/// import field from a fake by comparing it with the field's constant.
/// Ids made at run time are `prefix | counter` with a worker prefix in the
/// top byte, or a small counter with prefix 0, so bit 55 with a zero top
/// byte is never one of them.
fn constant_id(f: FuncId) -> i64 {
    (1i64 << 55) | (i64::from(f.0) + 1)
}

fn closure_with_id(
    arity: u32,
    shape: ShapeId,
    f: FuncId,
    captures: &str,
    patched: bool,
    id: i64,
) -> String {
    let flags = u32::from(patched);
    format!(
        "(struct.new $clo{arity} (i32.const 7) (i32.const {flags}) (i64.const {shape}) (f64.const {}) \
         (ref.null $bytes) {captures} (ref.null $limbs) (ref.null $call) (i64.const {id}) (ref.func $f{}))",
        f.0 + 3,
        f.0
    )
}

/// `$dispatch{n}`: calls the function value `f` with argument data of the
/// shape `shape` and `n` keys. A `$clo{n}` is called;
/// a `$multi` is scanned for the group of the shape, whose closure is
/// called. Every call is a `return_call_ref`, so the dispatcher leaves no
/// frame: a tail call through it stays a tail call, and a capture never
/// sees it. A value of another shape stops, as a closure of another arity
/// always did.
fn dispatcher(n: u32) -> String {
    let params: String = (0..n).map(|i| format!(" (param $a{i} eqref)")).collect();
    let args: String = (0..n).map(|i| format!(" (local.get $a{i})")).collect();
    format!(
        "(func $dispatch{n} (param $f eqref) (param $shape i64) (param $env (ref null $env)){params} (result eqref)\n\
         (local $c (ref null $clo{n})) (local $m (ref $multi)) (local $shapes (ref $shapes)) (local $i i32)\n\
         (drop (block $multi (result eqref)\n\
           (local.set $c (br_on_cast_fail $multi eqref (ref $clo{n}) (local.get $f)))\n\
           (return_call_ref $fn{n} (local.get $c) (local.get $env){args} (struct.get $clo{n} 9 (local.get $c)))))\n\
         (local.set $m (ref.cast (ref $multi) (local.get $f)))\n\
         (local.set $shapes (struct.get $multi 9 (local.get $m)))\n\
         (loop $scan\n\
           (if (i32.ge_u (local.get $i) (array.len (local.get $shapes))) (then unreachable))\n\
           (if (i64.eq (array.get $shapes (local.get $shapes) (local.get $i)) (local.get $shape))\n\
             (then\n\
               (local.set $c (ref.cast (ref $clo{n}) (array.get $values\n\
                 (ref.as_non_null (struct.get $multi 5 (local.get $m))) (local.get $i))))\n\
               (return_call_ref $fn{n} (local.get $c) (local.get $env){args} (struct.get $clo{n} 9 (local.get $c)))))\n\
           (local.set $i (i32.add (local.get $i) (i32.const 1)))\n\
           (br $scan))\n\
         (unreachable))\n"
    )
}

/// The functions of the specialized structural comparison plans. Each is a
/// closed type: scalars compare directly, lists walk their cells and tuples
/// their parts, and anything else never gets a plan.
fn eq_plans_text(p: &Program) -> String {
    let mut out = String::new();
    for (i, plan) in p.eq_plans.iter().enumerate() {
        let _ = writeln!(
            out,
            "(func $eq_plan_{i} (param $a eqref) (param $b eqref) (result i32)
  (if (ref.eq (local.get $a) (local.get $b)) (then (return (i32.const 1))))"
        );
        match plan {
            EqPlan::Int => {
                out.push_str("\n  (i32.eqz (call $int_compare (local.get $a) (local.get $b))))\n")
            }
            EqPlan::Float => out.push_str(
                "\n  (f64.eq (call $float_get (local.get $a)) (call $float_get (local.get $b))))\n",
            ),
            EqPlan::String => out
                .push_str("\n  (i32.eqz (call $string_compare (local.get $a) (local.get $b))))\n"),
            EqPlan::List(child) => {
                let _ = writeln!(
                    out,
                    "\n  (loop $each\n    (if (call $list_is_empty (local.get $a)) (then (return (call $list_is_empty (local.get $b)))))\n    (if (call $list_is_empty (local.get $b)) (then (return (i32.const 0))))\n    (if (i32.eqz (call $eq_plan_{child} (call $list_head (local.get $a)) (call $list_head (local.get $b)))) (then (return (i32.const 0))))\n    (local.set $a (call $list_tail (local.get $a)))\n    (local.set $b (call $list_tail (local.get $b)))\n    (br $each))\n  (i32.const 1))\n"
                );
            }
            EqPlan::Tuple(parts) => {
                for (n, child) in parts.iter().enumerate() {
                    let _ = writeln!(
                        out,
                        "  (if (i32.eqz (call $eq_plan_{child} (call $field (local.get $a) (i32.const {n})) (call $field (local.get $b) (i32.const {n})))) (then (return (i32.const 0))))"
                    );
                }
                out.push_str("  (i32.const 1))\n");
            }
        }
    }
    out
}

struct Emitter<'p> {
    p: &'p Program,
    metered: bool,
    numeric_enabled: bool,
    numeric_plan: numeric::Plan,
    worker: Option<crate::numeric::Worker>,
    /// The function whose self tail calls branch back to its loop, and the
    /// non-parameter locals that the back edge resets to their entry values.
    self_loop: Option<(FuncId, Vec<(String, String)>)>,
    /// Site stores not written yet, by frame: index 0 is the slot `sp - 1`.
    /// A store waits until something could read the shadow stack; a failed
    /// Float check writes them in its own cold branch. Traces stay the
    /// same because every reader sees every store.
    pending: Vec<Option<Site>>,
    /// Set while a `Let` is emitted whose site store is decided afterwards.
    deferring: bool,
    /// Whether waiting stores may cross block labels (see `stmts`), the
    /// waiting stores on the branches to each open label, the labels that
    /// are written joins, the labels found to need it in this pass, and
    /// whether the code here cannot be reached.
    carry: bool,
    joins: HashMap<u32, Option<Vec<Option<Site>>>>,
    split: std::collections::HashSet<u32>,
    mismatch: std::collections::HashSet<u32>,
    dead: bool,
    arities: BTreeSet<u32>,
    /// The constructors without fields that are used, as (constructor id,
    /// type id).
    ctors: BTreeSet<(u32, u32)>,
    strings: HashMap<Vec<u8>, usize>,
    data: String,
    out: String,
    /// The arities of the dispatchers that are used (`dispatcher`).
    dispatch: BTreeSet<u32>,
    /// The arities of the closure calls of the function being written: it
    /// declares a local `$cc{n}` for each.
    call_locals: BTreeSet<u32>,
    /// A counter for the labels of the blocks of closure calls.
    blocks: u32,
    /// The number of light boundaries emitted, for their labels.
    lights: u32,
    /// The arities of the `Callee::Lazy` calls, each with its
    /// `$lazy_call{n}`.
    lazy_calls: BTreeSet<u32>,
}

impl<'p> Emitter<'p> {
    fn func(&mut self, id: FuncId, f: &FuncKind) {
        let name = format!("$f{}", id.0);
        match f {
            FuncKind::Code(func) => self.code(&name, func, Some(id)),
            // A constructor or a library function used as a value has a
            // frame too, so that it takes the tail site of a tail call.
            FuncKind::Ctor { body, arity } => {
                let locals = vec![LocalType::Value; *arity as usize + 1];
                self.header(&name, *arity, &locals);
                if self.metered {
                    let _ = writeln!(self.out, "(call $macro_enter (i32.const {}))", arity + 1);
                }
                let value = match *body {
                    CtorBody::Bool(true) => "(global.get $value_true)".to_string(),
                    CtorBody::Bool(false) => "(global.get $value_false)".to_string(),
                    CtorBody::Nil => "(ref.null eq)".to_string(),
                    // A constructor without fields is one shared value.
                    CtorBody::Record { ctor, ty } if *arity == 0 => {
                        self.ctors.insert((ctor, ty));
                        format!("(global.get $k{ctor}_{ty})")
                    }
                    CtorBody::Record { ctor, ty } => {
                        let fields: String =
                            (0..*arity).map(|i| format!(" (local.get $l{i})")).collect();
                        format!(
                            "(call $record (i32.const {ctor}) (i64.const {ty}) (array.new_fixed $values {arity}{fields}))"
                        )
                    }
                };
                let _ = writeln!(
                    self.out,
                    "{}\
                     (local.set $l{arity} {value})\n\
                     {} (local.get $l{arity}))",
                    self.enter_call(),
                    self.leave()
                );
            }
            FuncKind::Runtime { op, arity } => {
                let locals = vec![LocalType::Value; *arity as usize + 1];
                self.header(&name, *arity, &locals);
                if self.metered {
                    let _ = writeln!(self.out, "(call $macro_enter (i32.const {}))", arity + 1);
                }
                let args: Vec<String> = (0..*arity).map(|i| format!("(local.get $l{i})")).collect();
                let body = self.op(*op, &args, "(local.get $env)");
                let _ = writeln!(
                    self.out,
                    "{}(local.set $l{arity} {body})\n\
                     {} (local.get $l{arity}))",
                    self.enter_call(),
                    self.leave()
                );
            }
        }
    }

    fn header(&mut self, name: &str, arity: u32, locals: &[LocalType]) {
        self.arities.insert(arity);
        if self.worker.is_some() {
            let _ = write!(
                self.out,
                "(func {name} (param $clo (ref null $obj)) (param $env (ref null $env))"
            );
        } else {
            let _ = write!(
                self.out,
                "(func {name} (type $fn{arity}) (param $clo (ref null $obj)) (param $env (ref null $env))"
            );
        }
        for i in 0..arity {
            if self.worker.as_ref().is_some_and(|w| w.floats[i as usize]) {
                let _ = write!(self.out, " (param $numeric_f{i} f64)");
            } else if self.worker.as_ref().is_some_and(|w| w.ints[i as usize]) {
                let _ = write!(self.out, " (param $numeric_i{i} i64)");
            } else {
                let _ = write!(self.out, " (param $l{i} eqref)");
            }
        }
        self.out
            .push_str(if self.worker.as_ref().is_some_and(|w| w.float_result) {
                " (result f64)\n"
            } else {
                " (result eqref)\n"
            });
        if let Some(worker) = &self.worker {
            for (i, scalar) in worker
                .floats
                .iter()
                .zip(&worker.ints)
                .map(|(f, i)| *f || *i)
                .enumerate()
            {
                if scalar {
                    let _ = writeln!(self.out, " (local $l{i} eqref)");
                }
            }
        }
        for (i, t) in locals.iter().enumerate().skip(arity as usize) {
            let _ = write!(self.out, " (local $l{i} {})", local_type(*t));
        }
        self.out.push('\n');
    }

    fn code(&mut self, name: &str, f: &Func, id: Option<FuncId>) {
        let begin = self.out.len();
        self.call_locals.clear();
        let _ = writeln!(self.out, ";; {}", f.name.replace('\n', " "));
        let start = self.out.len();
        self.worker = id.and_then(|id| self.p.workers.get(&id)).cloned();
        self.header(name, f.arity, &f.locals);
        self.numeric_plan = if self.p.numeric == crate::Numeric::Scalars && !self.metered {
            numeric::Plan::for_func(
                f,
                id.and_then(|id| self.p.numeric_locals.get(&id)),
                self.worker.as_ref(),
            )
        } else {
            numeric::Plan::default()
        };
        let mut declarations = self.numeric_plan.declarations();
        if let Some(worker) = &self.worker {
            for (i, float) in worker.floats.iter().enumerate() {
                if *float {
                    declarations =
                        declarations.replace(&format!(" (local $numeric_f{i} f64)\n"), "");
                }
            }
        }
        if let Some(worker) = &self.worker {
            for (i, int) in worker.ints.iter().enumerate() {
                if *int {
                    declarations =
                        declarations.replace(&format!(" (local $numeric_i{i} i64)\n"), "");
                }
            }
        }
        self.out.push_str(&declarations);
        self.numeric_enabled =
            self.p.numeric != crate::Numeric::Reference && numeric::has_float(&f.body);
        if self.numeric_enabled {
            self.out.push_str(
                " (local $numeric_a f64) (local $numeric_b f64) (local $numeric_result f64)\n",
            );
        }
        if f.frame {
            // `$slot` keeps the slot of the frame for the frame records of
            // its points.
            self.out.push_str(" (local $slot i32)\n");
        }
        let mark = self.out.len();
        if f.frame {
            if self.metered {
                let _ = writeln!(
                    self.out,
                    "(call $macro_enter (i32.const {}))",
                    f.budget_frame
                );
            }
            self.out.push_str(self.enter_call());
        }
        // A self tail call of a function with a frame becomes a branch back
        // to the start of its body: the frame stays, and the back edge does
        // what leaving with a tail site and entering again would do to it.
        let looped = id.filter(|&id| f.frame && self.fast_frames() && self_tail_loop(id, &f.body));
        if let Some(id) = looped {
            let resets = local_resets(&self.out[start..]);
            self.self_loop = Some((id, resets));
            self.out.push_str("(loop $self_loop\n");
        }
        let mut parameters = self.numeric_plan.parameters(f.arity);
        if let Some(worker) = &self.worker {
            for (i, float) in worker.floats.iter().enumerate() {
                if *float {
                    parameters = parameters.replace(
                        &format!(
                            "(local.set $numeric_f{i} {})\n",
                            numeric::unbox_float(&format!("(local.get $l{i})"))
                        ),
                        "",
                    );
                }
            }
        }
        self.out.push_str(&parameters);
        let mut body = String::new();
        self.stmts(&mut body, &f.body, f.frame);
        self.out.push_str(&body);
        if self.self_loop.take().is_some() {
            self.out.push_str(")\n");
        }
        self.out.push_str("(unreachable))\n");
        self.declare_call_locals(begin, mark);
        self.numeric_enabled = false;
        self.worker = None;
        self.numeric_plan = numeric::Plan::default();
    }

    /// Declares the locals `$cc{n}` of the closure calls of the function
    /// written from `begin` on, at `mark`, after its other declarations.
    fn declare_call_locals(&mut self, begin: usize, mark: usize) {
        if self.call_locals.is_empty() {
            return;
        }
        let mut text = self.out.split_off(begin);
        let locals: String = self
            .call_locals
            .iter()
            .map(|n| format!(" (local $cc{n} (ref null $clo{n}))"))
            .collect();
        text.insert_str(mark - begin, &format!("{locals}\n"));
        self.out.push_str(&text);
        self.call_locals.clear();
    }

    /// Statements with deferred site stores. A block label is a join: the
    /// stores still waiting on every path into it must be the same, or they
    /// are written before each branch to it and at its end. Which labels need
    /// that is found by emitting again until no new one turns up (the set only
    /// grows). Bodies with points keep every label a written join.
    fn stmts(&mut self, out: &mut String, stmts: &[Stmt], frame: bool) {
        let saved = (
            std::mem::take(&mut self.pending),
            std::mem::take(&mut self.joins),
            std::mem::take(&mut self.split),
            std::mem::take(&mut self.mismatch),
            std::mem::replace(&mut self.carry, false),
        );
        self.carry = self.defers(frame) && !has_points(stmts);
        loop {
            self.pending.clear();
            self.joins.clear();
            self.mismatch.clear();
            self.dead = false;
            let mut text = String::new();
            self.stmts_once(&mut text, stmts, frame);
            if self.mismatch.is_empty() {
                out.push_str(&text);
                break;
            }
            let mismatch = std::mem::take(&mut self.mismatch);
            self.split.extend(mismatch);
        }
        (
            self.pending,
            self.joins,
            self.split,
            self.mismatch,
            self.carry,
        ) = saved;
    }

    fn stmts_once(&mut self, out: &mut String, stmts: &[Stmt], frame: bool) {
        enum Action<'a> {
            Stmt(&'a Stmt),
            Text(&'static str),
            End(u32),
        }
        let mut work: Vec<_> = stmts.iter().rev().map(Action::Stmt).collect();
        while let Some(action) = work.pop() {
            match action {
                Action::Text(text) => {
                    out.push_str(&self.flush());
                    out.push_str(text);
                    self.dead = false;
                }
                Action::End(label) => {
                    let fallthrough = (!self.dead).then(|| normal(&self.pending));
                    let joined = self.joins.remove(&label).flatten();
                    let state = match (fallthrough, joined) {
                        _ if !self.carry || self.split.contains(&label) => None,
                        (Some(a), Some(b)) if a != b => {
                            self.mismatch.insert(label);
                            None
                        }
                        (Some(a), _) | (None, Some(a)) => Some(a),
                        (None, None) => None,
                    };
                    match state {
                        Some(state) => self.pending = state,
                        None => out.push_str(&self.flush()),
                    }
                    self.dead = false;
                    out.push_str(")\n");
                }
                Action::Stmt(Stmt::If {
                    cond,
                    then,
                    otherwise,
                }) => {
                    out.push_str(&self.flush());
                    if self.metered {
                        out.push_str("(call $macro_charge (i64.const 1) (i64.const 0))\n");
                    }
                    let c = self.cond(cond);
                    let _ = writeln!(out, "(if {c} (then");
                    work.push(Action::Text("))\n"));
                    work.extend(otherwise.iter().rev().map(Action::Stmt));
                    work.push(Action::Text(") (else\n"));
                    work.extend(then.iter().rev().map(Action::Stmt));
                }
                Action::Stmt(Stmt::Block { label, body }) => {
                    if !self.carry || self.split.contains(label) {
                        out.push_str(&self.flush());
                    }
                    if self.metered {
                        out.push_str("(call $macro_charge (i64.const 1) (i64.const 0))\n");
                    }
                    let _ = writeln!(out, "(block $b{label}");
                    self.joins.insert(*label, None);
                    work.push(Action::End(*label));
                    work.extend(body.iter().rev().map(Action::Stmt));
                }
                Action::Stmt(stmt) => {
                    self.deferred_stmt(out, stmt, frame);
                    self.dead = matches!(
                        stmt,
                        Stmt::Break(_)
                            | Stmt::Return(_)
                            | Stmt::TailCall { .. }
                            | Stmt::Unreachable
                    );
                }
            }
        }
        out.push_str(&self.flush());
    }

    #[allow(
        clippy::unreachable,
        reason = "not yet total: structured statements are scheduled by stmts"
    )]
    fn stmt(&mut self, out: &mut String, s: &Stmt, frame: bool) {
        if self.metered {
            out.push_str("(call $macro_charge (i64.const 1) (i64.const 0))\n");
        }
        match s {
            Stmt::Logical(action) => match action {
                Logical::Enter(site) => {
                    if let Some(site) = site {
                        out.push_str(&self.shadow_site(*site, frame));
                    }
                    out.push_str(self.enter_call());
                }
                Logical::Leave => out.push_str(self.leave()),
                Logical::Tail(site) => out.push_str(&self.leave_tail(*site)),
            },
            Stmt::Let { dst, value, site } => {
                if let Some(site) = site
                    && !self.deferring
                {
                    out.push_str(&self.shadow_site(*site, frame));
                }
                if let Some(assignment) = self.scalar_assignment(*dst, value) {
                    out.push_str(&assignment);
                } else if let Value::Op(Op::Panic, args) = value {
                    let a = self.atom(&args[0]);
                    let _ = writeln!(out, "(call $panic {a}) (unreachable)");
                } else {
                    let v = self.value(value);
                    let _ = writeln!(out, "(local.set $l{dst} {v})");
                }
            }
            Stmt::LetNum { dst, value, site } => {
                if let Some(site) = site
                    && !self.deferring
                {
                    out.push_str(&self.shadow_site(*site, frame));
                }
                let v = self.num_value(value);
                let _ = writeln!(out, "(local.set $l{dst} {v})");
            }
            Stmt::ReadUtf {
                codepoint,
                width,
                ok,
                bits,
                start,
                encoding,
                little,
            } => {
                let b = self.atom(bits);
                let s = num(start);
                let _ = writeln!(
                    out,
                    "(call $bits_read_utf {b} {s} (i32.const {encoding}) (i32.const {}))\n\
                     (local.set $l{ok}) (local.set $l{width}) (local.set $l{codepoint})",
                    *little as i32
                );
            }
            Stmt::If { .. } | Stmt::Block { .. } => {
                unreachable!("structured statements are scheduled by stmts")
            }
            Stmt::Break(label) => {
                let _ = writeln!(out, "(br $b{label})");
            }
            Stmt::Return(a) => {
                let a = if self.worker.as_ref().is_some_and(|w| w.float_result) {
                    self.float_atom(a)
                } else {
                    self.atom(a)
                };
                if frame {
                    out.push_str(self.leave());
                }
                let _ = writeln!(out, "(return {a})");
            }
            Stmt::TailCall {
                callee,
                args,
                env,
                site,
            } => {
                if frame
                    && let Some((id, _)) = &self.self_loop
                    && matches!(callee, Callee::Direct(f) | Callee::Known { func: f, .. } if f == id)
                {
                    let back = self.self_tail(callee, args, &env_text(*env), *site);
                    let _ = writeln!(out, "{back}");
                    return;
                }
                if frame {
                    out.push_str(&self.leave_tail(*site));
                }
                let call = self.call(callee, args, true, &env_text(*env));
                let _ = writeln!(out, "{call}");
            }
            Stmt::LetEnv {
                dst,
                env,
                service,
                value,
                in_place,
            } => {
                let v = self.atom(value);
                let f = if *in_place { "$env_set" } else { "$env_with" };
                let _ = writeln!(
                    out,
                    "(local.set $l{dst} (call {f} {} (i32.const {service}) {v}))",
                    env_text(*env)
                );
            }
            Stmt::Unreachable => out.push_str("(unreachable)\n"),
            Stmt::SetCapture {
                closure,
                index,
                value,
            } => {
                let v = self.atom(value);
                let _ = writeln!(
                    out,
                    "(array.set $values (ref.as_non_null (struct.get $obj 5 (ref.cast (ref $obj) (local.get $l{closure})))) (i32.const {index}) {v})"
                );
            }
            Stmt::SetGlobal(g, a) => {
                let a = self.atom(a);
                let _ = writeln!(out, "(global.set $g{} {a})", g.0);
            }
            Stmt::Suspendable {
                dst,
                value,
                site,
                point,
            } => self.suspendable(out, *dst, value, *site, *point, frame),
            Stmt::Continue(q) => self.continue_point(out, *q),
            Stmt::Join(j) => self.join_call(out, *j),
        }
    }

    /// A call. A call of a function value has a fast path, when the value is
    /// a closure of the arity of the call: one type test, which keeps the
    /// closure in the local `$cc{n}`, and `call_ref`. Any other value goes to
    /// the dispatcher with the shape of the call. At a
    /// tail site both paths are tail calls.
    #[allow(
        clippy::expect_used,
        clippy::unwrap_used,
        reason = "not yet total: integer guards have a worker"
    )]
    fn call(&mut self, callee: &Callee, args: &[Atom], tail: bool, env: &str) -> String {
        let n = args.len() as u32;
        self.arities.insert(n);
        let target = match callee {
            Callee::Direct(f) | Callee::Known { func: f, .. } => Some(*f),
            _ => None,
        };
        let worker = target.and_then(|f| self.p.workers.get(&f)).cloned();
        let prefix = if tail { "return_" } else { "" };
        let closure = match callee {
            Callee::Known { closure, .. } => {
                format!("(ref.cast (ref null $obj) {})", self.atom(closure))
            }
            _ => "(ref.null $obj)".into(),
        };
        let mut guards = Vec::new();
        let raw_args = args
            .iter()
            .enumerate()
            .map(|(i, a)| {
                let raw = if worker.as_ref().is_some_and(|w| w.floats[i]) {
                    self.float_atom(a)
                } else if worker.as_ref().is_some_and(|w| w.ints[i]) {
                    let (guard, raw) = self.small_int(a);
                    guards.push(guard);
                    raw
                } else {
                    self.atom(a)
                };
                format!(" {raw}")
            })
            .collect::<String>();
        let call = match callee {
            Callee::Direct(f) | Callee::Known { func: f, .. } => {
                format!("({prefix}call $f{} {closure} {env}{raw_args})", f.0)
            }
            Callee::Lazy { service, field } => {
                self.arities.insert(n + 1);
                self.lazy_calls.insert(n);
                self.dispatch.insert(n);
                let s = self.atom(service);
                format!("({prefix}call $lazy_call{n} {s} (i32.const {field}) {env}{raw_args})")
            }
            Callee::Value(a) | Callee::Shaped(a, _) => {
                let shape = callee.shape(n);
                let a = self.atom(a);
                self.dispatch.insert(n);
                self.call_locals.insert(n);
                let k = self.blocks;
                self.blocks += 1;
                let fast = format!(
                    "(local.set $cc{n} (br_on_cast_fail $cs{k} eqref (ref $clo{n}) {a}))\n\
                     ({prefix}call_ref $fn{n} (local.get $cc{n}) {env}{raw_args} (struct.get $clo{n} 9 (local.get $cc{n})))"
                );
                let slow = format!("(i64.const {shape}) {env}{raw_args}");
                if tail {
                    format!(
                        "(return_call $dispatch{n} (block $cs{k} (result eqref)\n{fast})\n{slow})"
                    )
                } else {
                    format!(
                        "(block $cd{k} (result eqref) (call $dispatch{n} (block $cs{k} (result eqref)\n\
                         (br $cd{k} {fast}))\n{slow}))"
                    )
                }
            }
        };
        if guards.is_empty() {
            return call;
        }
        let worker = worker.expect("integer guards have a worker");
        assert!(
            !worker.float_result,
            "guarded Int fallback has Value result"
        );
        let guard = guards
            .into_iter()
            .reduce(|a, b| format!("(i32.and {a} {b})"))
            .unwrap();
        let canonical = args
            .iter()
            .map(|a| format!(" {}", self.atom(a)))
            .collect::<String>();
        let result = if tail { "" } else { " (result eqref)" };
        format!(
            "(if{result} {guard} (then {call}) (else ({prefix}call $f{} {closure} {env}{canonical})))",
            worker.origin.0
        )
    }

    /// A call of a function value where no local can be declared (an entry
    /// point): the dispatcher alone.
    #[allow(clippy::expect_used, reason = "not yet total: a function value")]
    fn call_dispatched(&mut self, callee: &Callee, args: &[String], env: &str) -> String {
        let n = args.len() as u32;
        self.arities.insert(n);
        self.dispatch.insert(n);
        let a = self.atom(callee.value().expect("a function value"));
        format!(
            "(call $dispatch{n} {a} (i64.const {}) {env} {})",
            callee.shape(n),
            args.join(" ")
        )
    }

    /// Numeric (O2/O3) code writes the shadow-stack actions out and turns self
    /// tail calls into loops; reference code, the O0 oracle, and metered code
    /// keep the runtime calls.
    fn fast_frames(&self) -> bool {
        self.p.numeric != crate::Numeric::Reference
            && !self.metered
            && (self.numeric_enabled
                || self.worker.is_some()
                || !self.numeric_plan.locals.is_empty())
    }

    fn enter_call(&self) -> &'static str {
        if self.fast_frames() {
            SHADOW_ENTER_CALL
        } else {
            "(call $shadow_enter_call)\n"
        }
    }

    fn leave(&self) -> &'static str {
        if self.fast_frames() {
            SHADOW_LEAVE
        } else {
            "(call $shadow_leave)\n"
        }
    }

    fn shadow_site(&self, site: Site, frame: bool) -> String {
        shadow_site(site, frame && self.fast_frames())
    }

    fn leave_tail(&self, site: Option<Site>) -> String {
        if self.fast_frames() {
            leave_tail(site)
        } else {
            format!(
                "(call $shadow_leave_tail (i32.const {}))\n",
                site.map_or(-1, site_code)
            )
        }
    }

    fn defers(&self, frame: bool) -> bool {
        frame && self.fast_frames()
    }

    /// The pending site stores, written out (they stay pending).
    fn pending_text(&self) -> String {
        let mut text = String::new();
        for (k, site) in self.pending.iter().enumerate() {
            if let Some(site) = site {
                let _ = writeln!(
                    text,
                    "(array.set $frames (global.get $shadow) (i32.sub (global.get $sp) (i32.const {})) (i32.const {}))",
                    k + 1,
                    site_code(*site)
                );
            }
        }
        text
    }

    fn flush(&mut self) -> String {
        let text = self.pending_text();
        self.pending.clear();
        text
    }

    fn defer_site(&mut self, site: Site) {
        if self.pending.is_empty() {
            self.pending.push(None);
        }
        self.pending[0] = Some(site);
    }

    /// One statement with the site stores that wait. Code that can only stop
    /// through a Float check leaves its own site store waiting, and the check's
    /// failure branch writes every waiting store before `$stop_float`. Logical
    /// frames move the waiting stores with them; anything else that could read
    /// the shadow stack (a call, a throw, a point, control flow) writes them
    /// first, in the order the eager code would have.
    fn deferred_stmt(&mut self, out: &mut String, s: &Stmt, frame: bool) {
        if !self.defers(frame) {
            return self.stmt(out, s, frame);
        }
        match s {
            Stmt::Logical(Logical::Enter(site)) => {
                if let Some(site) = site {
                    self.defer_site(*site);
                }
                out.push_str(self.enter_call());
                if !self.pending.is_empty() {
                    self.pending.insert(0, None);
                }
            }
            Stmt::Logical(Logical::Leave) => {
                if !self.pending.is_empty() {
                    self.pending.remove(0);
                }
                out.push_str(self.leave());
            }
            Stmt::Return(_) | Stmt::TailCall { site: Some(_), .. } => {
                // The frame's own slot is left, or overwritten by the back
                // edge; a tail call without a site reads it.
                if let Some(own) = self.pending.first_mut() {
                    *own = None;
                }
                out.push_str(&self.flush());
                self.stmt(out, s, frame);
            }
            Stmt::Let { site, .. } | Stmt::LetNum { site, .. } => {
                self.deferring = true;
                let mut text = String::new();
                self.stmt(&mut text, s, frame);
                self.deferring = false;
                let quiet = text.matches("call").count()
                    == text.matches("(call $stop_float)").count()
                    && !text.contains("throw")
                    && !text.contains("return");
                if quiet {
                    if let Some(site) = site {
                        self.defer_site(*site);
                    }
                    let cold = format!("{}(call $stop_float)", self.pending_text());
                    out.push_str(&text.replace("(call $stop_float)", &cold));
                } else {
                    out.push_str(&self.flush());
                    if let Some(site) = site {
                        out.push_str(&self.shadow_site(*site, frame));
                    }
                    out.push_str(&text);
                }
            }
            Stmt::Break(label) if self.carry && !self.split.contains(label) => {
                let state = normal(&self.pending);
                match self.joins.get_mut(label) {
                    Some(slot @ None) => *slot = Some(state),
                    Some(Some(joined)) if *joined == state => {}
                    _ => {
                        self.mismatch.insert(*label);
                    }
                }
                self.stmt(out, s, frame);
            }
            _ => {
                out.push_str(&self.flush());
                self.stmt(out, s, frame);
            }
        }
    }

    /// A self tail call as a back edge of `$self_loop`. Leaving with the tail
    /// site and entering again leaves `sp` as it was, the tail site in the
    /// frame's slot and `$tail` at -1; the back edge does exactly that. The
    /// arguments are all worked out before any parameter is set, and the other
    /// locals get their entry values again.
    #[allow(
        clippy::expect_used,
        clippy::unwrap_used,
        reason = "not yet total: in a self loop; integer guards have a worker"
    )]
    fn self_tail(
        &mut self,
        callee: &Callee,
        args: &[Atom],
        env: &str,
        site: Option<Site>,
    ) -> String {
        let worker = self.worker.clone();
        let closure = match callee {
            Callee::Known { closure, .. } => {
                format!("(ref.cast (ref null $obj) {})", self.atom(closure))
            }
            _ => "(ref.null $obj)".into(),
        };
        let mut guards = Vec::new();
        let mut values = format!("{closure} {env}");
        let mut sets = Vec::new();
        for (i, a) in args.iter().enumerate() {
            let (raw, param) = if worker.as_ref().is_some_and(|w| w.floats[i]) {
                (self.float_atom(a), format!("$numeric_f{i}"))
            } else if worker.as_ref().is_some_and(|w| w.ints[i]) {
                let (guard, raw) = self.small_int(a);
                guards.push(guard);
                (raw, format!("$numeric_i{i}"))
            } else {
                (self.atom(a), format!("$l{i}"))
            };
            let _ = write!(values, " {raw}");
            sets.push(param);
        }
        let mut back = values;
        for param in sets.iter().rev() {
            let _ = write!(back, " (local.set {param})");
        }
        back.push_str(" (local.set $env) (local.set $clo)\n");
        let (_, resets) = self.self_loop.as_ref().expect("in a self loop");
        for (local, default) in resets {
            let _ = writeln!(back, "(local.set {local} {default})");
        }
        match site {
            Some(site) => {
                let _ = writeln!(back, "{SHADOW_SLOT_SET}(i32.const {}))", site_code(site));
            }
            None => back.push_str(
                "(if (i32.gt_s (array.get $frames (global.get $shadow) (i32.sub (global.get $sp) (i32.const 1))) (i32.const -2))\n\
                 (then {SHADOW_SLOT_SET}(i32.const -1))))\n"
                    .replace("{SHADOW_SLOT_SET}", SHADOW_SLOT_SET)
                    .as_str(),
            ),
        }
        back.push_str("(global.set $tail (i32.const -1))\n(br $self_loop)");
        if guards.is_empty() {
            return back;
        }
        let worker = worker.expect("integer guards have a worker");
        let guard = guards
            .into_iter()
            .reduce(|a, b| format!("(i32.and {a} {b})"))
            .unwrap();
        let canonical = args
            .iter()
            .map(|a| format!(" {}", self.atom(a)))
            .collect::<String>();
        let closure = match callee {
            Callee::Known { closure, .. } => {
                format!("(ref.cast (ref null $obj) {})", self.atom(closure))
            }
            _ => "(ref.null $obj)".into(),
        };
        format!(
            "(if {guard} (then {back}) (else {}(return_call $f{} {closure} {env}{canonical})))",
            self.leave_tail(site),
            worker.origin.0
        )
    }

    fn string(&mut self, s: &str) -> String {
        let bytes = s.as_bytes();
        if bytes.is_empty() {
            return "(call $string_from_bytes (array.new_fixed $bytes 0))".into();
        }
        let next = self.strings.len();
        let id = *self.strings.entry(bytes.to_vec()).or_insert_with(|| {
            let mut text = String::new();
            for b in bytes {
                let _ = write!(text, "\\{b:02x}");
            }
            let _ = writeln!(self.data, "(data $s{next} \"{text}\")");
            next
        });
        format!(
            "(call $string_from_bytes (array.new_data $bytes $s{id} (i32.const 0) (i32.const {})))",
            bytes.len()
        )
    }

    fn atom(&mut self, a: &Atom) -> String {
        match a {
            Atom::CurrentClosure => "(local.get $clo)".into(),
            Atom::Local(l) => match self.numeric_plan.locals.get(l) {
                Some(numeric::Repr::Float) => {
                    // Reuse incoming/canonical boxes. A purely scalar definition
                    // materializes once, at its first reference escape.
                    let boxed = numeric::box_float(&format!("(local.get $numeric_f{l})"));
                    format!(
                        "(block (result eqref) (if (ref.is_null (local.get $l{l})) (then (local.set $l{l} {boxed}))) (local.get $l{l}))"
                    )
                }
                Some(numeric::Repr::Int) => format!(
                    "(if (result eqref) (ref.is_null (local.get $l{l})) (then (ref.i31 (i32.wrap_i64 (local.get $numeric_i{l})))) (else (local.get $l{l})))"
                ),
                Some(numeric::Repr::Bool) => format!("(call $bool_new (local.get $numeric_c{l}))"),
                None => format!("(local.get $l{l})"),
            },
            Atom::Global(g) => format!("(global.get $g{})", g.0),
            Atom::Func(f) => format!("(global.get $c{})", f.0),
            Atom::Unit => "(ref.null eq)".into(),
            Atom::Bool(true) => "(global.get $value_true)".into(),
            Atom::Bool(false) => "(global.get $value_false)".into(),
            Atom::Int(n) => int(n),
            Atom::Float(x) => format!(
                "(struct.new $obj (i32.const 2) (i32.const 0) (i64.const 0) (f64.reinterpret_i64 (i64.const {})) \
                 (ref.null $bytes) (ref.null $values) (ref.null $limbs) (ref.null $call))",
                x.to_bits() as i64
            ),
            Atom::String(s) => self.string(s),
            // A constructor without fields is made once, in a global: values of a
            // labelled type are equal when they have the same constructor and data,
            // so one value is enough.
            Atom::Ctor { ctor, ty } => {
                self.ctors.insert((*ctor, *ty));
                format!("(global.get $k{ctor}_{ty})")
            }
            Atom::EmptyList => "(global.get $value_empty_list)".into(),
        }
    }

    fn atoms(&mut self, atoms: &[Atom]) -> String {
        atoms.iter().map(|a| format!(" {}", self.atom(a))).collect()
    }

    /// An operation; those that call i code get the environment `env`.
    fn op(&mut self, op: Op, args: &[String], env: &str) -> String {
        let a = args.first().cloned().unwrap_or_default();
        let b = args.get(1).cloned().unwrap_or_default();
        let compare_int =
            |c: &str| format!("(call $bool_new ({c} (call $int_compare {a} {b}) (i32.const 0)))");
        let compare_float =
            |c: &str| format!("(call $bool_new ({c} (call $float_get {a}) (call $float_get {b})))");
        match op {
            Op::IntAdd => format!("(call $int_add {a} {b})"),
            Op::IntSub => format!("(call $int_sub {a} {b})"),
            Op::IntMul => format!("(call $int_mul {a} {b})"),
            Op::IntDiv => format!("(call $int_div {a} {b})"),
            Op::IntRem => format!("(call $int_rem {a} {b})"),
            Op::IntNeg => format!("(call $int_neg {a})"),
            Op::IntLt => compare_int("i32.lt_s"),
            Op::IntLe => compare_int("i32.le_s"),
            Op::IntGt => compare_int("i32.gt_s"),
            Op::IntGe => compare_int("i32.ge_s"),
            Op::FloatAdd => format!("(call $float_add {a} {b})"),
            Op::FloatSub => format!("(call $float_sub {a} {b})"),
            Op::FloatMul => format!("(call $float_mul {a} {b})"),
            Op::FloatDiv => format!("(call $float_div {a} {b})"),
            Op::FloatNeg => format!("(call $float_neg {a})"),
            Op::FloatLt => compare_float("f64.lt"),
            Op::FloatLe => compare_float("f64.le"),
            Op::FloatGt => compare_float("f64.gt"),
            Op::FloatGe => compare_float("f64.ge"),
            Op::Equal => format!("(call $bool_new (call $equal {a} {b}))"),
            Op::NotEqual => format!("(call $bool_new (i32.eqz (call $equal {a} {b})))"),
            Op::EqualPlan(i) => format!("(call $bool_new (call $eq_plan_{i} {a} {b}))"),
            Op::NotEqualPlan(i) => {
                format!("(call $bool_new (i32.eqz (call $eq_plan_{i} {a} {b})))")
            }
            Op::StringAppend => format!("(call $string_append {a} {b})"),
            Op::Panic => format!("(call $panic {a}) (unreachable)"),
            Op::Runtime { name, .. } => format!("(call ${name} {})", args.join(" ")),
            Op::Ensure => format!("(call $resource_ensure {a} {b} {env})"),
            Op::Boundary => format!("(call $control_boundary {a} {env})"),
            Op::Suspend => format!("(call $control_suspend {a} {b})"),
            // The throw is in the frame of the caller, so that it unwinds
            // one frame less.
            Op::Escape => format!("(throw $error (call $escape_payload {a} {b}))"),
            Op::Resume => format!("(call $control_resume {a} {b} {env})"),
            Op::Cancel => format!("(call $control_cancel {a} {env})"),
            Op::PinEnvironment => format!(
                "(call $adapter_pin_env {a} {env} (i32.const {}))",
                self.p.services.max(1)
            ),
            Op::WaitRequests => format!("(call $request_wait_any {a} {env})"),
            Op::PollRequests => {
                if self.p.target == Target::Wasi {
                    "(ref.null eq)".to_string()
                } else {
                    format!("(call $request_poll {env})")
                }
            }
        }
    }

    #[allow(
        clippy::expect_used,
        reason = "not yet total: proved Float operation; float operation"
    )]
    fn value(&mut self, v: &Value) -> String {
        match v {
            Value::Atom(a) => self.atom(a),
            Value::Capture(i) => format!(
                "(array.get $values (ref.as_non_null (struct.get $obj 5 (ref.as_non_null (local.get $clo)))) (i32.const {i}))"
            ),
            Value::Call { callee, args, env } => {
                let raw = self.call(callee, args, false, &env_text(*env));
                if self.float_call(callee) {
                    numeric::box_float(&raw)
                } else {
                    raw
                }
            }
            Value::Finite(op, args) => {
                let args = args.iter().map(|a| self.float_atom(a)).collect::<Vec<_>>();
                numeric::box_float(
                    &numeric::float_operation(*op, &args, false).expect("proved Float operation"),
                )
            }
            Value::Op(op, args) => {
                if self.numeric_enabled
                    && matches!(
                        op,
                        Op::FloatAdd | Op::FloatSub | Op::FloatMul | Op::FloatDiv | Op::FloatNeg
                    )
                {
                    let args: Vec<_> = args.iter().map(|a| self.float_atom(a)).collect();
                    return numeric::box_float(
                        &numeric::float_op(*op, &args).expect("float operation"),
                    );
                }
                if let (
                    Op::Runtime {
                        name: "core_truncate",
                        ..
                    },
                    [Atom::Local(l)],
                ) = (op, args.as_slice())
                    && self.numeric_plan.locals.get(l) == Some(&numeric::Repr::Float)
                {
                    // A scalar Float below 2^30 in magnitude truncates to an
                    // i31, the canonical small Int; only others need the box.
                    let boxed = self.atom(&args[0]);
                    return format!(
                        "(if (result eqref) (f64.lt (f64.abs (local.get $numeric_f{l})) (f64.const 1073741824)) \
                         (then (ref.i31 (i32.trunc_f64_s (local.get $numeric_f{l})))) \
                         (else (call $core_truncate {boxed})))"
                    );
                }
                let args: Vec<String> = args.iter().map(|a| self.atom(a)).collect();
                self.op(*op, &args, "(local.get $env)")
            }
            Value::OpEnv(
                Op::Runtime {
                    name: "light_new", ..
                },
                _,
                env,
            ) => format!(
                "(call $light_new {} (i32.const {}))",
                env_text(*env),
                self.p.services.max(1)
            ),
            Value::OpEnv(op, args, env) => {
                let args: Vec<String> = args.iter().map(|a| self.atom(a)).collect();
                self.op(*op, &args, &env_text(*env))
            }
            // An ordinary tuple wraps the dense row pointer, so captures
            // can use the existing portability and worker-transfer paths.
            // Clear written keys outside N: they stay with the later caller
            // and must not make this row capture a Fail boundary.
            Value::Environment(env, excluded) => {
                // Snapshot only service slots, forcing lazy values. Light
                // boundary metadata is not part of the captured row.
                let mut captured = format!(
                    "(call $row_snapshot {} (i32.const {}))",
                    env_text(*env),
                    self.p.services.max(1)
                );
                for id in excluded {
                    captured =
                        format!("(call $env_with {captured} (i32.const {id}) (ref.null eq))");
                }
                format!("(call $tuple (ref.as_non_null {captured}))")
            }
            Value::CapturedService(value, id) => {
                format!("(call $field {} (i32.const {id}))", self.atom(value))
            }
            Value::Light { func, args, env } => {
                // The body runs in a handler that takes an escape to this
                // boundary (`$light_unwind`), and makes a capture that goes
                // through it a record of the boundary (`$light_captured`).
                // An error or a cancel that is not for it goes on.
                let n = self.lights;
                self.lights += 1;
                // The boundary is the environment of the body.
                let _ = env;
                let b = self.atom(&args[0]);
                let callee = Callee::Direct(*func);
                let mut call =
                    self.call(&callee, args, false, &format!("(ref.cast (ref $env) {b})"));
                if self.float_call(&callee) {
                    call = numeric::box_float(&call);
                }
                format!(
                    "(block $lt{n} (result eqref)\n\
                     (block $lc{n} (result (ref $cap) exnref)\n\
                     (block $lu{n} (result eqref exnref)\n\
                     (br $lt{n} (call $light_done {b}\n\
                     (try_table (result eqref) (catch_ref $error $lu{n}) (catch_ref $cancel $lu{n})\n\
                     (catch_ref $capture $lc{n})\n\
                     {call}))))\n\
                     (br $lt{n} (call $light_unwind {b})))\n\
                     (call $light_captured {b}) (unreachable))"
                )
            }
            Value::ServiceRaw(env, id) => {
                format!("(array.get $env {} (i32.const {id}))", env_text(*env))
            }
            Value::Multi(groups) => {
                let closures: String = groups
                    .iter()
                    .map(|(_, a)| format!(" {}", self.atom(a)))
                    .collect();
                let shapes: String = groups
                    .iter()
                    .map(|(s, _)| format!(" (i64.const {s})"))
                    .collect();
                format!(
                    "(struct.new $multi (i32.const 7) (i32.const 0) (i64.const -1) (f64.const 0) \
                     (ref.null $bytes) (array.new_fixed $values {k}{closures}) (ref.null $limbs) (ref.null $call) \
                     (i64.const 0) (array.new_fixed $shapes {k}{shapes}))",
                    k = groups.len()
                )
            }
            Value::Service(env, id) => {
                let read = format!("(array.get $env {} (i32.const {id}))", env_text(*env));
                if self.p.lazy_services.contains(id) {
                    format!("(call $service_force {read} {})", env_text(*env))
                } else {
                    read
                }
            }
            Value::Closure {
                func,
                captures,
                patched,
            } => {
                let n = self.p.funcs[func.0 as usize].arity();
                self.arities.insert(n);
                let caps = if captures.is_empty() && !patched {
                    "(ref.null $values)".to_string()
                } else {
                    format!(
                        "(array.new_fixed $values {}{}{})",
                        captures.len() + usize::from(*patched),
                        self.atoms(captures),
                        if *patched { " (ref.null eq)" } else { "" }
                    )
                };
                closure(n, self.p.func_shape(*func), *func, &caps, *patched)
            }
            Value::Tuple(parts) => format!(
                "(call $tuple (array.new_fixed $values {}{}))",
                parts.len(),
                self.atoms(parts)
            ),
            Value::Data(set, parts) => format!(
                "(call $data (i32.const {set}) (array.new_fixed $values {}{}))",
                parts.len(),
                self.atoms(parts)
            ),
            Value::Record { ctor, ty, fields } => format!(
                "(call $record (i32.const {ctor}) (i64.const {ty}) (array.new_fixed $values {}{}))",
                fields.len(),
                self.atoms(fields)
            ),
            Value::Cons(h, t) => format!("(call $list_cons {} {})", self.atom(h), self.atom(t)),
            Value::Field(a, i) => format!("(call $field {} (i32.const {i}))", self.atom(a)),
            Value::ListHead(a) => format!("(call $list_head {})", self.atom(a)),
            Value::ListTail(a) => format!("(call $list_tail {})", self.atom(a)),
            Value::StringSuffix(a, n, z) => {
                format!(
                    "(call $string_trim_affixes {} (i32.const {n}) (i32.const {z}))",
                    self.atom(a)
                )
            }
            Value::BitsEmpty => "(call $bits_empty)".into(),
            Value::BitsConcat(a, b) => {
                format!("(call $bits_concat {} {})", self.atom(a), self.atom(b))
            }
            Value::BitsFromInt {
                value,
                width,
                little,
            } => format!(
                "(call $bits_from_int {} {} (i32.const {}))",
                self.atom(value),
                num(width),
                *little as i32
            ),
            Value::BitsFromFloat {
                value,
                width,
                little,
            } => format!(
                "(call $bits_from_float {} (i64.const {width}) (i32.const {}))",
                self.atom(value),
                *little as i32
            ),
            Value::BitsFromUtf {
                value,
                encoding,
                little,
                codepoint,
            } => format!(
                "(call $bits_from_utf {} (i32.const {encoding}) (i32.const {}) (i32.const {}))",
                self.atom(value),
                *little as i32,
                *codepoint as i32
            ),
            Value::BitsTake(a, n) => format!("(call $bits_take {} {})", self.atom(a), num(n)),
            Value::BitsWhole(a) => format!("(call $bits_whole {})", self.atom(a)),
            Value::BitsReadInt {
                bits,
                start,
                width,
                signed,
                little,
            } => format!(
                "(call $bits_read_int {} {} {} (i32.const {}) (i32.const {}))",
                self.atom(bits),
                num(start),
                num(width),
                *signed as i32,
                *little as i32
            ),
            Value::BitsReadFloat {
                bits,
                start,
                width,
                little,
            } => format!(
                "(call $bits_read_float {} {} (i64.const {width}) (i32.const {}))",
                self.atom(bits),
                num(start),
                *little as i32
            ),
            Value::BitsSlice {
                bits,
                start,
                length,
            } => format!(
                "(call $bits_slice {} {} {})",
                self.atom(bits),
                num(start),
                num(length)
            ),
            Value::HostCall {
                import,
                args,
                result,
            } => {
                if self.p.imports[*import as usize].kind == ImportKind::WasiAdapter {
                    return wasi::call(
                        &self.p.imports[*import as usize],
                        &args.iter().map(|a| self.atom(a)).collect::<Vec<_>>(),
                    );
                }
                let call = self.host_call(*import, args);
                let reply = self.host_reply(*import, *result);
                format!("(block (result eqref)\n{call}\n{reply})")
            }
            Value::HostStart {
                import,
                args,
                result,
            } => self.host_start(*import, args, *result),
            Value::HostReply(reply) => self.host_reply(reply.import, reply.result),
        }
    }

    fn num_value(&mut self, v: &NumValue) -> String {
        match v {
            NumValue::Num(n) => num(n),
            NumValue::Add(a, b) => format!("(i64.add {} {})", num(a), num(b)),
            NumValue::Sub(a, b) => format!("(i64.sub {} {})", num(a), num(b)),
            NumValue::BitsLength(a) => format!("(call $bits_len64 {})", self.atom(a)),
            NumValue::LengthOf(a, unit) => {
                format!("(call $bits_length {} (i64.const {unit}))", self.atom(a))
            }
            NumValue::TakeLength(a, unit) => {
                format!(
                    "(call $bits_take_length {} (i64.const {unit}))",
                    self.atom(a)
                )
            }
            NumValue::WidthOf(a, unit) => format!(
                "(call $bits_width {} (i64.const {unit}) (i32.const 0))",
                self.atom(a)
            ),
        }
    }

    fn cond(&mut self, c: &Cond) -> String {
        enum Action<'a> {
            Cond(&'a Cond),
            Text(&'static str),
        }
        let mut out = String::new();
        let mut work = vec![Action::Cond(c)];
        while let Some(action) = work.pop() {
            match action {
                Action::Text(text) => out.push_str(text),
                Action::Cond(Cond::Not(c)) => {
                    out.push_str("(i32.eqz ");
                    work.push(Action::Text(")"));
                    work.push(Action::Cond(c));
                }
                Action::Cond(Cond::And(a, b)) => {
                    out.push_str("(if (result i32) ");
                    work.push(Action::Text(") (else (i32.const 0)))"));
                    work.push(Action::Cond(b));
                    work.push(Action::Text(" (then "));
                    work.push(Action::Cond(a));
                }
                Action::Cond(Cond::Or(a, b)) => {
                    out.push_str("(if (result i32) ");
                    work.push(Action::Text("))"));
                    work.push(Action::Cond(b));
                    work.push(Action::Text(" (then (i32.const 1)) (else "));
                    work.push(Action::Cond(a));
                }
                Action::Cond(leaf) => out.push_str(&self.cond_leaf(leaf)),
            }
        }
        out
    }

    #[allow(
        clippy::unreachable,
        clippy::unwrap_used,
        reason = "not yet total: compound conditions are scheduled by cond"
    )]
    fn cond_leaf(&mut self, c: &Cond) -> String {
        if let Cond::True(Atom::Local(local)) | Cond::Bool(Atom::Local(local), _) = c
            && self.numeric_plan.locals.get(local) == Some(&numeric::Repr::Bool)
        {
            return if matches!(c, Cond::Bool(_, false)) {
                format!("(i32.eqz (local.get $numeric_c{local}))")
            } else {
                format!("(local.get $numeric_c{local})")
            };
        }
        match c {
            Cond::True(a) => format!("(call $bool_get {})", self.atom(a)),
            Cond::Not(_) | Cond::And(_, _) | Cond::Or(_, _) => {
                unreachable!("compound conditions are scheduled by cond")
            }
            Cond::Tag(a, t) => format!(
                "(i32.eq (call $value_tag {}) (i32.const {}))",
                self.atom(a),
                *t as i32
            ),
            Cond::Data(a, set, n) => format!(
                "(call $is_data {} (i32.const {set}) (i32.const {n}))",
                self.atom(a)
            ),
            Cond::Bool(a, b) => {
                format!("(call $is_bool {} (i32.const {}))", self.atom(a), *b as i32)
            }
            Cond::Ctor(a, c) => format!("(call $is_ctor {} (i32.const {c}))", self.atom(a)),
            Cond::Type(a, t) => format!("(call $is_type {} (i64.const {t}))", self.atom(a)),
            Cond::Tuple(a, n) => format!("(call $is_tuple {} (i32.const {n}))", self.atom(a)),
            Cond::Empty(a) => format!("(call $list_is_empty {})", self.atom(a)),
            Cond::Equal(a, b) => format!("(call $equal {} {})", self.atom(a), self.atom(b)),
            Cond::IsInt(a, n)
                if self.numeric_plan.locals.get(match a {
                    Atom::Local(l) => l,
                    _ => &u32::MAX,
                }) == Some(&numeric::Repr::Int)
                    && i64::try_from(n).is_ok_and(|n| (-1073741824..=1073741823).contains(&n)) =>
            {
                let (guard, raw) = self.small_int(a);
                format!(
                    "(i32.and {guard} (i64.eq {raw} (i64.const {})))",
                    i64::try_from(n).unwrap()
                )
            }
            Cond::IsInt(a, n) => match i64::try_from(n) {
                // Small Ints are always `i31ref` (`runtime/mod.rs`).
                Ok(v) if (-(1 << 30)..(1 << 30)).contains(&v) => {
                    format!("(ref.eq {} (ref.i31 (i32.const {v})))", self.atom(a))
                }
                _ => format!("(call $is_int {} {})", self.atom(a), int(n)),
            },
            Cond::IsFloat(a, x) => format!(
                "(call $is_float {} (f64.reinterpret_i64 (i64.const {})))",
                self.atom(a),
                x.to_bits() as i64
            ),
            Cond::IsString(a, s) => {
                let s = self.string(s);
                format!("(call $is_string {} {s})", self.atom(a))
            }
            Cond::StartsWith(a, b, c) => {
                format!(
                    "(call $string_matches_affixes {} {} {})",
                    self.atom(a),
                    self.atom(b),
                    self.atom(c)
                )
            }
            Cond::I32(l) => format!("(local.get $l{l})"),
            Cond::NumLt(a, b) => format!("(i64.lt_s {} {})", num(a), num(b)),
            Cond::NumEq(a, b) => format!("(i64.eq {} {})", num(a), num(b)),
            Cond::Whole(a) => format!("(i64.eqz (i64.and {} (i64.const 7)))", num(a)),
            Cond::BitsHas(a, s, w) => {
                format!("(call $bits_has {} {} {})", self.atom(a), num(s), num(w))
            }
            Cond::BitsFloat {
                bits,
                start,
                width,
                little,
            } => format!(
                "(call $bits_float_finite {} {} (i64.const {width}) (i32.const {}))",
                self.atom(bits),
                num(start),
                *little as i32
            ),
            Cond::BitsEqual(a, b) => {
                format!("(call $bits_match_equal {} {})", self.atom(a), self.atom(b))
            }
        }
    }

    /// Build runtime metadata in bounded pieces. A single array.new_fixed
    /// keeps every earlier GC reference live across every later allocation;
    /// large site-note tables then make native compilation need quadratic
    /// amounts of GC liveness information. Store each value immediately and
    /// keep the generated initialization functions small as well.
    fn metadata_array(&mut self, name: &str, values: &[String]) -> String {
        const CHUNK: usize = 64;
        // Macro execution accounts for emitted instructions and allocations;
        // preserve that accounting sequence in metered compiler modules.
        if self.metered || values.len() <= CHUNK {
            return format!(
                "(array.new_fixed $values {} {})",
                values.len(),
                values.join(" ")
            );
        }
        for (chunk, items) in values.chunks(CHUNK).enumerate() {
            let _ = writeln!(
                self.out,
                "(func $metadata_{name}_{chunk} (param $items (ref $values))"
            );
            for (offset, value) in items.iter().enumerate() {
                let _ = writeln!(
                    self.out,
                    "(array.set $values (local.get $items) (i32.const {}) {value})",
                    chunk * CHUNK + offset
                );
            }
            self.out.push_str(")\n");
        }
        let _ = writeln!(
            self.out,
            "(func $metadata_{name} (result (ref $values)) (local $items (ref $values))\n\
             (local.set $items (array.new_default $values (i32.const {})))",
            values.len()
        );
        for chunk in 0..values.len().div_ceil(CHUNK) {
            let _ = writeln!(
                self.out,
                "(call $metadata_{name}_{chunk} (local.get $items))"
            );
        }
        self.out.push_str("(local.get $items))\n");
        format!("(call $metadata_{name})")
    }

    /// `ilang_start`: the site table, the constructor names, and the
    /// top-level values.
    fn start(&mut self) {
        let mut sites = String::new();
        for s in &self.p.sites {
            for n in [s.module, s.line, s.column] {
                for b in n.to_le_bytes() {
                    let _ = write!(sites, "\\{b:02x}");
                }
            }
        }
        let _ = writeln!(self.data, "(data $site_data \"{sites}\")");
        let modules: Vec<String> = self.p.site_modules.iter().map(|m| self.string(m)).collect();
        let names: Vec<String> = self.p.constructors.iter().map(|m| self.string(m)).collect();
        let shapes: Vec<String> = self
            .p
            .shapes
            .clone()
            .iter()
            .map(|labels| {
                let labels: Vec<String> = labels.iter().map(|l| self.string(l)).collect();
                format!(
                    "(array.new_fixed $values {} {})",
                    labels.len(),
                    labels.join(" ")
                )
            })
            .collect();
        let shapes = self.metadata_array("shapes", &shapes);
        let modules = self.metadata_array("modules", &modules);
        let names = self.metadata_array("constructors", &names);
        let mut constructor_parts = Vec::new();
        for (i, parts) in self.p.constructor_parts.clone().into_iter().enumerate() {
            if parts.is_empty() {
                constructor_parts.push("(ref.null eq)".into());
                continue;
            }
            let mut fields = Vec::new();
            for (index, label) in parts {
                fields.push(format!("(ref.i31 (i32.const {index}))"));
                fields.push(label.map_or_else(|| "(ref.null eq)".into(), |l| self.string(&l)));
            }
            constructor_parts
                .push(self.metadata_array(&format!("constructor_fields_{i}"), &fields));
        }
        let constructor_parts = self.metadata_array("constructor_parts", &constructor_parts);
        let notes = if self.p.site_notes.iter().any(Option::is_some) {
            assert_eq!(self.p.site_notes.len(), self.p.sites.len());
            let notes: Vec<String> = self
                .p
                .site_notes
                .iter()
                .map(|note| self.string(note.as_deref().unwrap_or("")))
                .collect();
            Some(self.metadata_array("notes", &notes))
        } else {
            None
        };
        let _ = writeln!(self.out, "(func $ilang_start (export \"ilang_start\")");
        let _ = writeln!(self.out, "(call $shapes_install {shapes})");
        let _ = writeln!(
            self.out,
            "(call $sites_install (array.new_data $sites $site_data (i32.const 0) (i32.const {}))\n\
             {modules})\n\
             (call $constructors_install {names})",
            self.p.sites.len() * 3,
        );
        let _ = writeln!(
            self.out,
            "(call $constructor_parts_install {constructor_parts})"
        );
        if let Some(notes) = notes {
            let _ = writeln!(self.out, "(call $site_notes_install {notes})");
        }
        // The root environment: the `Assert` of the runtime, and
        // no other service yet.
        let _ = writeln!(
            self.out,
            "(global.set $root_env (array.new $env (ref.null eq) (i32.const {})))\n\
             (array.set $env (ref.as_non_null (global.get $root_env)) (i32.const {ASSERT_SERVICE})\n\
             (call $record (i32.const 3) (i64.const 2) (array.new_fixed $values 1\n\
             (struct.new $clo1 (i32.const 7) (i32.const 0) (i64.const 1) (f64.const 2) (ref.null $bytes)\n\
             (ref.null $values) (ref.null $limbs) (ref.null $call) (i64.const 0) (ref.func $entry_assert_fail)))))
             (array.set $env (ref.as_non_null (global.get $root_env)) (i32.const {FAIL_SERVICE})
             (call $record (i32.const 4) (i64.const 3) (array.new_fixed $values 1
             (struct.new $clo1 (i32.const 7) (i32.const 0) (i64.const 1) (f64.const 2) (ref.null $bytes)
             (ref.null $values) (ref.null $limbs) (ref.null $call) (i64.const 0) (ref.func $entry_fail_raise)))))",
            self.p.services.max(2)
        );
        if self.p.start.is_some() {
            self.out
                .push_str("(drop (call $start (ref.null $obj) (global.get $root_env)))\n");
        }
        self.out.push_str(")\n");
    }

    /// The entry points. An error that comes to the program entry or a
    /// test stops the program with only the position of its binding;
    /// one that comes to a host export is given to the host with its tag.
    /// An unwinding that comes to an entry point has lost its
    /// boundary.
    fn exports(&mut self) {
        let program: &'p Program = self.p;
        for e in &program.exports {
            let name = wat_string(&e.name);
            if let Some(body) = e.async_body {
                self.async_export(&name, e, body);
                continue;
            }
            match &e.abi {
                None => {
                    let call = match &e.callee {
                        Callee::Direct(_) => {
                            self.call(&e.callee, &[], false, "(global.get $root_env)")
                        }
                        _ => self.call_dispatched(&e.callee, &[], "(global.get $root_env)"),
                    };
                    let site = e.site.map_or(-1, |s| s as i64);
                    let id = export_id(&e.name);
                    let _ = writeln!(
                        self.out,
                        "(func $entry_{id} (export \"{name}\") (local $e eqref)\n\
                         (local.set $e (block $error (result eqref)\n\
                         (block $cancel (result eqref)\n\
                         (drop (try_table (result eqref) (catch $error $error) (catch $cancel $cancel) {call}))\n\
                         (return))\n\
                         (drop) (drop (call $request_entry_end)) (call $stop_boundary_inactive) (unreachable)))\n\
                         (call $stop_error (local.get $e) (i32.const {site})) (unreachable))"
                    );
                }
                Some(abi) => self.host_export(&name, &e.callee, abi),
            }
        }
    }

    #[allow(
        clippy::unreachable,
        reason = "not yet total: an export calls a function"
    )]
    fn host_export(&mut self, name: &str, callee: &Callee, abi: &ExportAbi) {
        let (sig, converted) = export_params(abi);
        let n = abi.params.len() as u32;
        self.arities.insert(n);
        let env = "(global.get $root_env)";
        let call = match callee {
            Callee::Direct(f) => format!(
                "(call $f{} (ref.null $obj) {env} {})",
                f.0,
                converted.join(" ")
            ),
            Callee::Known { func, closure } => {
                let closure = self.atom(closure);
                format!(
                    "(call $f{} (ref.cast (ref null $obj) {closure}) {env} {})",
                    func.0,
                    converted.join(" ")
                )
            }
            Callee::Value(_) | Callee::Shaped(..) => self.call_dispatched(callee, &converted, env),
            Callee::Lazy { .. } => unreachable!("an export calls a function"),
        };
        if abi.errors.is_empty() {
            let (types, out) = abi_out(abi.result, &call);
            let results = result_list(&types);
            let _ = writeln!(self.out, "(func (export \"{name}\"){sig}{results} {out})");
            return;
        }
        let parts = parts(abi);
        let results = result_list(&import_results(abi));
        let with = |at: usize, value: &str| with_value(&parts, at, value);
        // The error is given to the host, and the instance may be used
        // again: its shadow stack is put back (`runtime/mod.rs`).
        let mut f = format!(
            "(func (export \"{name}\"){sig}{results} (local $v eqref) (local $e eqref) (local $depth i32)\n\
             (local.set $depth (call $shadow_depth))\n\
             (local.set $e (block $error (result eqref)\n\
             (block $cancel (result eqref)\n\
             (local.set $v (try_table (result eqref) (catch $error $error) (catch $cancel $cancel) {call}))\n\
             (return (i32.const 0){}))\n\
             (drop) (drop (call $request_entry_end)) (call $stop_boundary_inactive) (unreachable)))\n\
             (call $shadow_restore (local.get $depth))\n",
            with(0, "(local.get $v)")
        );
        for (i, m) in abi.errors.iter().enumerate() {
            let _ = writeln!(
                f,
                "(if (i32.eq (call $value_tag (local.get $e)) (i32.const {})) (then (return (i32.const {}){})))",
                value_tag(*m),
                i + 1,
                with(i + 1, "(local.get $e)")
            );
        }
        f.push_str("(unreachable))\n");
        self.out.push_str(&f);
    }
}

/// The parameters of a host export: their Wasm types, and the values made
/// from them.
fn export_params(abi: &ExportAbi) -> (String, Vec<String>) {
    let mut sig = String::new();
    let mut converted = Vec::new();
    let mut k = 0;
    for p in &abi.params {
        let (types, convert) = abi_in(*p);
        if types.is_empty() {
            converted.push("(ref.null eq)".to_string());
            continue;
        }
        let mut gets = String::new();
        for t in types {
            let _ = write!(sig, " (param {t})");
            let _ = write!(gets, " (local.get {k})");
            k += 1;
        }
        if let AbiType::Externref(ty) = p {
            let _ = write!(gets, " (i32.const {ty})");
        }
        converted.push(format!("(call {convert}{gets})"));
    }
    (sig, converted)
}

/// The value and the members of the errors of a function.
fn parts(abi: &ExportAbi) -> Vec<AbiType> {
    std::iter::once(abi.result)
        .chain(abi.errors.iter().copied())
        .collect()
}

/// Wire order is the value then each error member, with `value` at `at`;
/// the values that are not used are 0 or null.
fn with_value(parts: &[AbiType], at: usize, value: &str) -> String {
    let mut out = String::new();
    for (i, p) in parts.iter().enumerate() {
        if i == at {
            out.push(' ');
            // For `()`, the value is dropped: nothing is passed.
            out.push_str(&abi_out(*p, value).1);
        } else {
            for t in abi_in(*p).0 {
                out.push(' ');
                out.push_str(zero(t));
            }
        }
    }
    out
}

/// The Wasm types of a value and the function that makes it from
/// them.
fn abi_in(t: AbiType) -> (&'static [&'static str], &'static str) {
    match t {
        AbiType::Unit => (&[], ""),
        AbiType::Bool => (&["i32"], "$abi_bool_in"),
        AbiType::Int => (&["i32", "i32", "i32"], "$abi_int_in"),
        AbiType::Float => (&["f64"], "$abi_float_in"),
        AbiType::String => (&["i32", "i32"], "$abi_string_in"),
        AbiType::BitArray => (&["i32", "i32"], "$abi_bits_in"),
        AbiType::Externref(_) => (&["externref"], "$abi_ref_in"),
    }
}

/// The Wasm types of a value given to the host, and the code that gives
/// them for the value `v`. For `()`, `v` is worked out and dropped.
fn abi_out(t: AbiType, v: &str) -> (Vec<&'static str>, String) {
    let types = abi_in(t).0.to_vec();
    let out = match t {
        AbiType::Unit => format!("(drop {v})"),
        AbiType::Bool => format!("(call $abi_bool_out {v})"),
        AbiType::Int => format!("(call $abi_int_out {v})"),
        AbiType::Float => format!("(call $abi_float_out {v})"),
        AbiType::String => format!("(call $abi_string_out {v})"),
        AbiType::BitArray => format!("(call $abi_bits_out {v})"),
        AbiType::Externref(_) => format!("(call $abi_ref_out {v})"),
    };
    (types, out)
}

fn result_list(types: &[&str]) -> String {
    if types.is_empty() {
        String::new()
    } else {
        format!(" (result {})", types.join(" "))
    }
}

/// The results of a function at the host boundary: the tag when
/// there are errors, the value, then each member of the errors.
fn import_results(abi: &ExportAbi) -> Vec<&'static str> {
    let mut out = Vec::new();
    if !abi.errors.is_empty() {
        out.push("i32");
    }
    out.extend(abi_in(abi.result).0);
    for e in &abi.errors {
        out.extend(abi_in(*e).0);
    }
    out
}

/// A string of the WAT text.
fn wat_string(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b == b'"' || b == b'\\' || !(0x20..0x7f).contains(&b) {
            let _ = write!(out, "\\{b:02x}");
        } else {
            out.push(b as char);
        }
    }
    out
}

fn zero(t: &str) -> &'static str {
    match t {
        "i32" => "(i32.const 0)",
        "f64" => "(f64.const 0)",
        _ => "(ref.null extern)",
    }
}

/// The value tag (`runtime/mod.rs`) of the values of an error member that
/// the host can take.
fn value_tag(t: AbiType) -> u32 {
    match t {
        AbiType::Unit => 0,
        AbiType::Bool => 1,
        AbiType::Float => 2,
        AbiType::String => 3,
        AbiType::Int => 8,
        AbiType::BitArray => 9,
        AbiType::Externref(_) => 10,
    }
}

fn local_type(t: LocalType) -> &'static str {
    match t {
        LocalType::Value => "eqref",
        LocalType::I64 => "i64",
        LocalType::I32 => "i32",
        LocalType::Env => "(ref null $env)",
    }
}

/// `$shadow_enter_call` written out (runtime/stops.rs): push `$tail` and
/// clear it. The array grows in the cold call.
const SHADOW_ENTER_CALL: &str = "(if (i32.ge_u (global.get $sp) (array.len (global.get $shadow))) (then (call $shadow_grow)))\n\
(array.set $frames (global.get $shadow) (global.get $sp) (global.get $tail))\n\
(global.set $sp (i32.add (global.get $sp) (i32.const 1)))\n\
(global.set $tail (i32.const -1))\n";

/// `$shadow_leave` written out.
const SHADOW_LEAVE: &str = "(global.set $sp (i32.sub (global.get $sp) (i32.const 1)))\n";

/// `$shadow_site`: in a function with a frame the slot `sp - 1` is its own,
/// so the store is written out; elsewhere `sp` may be 0.
fn shadow_site(site: Site, frame: bool) -> String {
    if frame {
        format!("{SHADOW_SLOT_SET}(i32.const {}))\n", site_code(site))
    } else {
        format!("(call $shadow_site (i32.const {}))\n", site_code(site))
    }
}

/// The start of a store into the slot of the running frame, `sp - 1`; the
/// caller gives the value and the closing parenthesis.
const SHADOW_SLOT_SET: &str =
    "(array.set $frames (global.get $shadow) (i32.sub (global.get $sp) (i32.const 1)) ";

/// `$shadow_leave_tail` written out when the site is known: the frame is
/// gone and its tail site waits in `$tail` for the callee.
fn leave_tail(site: Option<Site>) -> String {
    match site {
        Some(site) => format!(
            "(global.set $sp (i32.sub (global.get $sp) (i32.const 1)))\n(global.set $tail (i32.const {}))\n",
            site_code(site)
        ),
        None => "(call $shadow_leave_tail (i32.const -1))\n".into(),
    }
}

/// Waiting stores without the frames past the last one that waits.
fn normal(pending: &[Option<Site>]) -> Vec<Option<Site>> {
    let n = pending
        .iter()
        .rposition(Option::is_some)
        .map_or(0, |i| i + 1);
    pending[..n].to_vec()
}

/// Whether statements have a point or join anywhere.
fn has_points(body: &[Stmt]) -> bool {
    let mut work = vec![body];
    while let Some(stmts) = work.pop() {
        for stmt in stmts {
            match stmt {
                Stmt::Suspendable { .. } | Stmt::Continue(_) | Stmt::Join(_) => return true,
                Stmt::If {
                    then, otherwise, ..
                } => {
                    work.push(then);
                    work.push(otherwise);
                }
                Stmt::Block { body, .. } => work.push(body),
                _ => {}
            }
        }
    }
    false
}

/// Whether a function's body calls itself in tail position and has no point
/// or join, so that its self tail calls can branch back to its start.
fn self_tail_loop(id: FuncId, body: &[Stmt]) -> bool {
    let mut found = false;
    let mut work = vec![body];
    while let Some(stmts) = work.pop() {
        for stmt in stmts {
            match stmt {
                Stmt::TailCall {
                    callee: Callee::Direct(f) | Callee::Known { func: f, .. },
                    ..
                } if *f == id => found = true,
                Stmt::Suspendable { .. } | Stmt::Continue(_) | Stmt::Join(_) => return false,
                Stmt::If {
                    then, otherwise, ..
                } => {
                    work.push(then);
                    work.push(otherwise);
                }
                Stmt::Block { body, .. } => work.push(body),
                _ => {}
            }
        }
    }
    found
}

/// The locals declared in a function's text so far (its header), with the
/// value each has when the function is entered.
#[allow(clippy::expect_used, reason = "not yet total: a local has a type")]
fn local_resets(header: &str) -> Vec<(String, String)> {
    header
        .split("(local $")
        .skip(1)
        .map(|rest| {
            let (name, ty) = rest.split_once(' ').expect("a local has a type");
            let default = if ty.starts_with("f64") {
                "(f64.const 0)".to_owned()
            } else if ty.starts_with("i64") {
                "(i64.const 0)".to_owned()
            } else if ty.starts_with("i32") {
                "(i32.const 0)".to_owned()
            } else if ty.starts_with("eqref") {
                "(ref.null eq)".to_owned()
            } else {
                let heap = ty
                    .strip_prefix("(ref null ")
                    .and_then(|t| t.split(')').next())
                    .expect("locals have defaultable types");
                format!("(ref.null {heap})")
            };
            (format!("${name}"), default)
        })
        .collect()
}

fn env_text(e: Env) -> String {
    match e {
        Env::Param => "(local.get $env)".into(),
        Env::Root => "(global.get $root_env)".into(),
        Env::Local(l) => format!("(local.get $l{l})"),
    }
}

fn num(n: &Num) -> String {
    match n {
        Num::Local(l) => format!("(local.get $l{l})"),
        Num::Const(c) => format!("(i64.const {c})"),
    }
}

/// An Int literal (`runtime/mod.rs`: small numbers are `i31ref`).
fn int(n: &BigInt) -> String {
    if let Ok(v) = i64::try_from(n) {
        if (-(1 << 30)..(1 << 30)).contains(&v) {
            return format!("(ref.i31 (i32.const {v}))");
        }
        return format!("(call $int_from_i64 (i64.const {v}))");
    }
    let (sign, digits) = n.to_u32_digits();
    let sign = if sign == Sign::Minus { -1 } else { 1 };
    let limbs: String = digits
        .iter()
        .map(|d| format!(" (i32.const {})", *d as i32))
        .collect();
    format!(
        "(call $int_pack (i32.const {sign}) (array.new_fixed $limbs {}{limbs}))",
        digits.len()
    )
}

/// Appends the `ilang.abi` custom section.
pub fn add_abi_section(wasm: &mut Vec<u8>, json: &str) {
    add_custom_section(wasm, "ilang.abi", json.as_bytes());
}

pub(crate) fn add_json_section(wasm: &mut Vec<u8>, name: &str, json: &str) {
    add_custom_section(wasm, name, json.as_bytes());
}

pub fn add_custom_section(wasm: &mut Vec<u8>, name: &str, bytes: &[u8]) {
    let name = name.as_bytes();
    let mut payload = Vec::new();
    leb(&mut payload, name.len() as u64);
    payload.extend_from_slice(name);
    payload.extend_from_slice(bytes);
    wasm.push(0);
    leb(wasm, payload.len() as u64);
    wasm.extend_from_slice(&payload);
}

fn leb(out: &mut Vec<u8>, mut n: u64) {
    loop {
        let byte = (n & 0x7f) as u8;
        n >>= 7;
        if n == 0 {
            out.push(byte);
            return;
        }
        out.push(byte | 0x80);
    }
}

/// The WAT id of the function of an entry point or test export: its name,
/// with every byte that an id may not have written as `_` and its hex.
fn export_id(name: &str) -> String {
    let mut id = String::new();
    for b in name.bytes() {
        if b.is_ascii_alphanumeric() {
            id.push(b as char);
        } else {
            let _ = write!(id, "_{b:02x}");
        }
    }
    id
}

#[cfg(test)]
mod deep_emit_tests {
    use super::*;

    #[test]
    fn nested_conditions_and_blocks_emit_on_a_small_stack() {
        std::thread::Builder::new().stack_size(256 * 1024).spawn(|| {
            let program = Program::default();
            let mut emitter = Emitter { p:&program, metered:false, numeric_enabled:false, numeric_plan:numeric::Plan::default(), worker:None, dispatch:BTreeSet::new(), call_locals:BTreeSet::new(), blocks:0, self_loop:None, pending:Vec::new(), deferring:false, carry:false, joins:HashMap::new(), split:Default::default(), mismatch:Default::default(), dead:false, arities:BTreeSet::new(), ctors:BTreeSet::new(), strings:HashMap::new(), data:String::new(), out:String::new(), lights:0, lazy_calls:BTreeSet::new() };
            let leaf = Cond::I32(1);
            let combined = Cond::And(Box::new(Cond::I32(1)), Box::new(Cond::Or(Box::new(Cond::I32(2)),Box::new(Cond::I32(3)))));
            assert_eq!(emitter.cond(&combined), "(if (result i32) (local.get $l1) (then (if (result i32) (local.get $l2) (then (i32.const 1)) (else (local.get $l3)))) (else (i32.const 0)))");
            let mut cond = leaf;
            for _ in 0..10_000 { cond = Cond::Not(Box::new(cond)); }
            let rendered = emitter.cond(&cond);
            assert_eq!(rendered.matches("(i32.eqz ").count(), 10_000);
            let mut stmt = Stmt::Return(Atom::Unit);
            for n in 0..10_000 { stmt = Stmt::Block { label:n, body:vec![stmt] }; }
            let mut rendered = String::new();
            emitter.stmts(&mut rendered, std::slice::from_ref(&stmt), false);
            assert_eq!(rendered.matches("(block $b").count(), 10_000);
            drop(cond);
            drop(stmt);
        }).unwrap().join().unwrap();
    }
}
