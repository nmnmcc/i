# Release 1.0: target and order of work

State on 2026-11-24, against main `6a60cc291` (after #81). This file is the one
definition of "done" for 1.0. A work item that is not listed here does not
block 1.0. A change to this list is a commit to this file.

## What 1.0 promises

1.0 is a compatibility promise, not a feature list or a speed claim. After 1.0,
a correct program keeps compiling and keeps its documented behavior throughout
the major version (spec §2.7, [std-v3 §4.1](std-v3.md#41-marks-and-promises)).
Undocumented performance is not part of the promise.

The order of work follows from that. Things that cannot change after 1.0
without a major version come first: syntax, typing rules, the names, shapes
and errors of stable library items, and value representations that equality
can observe. The binary interface between a module and its host is not in the
promise (decision 16). Things that can change in a 1.x patch or minor come
last or after 1.0: speed, diagnostics wording, new modules and new functions.

## Decisions

Each decision is marked **default**. The owner can replace a default by
editing this section. Work starts on the defaults.

1. **Stable library set (default).** Only these modules are `stable` in 1.0:
   `option`, `result`, `order`, `pair`, `bool`, `list`, `int`, `float`,
   `string`, `bit_array`, `json`, `fail`. Every other shipped module is
   released in 1.0 as `experimental` (std-v3 §4.1 allows this).
   `dict`, `set` and `sequence` stay experimental while their representation
   equality is reviewed.
2. **Tasks and HTTP are experimental (default).** `task`, `deferred`, `queue`,
   `semaphore`, `stream`, `http`, `fetch`, `net` and `tls` ship in 1.0 as
   `experimental`. Making them stable roughly doubles the library work and is
   1.x work.
3. **New std-v3 modules are deferred (default).** The modules in std-v3 §3
   that do not exist on main (`pubsub`, `latch`, `fiber_set`, `concurrent`,
   `test_clock`, `sink`, `bytes`, `unicode`, `decimal`, `config`,
   `http_client`, `http_server`, `terminal`, `cause`, `metric`, `trace`,
   `cache`, `batch`, `kv`, `test_services`) are not 1.0 work.
4. **Performance budgets (default).** The numbers in
   [Performance budgets](#performance-budgets) are the ones 1.0 is checked
   against. Work that does not move a number over its budget waits for 1.x.
5. **The platform does not give `Scope` to an entry (decided 2026-12-04).**
   The spec listed `Scope` as a platform service, but the compiler never gave
   it, and every program makes its own with `resource.scoped`. The spec drops
   it from the platform list. Giving it later is an addition, so 1.x may do it.
6. **The spec follows host-boundary phase A later (decided 2026-12-04).**
   Implicit services, `@import` and `"request"` fields are in the compiler,
   but not in the spec. One S1 row in spec-known-gaps.md tracks it. Phase E
   folds it in; if phase E is not in before the release candidate, the spec
   is brought to the compiler's state then. Until then G2 is not green.
7. **The target table is the compiler's (decided 2026-12-04).** The spec's
   table of host services per target follows `HOST_SERVICES` in
   `crates/ilang-check/src/platform.rs`: Stdio on js, Tls on nodejs, and
   `i/fetch.Fetch` on js and nodejs, with `i/fetch` an experimental module.
8. **The standard is made smaller before 1.0 (decided 2026-12-04).** Of the
   items in [spec-simplify.md](spec-simplify.md), these are taken: 1 (data
   has positions or labels, not both: closes B3), 2 (a rest pattern only
   after a constructor, with no name: closes B12a), 3 (a literal pattern has
   its literal type everywhere), 4 (`x : T` is an annotation where the
   pattern is fitted), 5 option (a) (alias patterns go, `T = v` stays),
   6 (a written need has each service once: closes KF2), 7 (one way to
   write a lone row variable), 8 (`..` may be anywhere in a need and in a
   service pattern, at most once there; provided data may have many
   spreads, because each has known keys and a key given twice is already
   an error) and 9 (a sum has at most one opaque member). Item 10 (a module name
   only from an alias or the path) is taken after W3 and before the release
   candidate, because after 1.0 it would need a new major version. A form
   that goes gets its own diagnostic that says what to write in its place.
   The parts of the standard that are not rules of programs (the layout of
   `i fmt`, the naming rules of the library, the commands, the SplitMix
   steps, the WASI adapter layouts) move to the contributing pages and the
   library's documents, so 1.0 does not promise them.
9. **T8/F2 is fixed by giving no known type from the part of a type that
   inference may make wider (decided 2026-12-04).** This is option 2 of
   consistency-audit.md A8: it rejects no program. Selection by known types
   (O6) stays.
10. **A template's names have the scope where the template is written
    (decided 2026-12-04).** Only a name that `make` builds reaches only the
    exported names of a module. A name in a template reaches every top-level
    name of the macro's own module, as with ordinary hygiene, so a macro's
    helpers need not be exported. B31 is not a bug under this rule; the
    standard says it in one sentence in §14.6.
11. **`&` stays the chain separator and the intersection (KG1, decided
    2026-12-04).** Expressions and types are separate grammars, so the two
    never meet. §6.12 says that a chain's type is the one it gives, not the
    intersection of its branch types; an annotation that writes a chain as an
    intersection gets its own diagnostic with a hint to write
    `{ B1 | B2 } -> { R1 | R2 }`.
12. **The members of a written sum are checked before they are merged (A7,
    decided 2026-12-04).** Two written members with one type constructor
    (`Wrap(Int) | Wrap(String)`) are a compile error at the definition, with
    a hint to give each its own labelled type. The same check makes two
    opaque members an error (decision 8, item 9). The `{ T }` sentence of §3
    goes, because merging already makes it true. T12 is a checker bug under
    either reading and is fixed on its own.
13. **For the stable modules, std-v3 §3 is the target and the spec follows
    (decided 2026-12-04).** Where a std-v3 §3 row of a stable module and a
    library clause of the spec differ, W3 does the std-v3 row and the spec's
    clause is changed to match. Error records follow one rule: a field is in
    the error only when every reason has it. So `IntError`, `FloatError` and
    `BitArrayError` are `(operation, input, reason)` with a closed reason sum,
    and a position (`offset` in text, `byte_offset` in bytes) is data of the
    reasons that have one (`BadDigit(offset = Int)`), not a field that
    `ZeroDivisor` would have to fill.
14. **A written `<A>` in an annotation is rigid, as §4.7 says (decided
    2026-12-04).** `f : <A>(A) -> A = (x) { 1 }` is an error: the annotation
    promises every `A`, and the body gives `Int`. The compiler accepts it
    today; this is a compiler fix, not a spec change. It breaks programs
    that make that wrong promise, so it is done before 1.0, with a count of
    what it rejects in the corpus first. The `<A>` written in a function's own
    head stays as §4.7 says (decision 9 covers T8/F2). Written row
    parameters (`<N>` used as `<- N`) are rigid as well (§4.6); that is a
    second PR, also before the release candidate, and B2's rule becomes a
    case of it.
15. **The code has "The shape of the code" in AGENTS.md before 1.0
    (decided 2026-12-04).** The owner put this in 1.0: the compiler, the
    runtime, the host and the tools, with local reasoning as the aim (a
    pure core with effects at the edge, `decide(state, event) -> (state,
    effects)` where state goes through time, the rule apart from the way it
    is run, total functions with errors as values, types that say what is
    known, laws as tests), not only the list of forms for the compiler. It
    starts on main after the open compiler PRs are in, so it does not fight
    them, and it changes no behavior: the spec suite, the review corpus and
    the library tests give the same output, byte for byte, before and after
    each PR, and G6 stays green. Gate G9 says when it is done; its checks are
    set from the audit of the code against that section, in
    [code-shape.md](code-shape.md).

16. **The host ABI is not in the 1.0 promise (decided 2026-12-05).** The
    binary interface of Appendix B (the `ilang:*` imports, the
    `ilang_resume:…` and `ilang_result:…` exports, the status codes, the
    worker transport) and the artifacts of `--target host` may change in a
    1.x minor version. What 1.0 promises at the edge is that a program built
    with `i build` for `native`, `nodejs`, `wasi` or `js` runs as documented;
    a host is given with i (`i run`, the native executable, the JavaScript
    SDK), not written against the raw interface. The reason: the standard
    Wasm forms for this interface are not done. The plan is to move to them
    when all three of these are true, and not before:
    1. the Component Model is 1.0;
    2. its canonical ABI for Wasm GC values is done in Wasmtime;
    3. shared-everything threads is at phase 4 and Wasmtime has it.

    Then `--target wasip3` makes a component: the split of functions that
    may suspend (`crates/ilang-wasm/src/control.rs`) maps to the callback
    form of async exports, the host services map to `wasi:*`, and the
    workers share one GC heap in place of the byte transport. Until then
    there is no partial move: WASI 0.3 gives concurrency on one thread, not
    more cores, and a bridge of shared linear memory would still need a host
    to start the threads.

## Gates

1.0 is released when every gate is green on one commit of main.

| # | Gate | Check |
|---|---|---|
| G1 | No known advisory in the shipped dependency closure | `release.yml` audit job green |
| G2 | No open S1 row in [spec-known-gaps.md](spec-known-gaps.md) | the file's S1 rows are all `fixed` or `not reproduced` |
| G3 | Every export of `stdlib` has a stability mark; stable items reach only stable items | the mark check in CI (std-v3 §4.3 step 1 and 3) |
| G4 | The stable set's breaking changes are done | the stable modules' std-v3 §3 rows are implemented; every changed head has a doc example |
| G5 | Interface baseline exists | `i interface --project stdlib --version 1.0.0` produces the 1.0 interface file; later releases compare against it |
| G6 | Performance budgets met | the table below, on the bench machine |
| G7 | Targets work | `examples/` build and run on native, nodejs and wasi; js runs the pure examples |
| G8 | Release dry run | `i publish 1.0.0 --dry-run --project stdlib` and a `v1.0.0-rc.N` tag through `release.yml` |
| G9 | The code has the shape of AGENTS.md (decision 15) | the six checks of [code-shape.md](code-shape.md#gate-g9), in CI |

## Performance budgets

Budgets are set from the last recorded measurements in
[performance.md](../performance.md) with headroom. A budget is a ceiling, not
a goal; staying under it needs no further work for 1.0.

| Measure | Last recorded | 1.0 budget |
|---|---:|---:|
| Peak RSS, `i test --project stdlib --opt 2` | 2.05 GiB | 4 GiB |
| Peak RSS, `i test --project stdlib --opt 0` | 1.35 GiB | 3 GiB |
| `list_sort`, 1M elements, `--opt 2`, instructions | 10.53 G (main, 2026-12-04) | 18.4 G |
| `equality`, `--opt 2`, instructions | 1.295 G (main, 2026-12-04) | 4.3 G |
| `dict_insert`, `--opt 2`, instructions | 4.212 G (main, 2026-12-04) | 5.6 G |
| Cold `i build` of `examples/hello`, `--opt 0`, native | ~1.0 s (2026-12-04, shared machine) | 2 s |
| Fixed cost of one accepted review corpus case at `--opt 0` (check, test, run) | ~1.9 s (2026-12-04, shared machine) | 3 s |

The three benchmark rows are counted in instructions, not seconds (decided
2026-12-04): a count does not change with the machine or its load, and on
one machine `dict_insert` was over its old 0.6 s budget on main itself. Each
budget keeps the headroom its row had in seconds. A count is the whole
`i test` process less a run that matches no test (the build), so the count
is of the benchmark alone; see performance.md, 2026-12-04. The two W1 rows
stay in seconds, as the median of 5 runs with the load given. Hosted CI
runners differ by about a third between models for the same binary
(performance.md, 2026-11-19), so their wall times are not budget evidence.

## Order of work

Each step is one or more small pull requests to main. No long-lived
integration branch: a module's change merges on its own.

| Step | Work | Gates | Estimate |
|---|---|---|---|
| W0 | Upgrade wasmtime `=50.0.0` to `=50.0.3` in the three crates; replace `rustls-pemfile` with `rustls-pki-types`' PEM reader | G1 | 1 day |
| W1 | CI feedback: build `i` and the test binaries once and hand them to the shards as artifacts; review corpus and the Nix workflow move to the daily schedule; measure the two missing budgets | — | 2–3 days |
| W2 | Stability marks on every module, using decisions 1–2; CI check for missing or contradictory marks and for stable items that reach experimental ones | G3 | 1–2 days |
| W3 | Breaking changes for the stable set, one module per PR, in the order `fail`, `option`/`result`/`order`/`pair`/`bool`, `list`, `int`/`float`, `string`/`bit_array`, `json` | G4 | 1–2 weeks |
| W4 | S1 rows of spec-known-gaps (B1a, B2, and any S1 found later) | G2 | 1 week, in parallel with W3 |
| W5 | `i interface` as a read-only package command over the existing comparator in `crates/ilang-cli/src/commands/package.rs` | G5 | 2–3 days |
| W6 | Check the budgets; work only on a measure that is over budget | G6 | depends on W1 |
| W7 | Target matrix on `examples/`, release candidate, migration notes from 0.x | G7, G8 | 2–3 days |
| W8 | Refactor the code to "The shape of the code", one rule and one crate per PR, with no change of output; add each rule's check to CI when its last gap is closed ([code-shape.md](code-shape.md)) | G9 | 2–3 weeks; items 1–8 in parallel with the merges |

## Not 1.0 work

- New modules (decision 3) and new functions in existing modules.
- A WASI 0.3 component target and a new host ABI (decision 16).
- S3 and S4 rows of spec-known-gaps.
- Performance work on a measure under its budget.
- The std-v3 behavior notes file and the generated API list beyond what G3
  and G5 need.
