# Development environment

Use Nix and Devenv 2.4.0. Fetch the Binaryen sources once, then enter the
shell (or let direnv do it with the `.envrc`):

```sh
git submodule update --init crates/ilang-binaryen/binaryen
devenv shell
```

`devenv.yaml` and `devenv.lock` pin the Nix inputs, and `rust-toolchain.toml`
pins Rust 1.99.1 with rustfmt, Clippy, rust-src, and rust-analyzer, which
rust-overlay puts together from the archives of rust-lang.org. The shell also
has Node.js, Python 3, CMake, Wasmtime, wasm-tools, and the Playwright browsers
that match `package-lock.json`, from nixpkgs. These come prebuilt from the Nix
binary cache, so entering the shell compiles nothing. `devenv info` lists them
with their versions.

## Build and test

The workspace is built and tested with Cargo:

```sh
cargo build
cargo test -p ilang-wasm
cargo run --bin i -- test --project stdlib
```

The workspace builds the `i` command, the code generator, the Wasmtime host,
and Binaryen. Binaryen is the git submodule `crates/ilang-binaryen/binaryen`,
built from source with CMake and linked into `i` as a library, so users need
nothing else installed. Its first build takes a few minutes; later builds
reuse it.

### Keep the binary cache

nixpkgs is used unmodified. An overlay that replaces a package changes the
derivation hash of everything above it, so the official cache has none of those
paths and every platform builds them from source. Nothing fails; it is simply
hours instead of minutes.

Measured in 2026-11, when `tzdata` was replaced to get past one clock-reading
check of its own test suite:

| | with the overlay | without it |
| --- | --- | --- |
| `llvm`, `clang-wrapper`, `openssl`, `python3`, `tzdata` on cache.nixos.org | 404 | 200 |
| `build (x86_64-linux)` | 4 h+, cut | **24m46s** |
| `build (aarch64-linux)` | 6 h, cut | **20m59s** |
| `build (aarch64-darwin)` | 6 h, cut, never reached `i` | minutes |

The ~20 minutes that remain are Binaryen and an LTO link on a 4-core runner,
which is the real cost of a build.

Check before and after touching `flake.nix`:

```sh
nix build --dry-run .#packages.x86_64-linux.i
```

It must list `i` alone. Anything else is a dependency that is no longer
substitutable — the same question for one path is
`nix path-info --store https://cache.nixos.org <path>`, which answers 200 when
cached and 404 when not. Prefer bumping nixpkgs to patching a package here, and
do not replace a whole package to satisfy one check.

## Compile time

Compile time is a part of the product for the people who work on it. A
pull request that goes over the compile-time budget fails, as one that
fails a test does. `./scripts/checks budget` (it runs `scripts/budget`)
times three debug builds of the whole workspace:

| Build | Budget on the CI runner |
| --- | ---: |
| Clean build of the Rust code (Binaryen is built first, not timed) | 1200 s |
| Build after a change to `crates/ilang-cli` | 120 s |
| Build after a change to `crates/ilang-syntax` | 300 s |

The budgets are for the CI runner (`ubuntu-24.04`, 4 cores), which runs
without debug information and without incremental builds; they are the
times measured there, with headroom. CI runs the check in the job
`build (compile-time budget)`, and keeps Cargo's report of the time of each
crate as the artifact `cargo-timings`. On your machine the times are
different; compare a change with `main` on the same machine, not with the
table. `BUDGET_CLEAN`, `BUDGET_LEAF` and `BUDGET_LOW` give other budgets.

When a change makes a build slower, find the cost before you change the
budget:

- `cargo build --timings` writes `target/cargo-timings/cargo-timing.html`,
  with the time of each crate and what was waiting for it.
- `cargo tree -d` lists the crates that are in the build in two versions.
- `cargo llvm-lines -p <crate> --lib` (in the Devenv shell) lists the
  functions that give the most LLVM code, most of the time generic
  functions that are made again for each type.

Most of the compile time comes from how the code is written:

- **Generic functions do not spread.** Make the generic function a small
  one that calls a function that is not generic (the inner-function form):

  ```rust
  pub fn read(path: impl AsRef<Path>) -> Result<Source> {
      fn inner(path: &Path) -> Result<Source> { /* the real work */ }
      inner(path.as_ref())
  }
  ```

- **`dyn Trait` at the edge of a crate.** Do not take a type parameter
  through the whole program when one trait object is enough.
- **Few procedural macros.** Derive `serde` traits only on types that really
  go to or come from text or bytes.
- **No code generation in `build.rs`** when the output can be a committed
  file. The two build scripts of the workspace build C++ (Binaryen) and the
  native runner, which are not code we are able to commit.

## Checks

`devenv test` runs `scripts/checks`, the local entry to what CI runs. It has
four independent parts:

- `rust`: the Rust formatting, Clippy, the snippet checks, and the workspace
  tests (`rust-lint` and `rust-test` run the two halves).
- `i`: builds the release `i`, checks the formatting of the i sources
  (`i fmt --check lib stdlib bench examples`), runs the tests of `stdlib`,
  `examples/hello`, and `bench` with `i test` at `--opt 0` and `--opt 2`,
  and runs `scripts/wasi-smoke` (WASI-target builds in Wasmtime and in Node's
  `node:wasi`), the review corpus, and the generated programs.
- `js`: the tests of the JavaScript SDK, and the browser tests in Chromium,
  Firefox, and WebKit. The browsers come from Nix; npm does not download them.
- `editors`: the VS Code extension tests, the tree-sitter grammar tests, and
  a build of the Zed extension.

`./scripts/checks rust` runs one part. CI (`.github/workflows/ci.yml`) runs
the parts as parallel jobs, each in the Devenv shell, with Devenv installed
from nixpkgs and the Cargo output kept between runs.

CI runs Nix with `fallback = false` (the `extra-conf` of the installer in every
job). With the default, a substituter that answers 418 or is rate limited stops
serving paths, Nix builds the whole closure from source, and the run dies much
later in an unrelated place; `fallback = false` fails on the substituter error
itself, which is what `scripts/ci/retry-on` is there to retry. A job that must
build a path from source passes `--fallback` to that command and says why.
Local development keeps the default: a cold store is normal there.
 Each job is named by what
it runs: `build (…)`, `lint (…)`, `test (…)`, `run (…)`, `corpus (…)`, and
`docs (…)`.

`scripts/checks` reads these variables, which CI sets for its shards:

- `CHECKS_TEST_GROUP` splits `rust-test`. With `targets`, it runs exactly
  the Cargo targets in `CHECKS_TEST_TARGETS`, a list of `<crate>:<target>`
  (crate `ilang-check` or `ilang-cli`; target `lib`, `bin`, `doc`, or the
  name of a file of the crate's `tests/`), one `cargo test --no-fail-fast`
  per crate in the order given; an unknown crate or an empty list stops it
  with exit status 2. The hand-written groups (`check-heavy`, `check`,
  `spec`, `spec-K/N`, `cli-heavy`, `cli`, `rest`) still work.
- `CHECKS_SHARD=K/N` makes the `i` part run shard K of N of the review
  corpus (`scripts/review-corpus run --shard K/N --jobs 4`) instead of the
  whole corpus; `CHECKS_SKIP_CORPUS=1` leaves the corpus out.
- `CHECKS_I_BINARY` gives the `i` part a built `i` instead of building one.
- `CHECKS_TEST_BINARIES=1` makes `rust-test` (groups `targets` and
  `spec-K/N`) run the test binaries that `scripts/ci/test-binaries build`
  put in an archive, unpacked at the root of the checkout, and compile
  nothing. The doc tests are not binaries, so they run in that build.
- `CHECKS_BUDGET` is the budget of one shard in seconds, for the shard
  tooling; it defaults to 270.

### CI on pull requests and on main

Every push to main runs the full gate, but for the review corpus. A pull request runs the same gate except for the jobs whose inputs did not change (Rust, docs, editors); the run summary names what ran and what was skipped, and `summary (required)` fails if a planned job did not report. The review corpus (`corpus (…)`) and the
Nix workflow (`.github/workflows/nix.yml`) run once a day and when started
by hand, not on a pull request or a push: run the corpus yourself for a
change to a message or to what a program does
(`./scripts/review-corpus run --binary "$I" --jobs 2`). The Rust test shards
compile nothing: the job `build (test binaries)` builds every test binary
once (`scripts/ci/test-binaries`), and the shards run them. The wall time of
a run is in its job summary. When a run fails, open the first red job in the
summary and start there.

### Cost table

`ci/costs.json` holds the measured seconds of every unit of every set. The
planner reads it; a unit with no cost takes the set median, and the plan
prints those keys. To refresh it, run `scripts/ci/refresh-costs` on the CI
logs (it accepts log files or directories). A set that is missing entirely
stops the plan; a stale table only makes the shards less even, never less
correct, so do not edit shard counts by hand when the table ages.

Per-case timings (spec, the value-types recovery loop and the review corpus)
are collected by setting `CHECKS_TIMINGS` to a file path; the runs then write
one `{"key": ..., "seconds": ...}` line per case, and CI uploads the file as
an artifact. The variable is unset in normal runs and changes neither the
order nor the concurrency of the cases.

The slow sets are split into shards by `i-shard` (`crates/ilang-shard`), so
no shard list is written by hand. The units of a set (test targets, spec
cases, corpus cases, projects) are its sorted keys, and their costs come from
`ci/costs.json`; a unit without a cost takes the median of its set. The shard
count is `ceil(total / budget)`, raised one at a time while a shard without
an over-budget unit would still go over the budget, and the units are packed
longest first onto the least loaded shard (LPT). The plan prints every unit
that is over the budget on its own and every unit that took the median. A
stale table changes only how evenly the shards are loaded, never which units
run. Refresh it from CI logs with `scripts/ci/refresh-costs --logs <dir>`, and
with `--sync-keys` after adding or removing units.

Release archives are built with `./scripts/dev-release`; see
[release packaging](release.md).

The release workflow's cold path was **the Nix store closure, not `i`**, and
for a long time most of it was avoidable. `buildRustPackage` defaults
`auditable = true`; that pulls `cargo-auditable`, which nixpkgs builds with its
own **source-built rustc**, which builds **LLVM**:

```
i -> auditable-rust-minimal -> cargo-auditable -> rustc-wrapper -> rustc (source) -> llvm-23.1.3
```

`nix/i.nix` sets `auditable = false`: the closure drops from 1828 to 1583
derivations and contains no LLVM at all, and a cold build goes from hours to
minutes. The cost is that the binary no longer carries the `.dep-v0` section,
so `cargo audit` cannot read dependencies out of a published archive; the
lockfile audit at release time covers the same question for the source tree.
A pin change can still rebuild part of the closure from source — that is the
remaining, genuine part of the cold path — but it is no longer the norm.

A pull request that changes a build input (`nix/**`, the pins, a manifest, a
build script) builds and smokes the archive; one that only changes this
workflow or the docs reuses a cached archive, and with no cached archive it
skips with a `Release archive not verified` warning in the run summary and a
check annotation. The archive is always built and smoked on a tag.

The smoke runs in three places, and only one is really offline:

| where | how offline |
| --- | --- |
| container, `--network none` | **really offline — this is the gate's evidence** |
| Linux host | one source (`ILANG_GIT_URLS`) plus the version assertion; no network namespace (some runners refuse `unshare -n`) |
| macOS host | the same single source plus the assertion |

The library the smoke serves is tagged `stdlib-v999.999.999`, a version no
release would take (the package parser accepts only `X.Y.Z`), and the smoke
asserts that `i.toml` names that version; a broken redirect resolves the newest
real tag instead and the assertion fails loudly, instead of passing on the
released, older library.

## Platform differences

The release Linux binary is built for `<arch>-unknown-linux-musl` and linked
statically, by the same rule the native runner embedded in `i` already follows
(`nix/i.nix`, `crates/ilang-cli/build.rs`): the archive has to start on a
machine that has no Nix, so it must name no interpreter and no shared library.
musl is not glibc, and two places in the tree say so:

- `crates/ilang-binaryen/build.rs` links the C++ runtime from `libstdc++.a`
  on a musl target. A shared `libstdc++` would pull `libc.so` back into a
  static link.
- `crates/ilang-cli/src/commands/fmt.rs` calls `renameat2` through
  `libc::syscall`. musl does not export the glibc function.

So a glibc-only symbol needs a `syscall` call, or a target-specific arm; and a
new dependency that wants shared libraries has to be linked statically or the
archive stops being portable. `i build` output follows the same rule, which is
why its runner is built for musl on Linux.

The release workflow checks the result instead of trusting it: on Linux the
ELF must name no interpreter, no `NEEDED` entry and no RPATH, and the packaged
archive must `--version`, make, run and build a package inside a
`debian:stable-slim` container with no `/nix` (see the Linux steps of
`release.yml`). A change that breaks either stops the release.

`i new` names the newest published `stdlib-vX.Y.Z` tag. A compiler from `main`
can be newer than that tag, so a package made that way may not check until the
tag is published; tests and both release smoke steps build a tag from the
checkout's `stdlib/` instead (`scripts/dev-library-repo`, and the same recipe
inline in `release.yml`).

## Editor support

`i lsp` runs the language server (`crates/ilang-lsp`) on standard input and
output. Its answers come from `ilang_check::query`, and its formatting is
`ilang_syntax::format`, the formatter of `i fmt`. `editors/vscode` is the
VS Code extension: its README says how to build it and run its tests
(`npm test` checks the TextMate grammar against a snapshot of token scopes).

## Heavy test binaries

`ilang-check --test library` and `ilang-cli --test spec` keep the whole
library graph alive. Always run them with `-- --test-threads=1`, and run only
one at a time. Measured: `library` peaks at 6.6 GB single-threaded; the
default test threads multiply that by about 10 and the 16 GB CI runner then
runs on swap. CI pins `--test-threads=1` for both. Check `free -g` for at
least 12 GB available before starting one locally.
