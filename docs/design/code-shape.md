# The shape of the code: plan for 1.0 (W8, G9)

Decision 15 of [release-1.0.md](release-1.0.md) puts "The shape of the
code" ([AGENTS.md](../../AGENTS.md)) in 1.0. This is the plan, from a read
of main at `45952340d` on 2026-12-04.

## Where the code is now

Already in that shape, with nothing to do: the data model (the AST, HIR and
IR are enums and structs), typed IDs into arenas (no `Rc<RefCell<…>>` in any
crate), the phase chain ast → `hir::Program` → `types::Typed` (side tables)
→ `ir::Program` → Wasm, the IR walk helpers (`each_stmt`, `bodies`), a pure
core (the core crates do no I/O but opt-in tracing), and the law tests of
`i fmt`.

The gaps, and the bugs that came from them:

| Gap | Where | Bugs from it |
|---|---|---|
| Walks that do not cover every kind of node (`_ =>` in a walk; a second, different copy of `order::references`) | `ilang-wasm/src/lower.rs` `refs`, `ir_tree.rs`, `hir.rs` pattern walks, `binding_types`, `visit_expr_mut` | none found yet; open to the next node kind |
| One fact made in four places: the definitions reachable from roots | `capabilities.rs`, `macro_sandbox.rs`, `lower.rs` (2) | sets that may not agree |
| A span or a pointer address used as the identity of a node | 28 `(ModuleId, Span)` maps in `types` and `infer`; `facts/pre.rs` by address | c1a3a58c0 (B30, B32) |
| A phase changed in place and undone (`apply`/`restore`, `set_text`) | `typed_macro.rs`, `ilang-macro/src/project.rs` | order of calls decides; full `Program` clones |
| Global state that changes | host `ResourceHost` default, `syn3_facts`, `NEXT_SNAPSHOT`, `rows.rs` `TOKENS` | one run's cleanup errors seen by another |
| Choices as `bool` pairs, and `Option` pairs that must agree | `check_resolved_inner(bool, bool)`, `Checked`, `pos, con` | resets after resolution |
| Decisions mixed with threads and locks | host worker pool: one `Mutex<PoolState>` of about 20 fields | 686283493, 088f7d685, B1 (open) |
| Laws with no test | types under `i fmt`, output across processes, IR passes keep validity; no proptest | 3107c821d, 9168c6547 (order) |
| Panics on paths that a user's program reaches | about 300 `unwrap`/`expect`/`panic!`/`unreachable!` in the core crates | c1a3a58c0 (exit 101) |

## Work items

Each is a PR to main that changes no output: the spec suite, the whole
review corpus and the library tests give the same output, byte for byte,
and the G6 budgets stay green. Items 1 to 8 are in files the open PRs do
not touch much, and may start now; items 9 to 14 wait for the open
compiler PRs.

| # | Item | Closes |
|---|---|---|
| 1 | Every walk covers every kind of node: `refs` goes, `order::references` is used; no `_ =>` in a walk; `binding_types` has `Quote` captures, `visit_expr_mut` the `Stmt::Bind` pattern | a forgotten kind |
| 2 | One `hir::reachable(program, roots, stop)` in place of four | sets that do not agree |
| 3 | No global state that changes: a `ResourceHost` for each `HostImports`; `syn3_facts` as a parameter; `NEXT_SNAPSHOT` in the session | state from run to run |
| 4 | Options as types: `CheckOptions` with enums in place of `(bool, bool)` and the resets; `Checked` an enum; macro resolvers given at construction | half-made states |
| 5 | Law tests: types the same after `i fmt` over the corpus; the same Wasm from two processes and with modules in reverse order; IR passes keep validity; proptest for print and parse | — (the record of the laws) |
| 6 | `typed_macro::apply` stops cloning each subtree, and returns at once with no expansions | O(n·depth) work on every check |
| 7 | A read-only AST visitor (`walk::Visit` over `&`), so no tree is cloned to be read | 14 clones to walk |
| 8 | A `decide` core for the worker pool: choosing a job, finishing one and finding a deadlock are pure functions of `PoolState` with tests; the env is read once | the class of B1 |
| 9 | HIR has its own `BinOp` with no `Pipe` | `unreachable!` arms |
| 10 | `Pre` facts keyed by an index from the pre-pass, not by address | "the tree must not move" |
| 11 | Expansion gives back its made sources in `Expanded`, not by `set_text` on its input | the LSP's clone of the graph |
| 12 | Typed-macro substitution as a phase that gives a new value, in place of `apply`/`restore` | order of calls; `Program` clone |
| 13 | The identity of an expression: first a `SiteKey` newtype with one constructor, then an `ExprId` from resolution with the 28 maps keyed by it | the class of B30 |
| 14 | Placement of site stores is an IR pass before the emitter, not a part of printing | the emitter that runs until nothing changes |

## Gate G9

G9 is green when every check below runs in CI and passes. A check goes into
CI in the PR that closes its last gap, so a gap can not come back.

1. **Full walks.** `clippy::wildcard_enum_match_arm` is denied in each walk
   over the kinds of a node (a `#[deny]` on the function or module).
2. **No global state that changes.** `scripts/checks shape` fails on a
   `static` with interior mutability, `static mut` or `thread_local!` in the
   core crates and the host, other than the ones on its list, each with
   its reason (`trace.rs`, read-only caches).
3. **Total functions.** `clippy::unwrap_used`, `expect_used`, `panic` and
   `unreachable` are denied in `ilang-syntax`, `ilang-check`, `ilang-wasm`
   and `ilang-macro` outside tests. A place that keeps one has an
   `#[allow]` with the reason the type does not yet give, and
   `scripts/checks shape` fails when that count goes up.
4. **Laws.** The tests of item 5 run in CI.
5. **A `decide` core.** The worker pool's choices are tested as pure
   functions (item 8), and B1 is closed by it.
6. **Items 1 to 14 are done.**
