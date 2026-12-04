# Testing the checker

Run the existing gates through the shared heavy slot in redesign worktrees:

```sh
ILANG_BROWSER_PORT=4187 /home/agent/Programming/i/.rd/cache/heavy direnv exec /home/agent/Programming/i ./scripts/checks
```

The spec suite remains the language/runtime runner (`cargo test -p ilang-cli
--test spec --locked`). It checks both optimization levels and stop/output
headers. Checker fixtures remain the source of shown-type and diagnostic
baselines. `tests/review` adds provenance and explicit known defects to projects
recovered from temporary independent reviews. Its runner calls the same public
`check --types`, `test`, and `run` commands; it does not implement another host
or type checker. A missing expectation or empty selection is an error.

Valid review modules take part in the existing formatter properties. Only
parser-negative bytes live in each project's `.invalid` directory, because the
formatter's fixed skip baseline is outside this track's ownership. The corpus
runner materializes those bytes in an ignored `.work` directory for the public
CLI. The existing `check-snippets` still scans and asserts their exact parser
diagnostics; no parser-negative input is treated as a successful parse.

After the original type check, accepted packages run from a temporary copy with
one extra `test("qa_startup", () { () })`. This uses the existing test runner to exercise
top-level initialization (§2.5), including libraries that otherwise run zero
tests. Original mains and tests still run; the shown-type baseline comes from
the original package. Dependencies keep their original absolute locations.

The corpus runner has tests of its own, `scripts/qa/corpus-test`. Run them,
with the other tests of the scripts, with `scripts/checks script-tests` (with
`I_BIN` set, or a `target/release/i`, for the ones that run `i`).

```sh
scripts/review-corpus run --filter review-t2
scripts/test-generation --mode short
scripts/test-generation --mode long --seed 412 --count 180 --output generation.json
scripts/test-generation --mode long --count 1 --models --mpfr-python /path/to/venv/bin/python --output models.json
```

Generated tests combine the T1 finite-domain model, literal/value-type/guard
interactions, T2 alias dependencies, and K4's equal-argument service family.
They bound each checker/run child, compare O0/O2 outputs, permute only pure
declarations, and remove a redundant helper annotation. They never permute
clauses or effectful initializers: spec §2.5 gives those a meaningful order.
Finite coverage counts only unguarded rows (§7.4); execution uses the first
matching row (§6.12). Literal/value sets follow §§4.2–4.3. A difference caused by
removing an expected type is not universally a bug (§4.8); the chosen helper
annotation has no such role. Failures preserve source, seed, model and observed
output under `tests/review/generated-failures`. Clause families are minimized
by deletion with model recomputation. Other families delete declarations while
preserving the failure diagnostics. These are explicit local minimality claims,
not proofs of the globally shortest counterexample.

Optional model replay runs the preserved T3, URI and MPFR models. Supply a
Python environment with gmpy2 2.3.2 (the original review used MPFR 4.2.2), keeping
the virtual-environment executable path. Historical output/import paths are
rewritten only in ignored lane scratch files. `--model-filter` selects a model;
`--model-timeout` controls its separate observation budget. The old forgetting
conflict model is an intentional failing witness to superseded rules. It must
still fail with its documented assertion; the newer BDD/demand models must pass.
These model checks do not validate an implemented record or float extension.

Captured outputs are observations, not semantic oracles. In particular,
agreement between O0 and O2 can preserve a shared checker defect. Requirements
are separate from `expected.json`, with source sentences, and known failures
must be promoted when their required result is achieved. The pre-W520 E0520
observations are retained in `baselines/pre-w520.json`; the active baseline
uses W0503. `UPDATE=1 scripts/review-corpus audit-w520` checks every marked
location and shown type against spec §6.9. Future record cases remain
held for T3 rather than becoming passing parser-error tests.

Some review criteria predate §2.6.2's source/target split: they call for E0522
from untargeted checking. The current spec says untargeted success does not
promise that a target can run. The corpus therefore requires service failures
before entry execution, through source or target validation. An unrelated
E0505 rejection does not prove that the service obligation was retained.

Corpus observation budgets are resource caps, not performance promises. A
timeout preserves its partial raw output and compares only as a censored
outcome; it is not an exact diagnostic or a passing termination check. Checker
stress timeouts are explicit known failures. Runtime divergence and the slow
rational-model benchmark also retain their bounded observations. The generated
families themselves have finite witnesses and must finish their checks/runs.
Censored stress entries report later completion without an unexpected-pass
failure: crossing an observation budget is not a new numeric gate. When both
observations complete, their full outputs must still match.

A recorded output keeps every position in the case's own files, but a
position inside the standard library (`i/test:13:17`,
`stdlib/src/test.is:15:18`) keeps only its module or file: a case is about
its program, and a doc line added to the library must not change it. The
Rust tests that compare such a message use the same rule,
`test_project::without_library_positions`.

A budget limits the program, not the compiler. For `check` it is the
processor time of the whole `i check` (the checker is what it observes).
For `run` and `test` it is the processor time of the program after it is
built: the runner passes the budget in `I_RUN_CPU_LIMIT=<seconds>`, and
`i run` and `i test` set the process's CPU limit to the time already used
plus that budget once the program is built and compiled, so a program
past it stops with `SIGXCPU`, which the runner records as a timeout. This
variable is the runner's interface to `i`, not a user setting. The build
has only the wall-time backstop (six times the budget, at least 30 s). So
a phase does not time out because the build at `--opt 2` is slow, or
because the compiled-code cache is cold for a new `i`: a small program that
uses `i/task` takes about 10 s of processor time to build at `--opt 2` with
a cold cache, and 0.03 s to run (performance.md).

Regeneration is explicit and belongs in the final `Regenerate derived files`
commit. `UPDATE=1 scripts/review-corpus import` reimports review sources;
`UPDATE=1 scripts/review-corpus run` captures current outputs, and records in
`inventory.json` the new fingerprints of the case files it regenerated, so a
regeneration commit is whole with no second step. Review semantic
requirements independently before accepting a new output. Import keeps only
the review programs; review drivers, logs and compiler snapshots stay in git
history. Reimporting is a recovery tool, not part of normal CI.
`scripts/review-corpus integrity` (in CI: `scripts/checks corpus-integrity`)
checks every preserved source fingerprint and every link to the recorded
maintained revision without `/tmp`. A changed case file fails it until its
case is regenerated; `UPDATE=1 scripts/review-corpus integrity --refresh`
records the new fingerprints of the selected cases without running them. Both
fail if a program no longer has its file. A case is an entry of
`manifest.json`; every preserved program in `inventory.json` names one. Taking
a case out takes its inventory rows out too, or moves them to `excluded` with
the reason: every command that reads the corpus stops on a row whose case is
gone.

A change to a diagnostic message is a change to every expected diagnostic that
quotes it. The corpus, the `// expect` lines of the spec cases and the blessed
`.out` files are the contract: update them in the same commit, after reading
the new sentence. A message-only change that leaves the corpus expecting the
old text is not a test that can be made green by editing one line; the daily
CI run runs the corpus and reports the disagreement, so run
`./scripts/review-corpus run --binary "$I" --jobs 2` yourself before you push
such a change. Blessing output without reading it is how a wrong message
becomes the expected one.

Measure checker workloads separately from the runtime `scripts/bench`:

```sh
scripts/checker-bench --runs 5 --output baseline.json
scripts/checker-bench --binary /path/to/baseline --candidate /path/to/candidate --runs 5 --output interleaved.json
scripts/checker-bench --compare baseline.json candidate.json
scripts/checker-bench --summarize baseline.json --output summary.json
```

Use the coordinator's `.rd/cache/quiet` wrapper (it acquires all heavy slots)
for baseline/publication runs. Do not nest `quiet` inside `heavy`. The harness
records the actual command, compiler/binary hashes, complete source inputs,
wall/user/system CPU time, per-checker peak RSS, return status, output hashes and
load averages. Timings include startup, package load, parsing, inference and
type display; they are not isolated solver times. GNU time collects CPU/RSS
after exec, avoiding the Python parent's inherited memory high-water mark.
Wall time includes the measurement wrapper; raw GNU time CPU counters have
0.01-second resolution. Hardware instruction counts
are unavailable and recorded as null. No numeric gate is installed. Record
families are deferred until T3; its models are `tests/t3-*.py`.

Prior art read before implementation (paths under `.rd/ref`):

- `tsrs/bench/release.mjs`: `release`, `command`, `waitQuiet` — pinned inputs,
  preflight, repeated/interleaved measurements, raw data and visible noise.
- `tsrs/bench/runner.mjs`: `measureOne`, `metrics`, `hyperfineResults` — retain
  units, reject incomplete measurements, and distinguish collected counters
  from unavailable ones. The i comparison omits ratios for censored runs.
- `tsrs/tasks/determinism/src/runner/regressions.rs`: `selection`, `run` — reject
  empty selection, check the saved baseline, then vary schedules.
- `tsrs/notes/fuzz-derived-variance.md`: Generator, Findings, Verdict — retain
  counterexamples even after removing an optimization. Its old fuzzer was
  removed upstream; this lane does not claim to run it.
- `tsrs/docs/PORTING.md`: porting contract; `tsrs/docs/PORT_AUTOMATION.md`: freeze
  oracle hashes, keep failed work; `AGENTS.md`: Reproductions and Performance.
  i takes provenance and repeatability, with its spec as the oracle. TypeScript
  assignability/history, widening and reference behavior do not define i.
- `gleam/compiler-core/src/type_/tests.rs`: `assert_infer`,
  `assert_module_error` — readable source beside inferred types/full errors.
- `go/test/README.md`, `go/test/alias.go`, and
  `go/src/cmd/internal/testdir/testdir_test.go`: `errorCheck` — black-box
  regressions and error annotations, with normalized paths and explicit
  missing/unexpected diagnostics. i retains full diagnostics rather than regex
  matches, while reusing its existing CLI and test runner.
- `ghc/testsuite/driver/testlib.py`: `expect_broken`, unexpected-pass reporting;
  `tests/typecheck/should_fail/all.T` — named expected failures remain visible.
  i keeps the required result separately, rather than blessing an observed trap.

No reference implementation was edited, built, cloned or copied. The proposed
method follows `prior-art-compiler.md` findings 2–4 and working-method table.
The note was read at commit `3cc1def`: the ledger names it as landed but this
lane's starting redesign commit `1a8fee2` does not contain it.


K4 runtime fixtures now live only in `tests/review`. Requirements using
`types_contain` retain exact principal-scheme fragments independently of the
observed outputs. Entry-rejection requirements also invoke `run` at O0/O2
when source checking rejects, and require rejection before execution in all
three commands. This preserves the former CLI boundary assertions.

The one-time migration can be reconstructed with
`UPDATE=1 scripts/review-corpus migrate-k4`. It reads the pinned local K4 test
revision 9695b32a, formats complete programs, reuses identical permanent
projects and registers distinct runtime variants. The source-building function
from that pinned local test is the only historical code it calls; it does not
execute preserved independent-review drivers. `k4-migration.json` records all
103 old assertions and their 101 distinct permanent projects: 21 projects are
reused and 80 entry/annotation variants are added. Original review payloads
remain byte-for-byte intact for the integrity audit. The old K4 runners and
fixture copies are removed; generation and timing use the QA commands above.


For a targeted promotion, `run --case-list cases.json` selects a nonempty
JSON list of registered IDs and rejects missing IDs. With UPDATE=1,
`--keep-bounds` retains each saved observation budget; otherwise --timeout
sets the capture budget. An optional requirement `run_stdout` asserts exact
main output at both optimization levels, independently of expected.json.
Per-case actual.json files are ignored diagnostic scratch; committed
expected.json retains bounded observations, and the historical baseline
remains available at its recorded revision.


`UPDATE=1 scripts/review-corpus audit-k4` reconstructs the pre-K4 QA
observations from pinned revision d655684b, accounts for every changed case
and promotion, rejects unexplained changes outside the K4 reviews, and
records every benchmark row and changed output hash. It writes
k4-integration.json and a readable report with the full flipped-case list.
The semantic requirements remain the oracle; the audit does not turn
observed acceptance or equal optimization-level outputs into a requirement.

## Source comments

`scripts/doc-comments check` runs with the test suite and rejects comments that
point at the process instead of the code. A comment states a fact about the
code or the test; it does not tell the reader to go and read a plan, a stage, a
lane, a TODO or a rule identifier. That is why `TODO`/`FIXME`, stage/phase
wording, lane names such as `lane/...`, and a line that starts with a rule id
and a colon (`R5: ...`) are rejected.

Citing the specification is still allowed. The checker measures these forms:

| Comment | Result |
| --- | --- |
| `// R5: the final ran before the call returned` | rejected |
| `// The final ran before the call returned (R5).` | accepted |
| `// See §9.5 for the ordering.` | rejected |
| `// See spec.md for the ordering.` | rejected |
| `/// §9.5` inside a fenced rustdoc example | accepted |

So say the fact first and put the rule id in parentheses at the end, if at all:
"the final ran before the call returned (R5)." A section mark or a spec path in
a source comment is a reference; restate what the code does instead.

## Timing, order and concurrency tests

A test that asserts *when* something happens (a deadline, a cancellation, a
final running before a call returns), *in what order*, or *concurrently* has
two required runs before delivery:

- the test **N times in sequence** (at least 10);
- **M concurrent copies** of the same command over several rounds (for
  example 4 copies x 2 rounds).

Report both counts in the change. One green run is not evidence for this class
of test: `timeout_body_error_test` passed 20 sequential runs and failed one of
four when four copies ran at once, because the assertion depended on the
scheduler's turn order rather than on the behavior it meant to pin. The fix
was to make the test deterministic (a far deadline), not to widen the
assertion.

When a page or a doc comment says a case has no deterministic test and one is
added later, replace that note with the test's name in the same change. A "no
test yet" note expires; a pointer to the test does not.

The heavy binaries (`ilang-check --test library`, `--test spec`) run with
`--test-threads=1`: they are bounded by memory and by the machine, and
parallel cases on a small machine trade throughput for timeouts.
