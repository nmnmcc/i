# Notes for coding agents

This file is for AI coding agents working on i. `CLAUDE.md` is a link to it.
People should read the contributing pages of the site
([docs/content/docs/contributing](docs/content/docs/contributing)) and
[docs/development.md](docs/development.md). Everything here except
"Worktrees", "Fixing bugs" and the rule for Basic English comes from them, and
they are right when the two are different.

## Language

- All English that the project puts out is in **Basic English**: docs (the
  site, `docs/`, README), CLI help, error and warning messages, code comments,
  doc comments in `stdlib/` and `lib/`, commit messages and pull requests. Use
  short sentences and common words. Names of things (Rust, WebAssembly,
  Binaryen, Wasmtime) stay as they are.
- The name of the product is `The i Programming Language` when it is by itself
  (a title, the start of a sentence, a name field), `the i Programming
  Language` inside a sentence, and `i`, always in small letters, in all other
  places. `git grep -in 'i programming language'` may give only those two
  forms.
- The whole workflow is named CI. Its jobs are named by what they do:
  `build (…)`, `lint (…)`, `test (…)`, `run (…)`, `corpus (…)`, `docs (…)`.
  The way in on your machine is `scripts/checks`, and the smallest part that
  runs (one Cargo target, one shard) is a test set. One word is for one level
  only.
- A code comment is about the code. Say what is true, and give a rule only at
  the end, in brackets, as in `(R5)`. `scripts/doc-comments check` says which
  forms it takes.

## Commands

Get into the Devenv shell (`direnv allow`, or `devenv shell -- <command>`). It
has every tool, at fixed versions. A new checkout or worktree first needs
Binaryen: `git submodule update --init crates/ilang-binaryen/binaryen`.

| Command | What it does |
| --- | --- |
| `cargo build --release --locked -p ilang-cli` | Builds the release `i`, as CI does. |
| `cargo test -p <crate> --locked` | Tests for one crate, while working. |
| `cargo test -p ilang-cli --test spec --locked -- <basename>` | One spec case, at O0 and O2. |
| `cargo fmt --all -- --check` | Rust formatting. |
| `cargo clippy --workspace --all-targets --locked -- -D warnings` | Rust lint. |
| `"$I" fmt --check lib stdlib bench examples` | Formatting of the i sources. |
| `"$I" check --project stdlib` | Sees a language change that gets to the standard library. |
| `scripts/check-snippets` | Every snippet in every `.md` and `.mdx` file. |
| `./scripts/checks <part>` | One part of what CI runs: `rust-lint`, `rust-test`, `rust`, `snippets`, `doc-paths`, `i`, `js` or `editors`. With no part, it runs `rust`, `i`, `js` and `editors`. |

`I=target/release/i` is the name of a built CLI. The table in
[building and testing](docs/content/docs/contributing/building-and-testing.mdx)
says which checks a change needs. Make the checks wider to cover the level you
changed.

`ilang-check --test library` and `ilang-cli --test spec` keep all of the
library in memory (6.6 GB with one thread). Run them with
`-- --test-threads=1`, only one at a time on the machine (in all worktrees
together), and only when at least 12 GB is free (`free -g`).

## Worktrees

The main folder (the root of the repository) always stays on `main`. Never
switch its branch, and do not make commits there. Someone else may be working
in it.

For every piece of work, make a worktree in `.worktrees/` from an up-to-date
`main`, and do all the work, the commits and the push there:

```sh
git fetch origin
git worktree add -b <area>/<topic> .worktrees/<name> origin/main
cd .worktrees/<name>
git submodule update --init crates/ilang-binaryen/binaryen
direnv allow
```

- The `<name>` of the folder says in full what the work is, for example
  `.worktrees/retry-missed-rust-cache-restore`, not `.worktrees/fix`.
- The branch is `<area>/<topic>`, as in the history: `ci/cache-retry-45s`,
  `docs/platform-differences`, `fix/drop-tzdata-overlay`.
- `.worktrees/` is in `.gitignore`. Every worktree has its own `target/`.
  ccache keeps the built Binaryen for all of them, so only the first build is
  slow.
- When the work is done (the pull request is merged or closed, or the work is
  dropped), take the worktree away with `git worktree remove .worktrees/<name>`,
  then delete the local branch.

## How changes get in

- Never push to `main`. Make a branch, commit, push, and open a pull request
  into `main`.
- The first line of a commit is a sentence in Basic English that says what the
  change does, like the recent ones. Put an `area: ` before it (`ci:`,
  `check:`, `stdlib:`) when the change is all in one area.
- The one check that has to pass is `summary (required)`. It has to be green
  on the last commit of the pull request, from one complete run.
- The branch has to be up to date with `main` before it can be merged. Two
  green branches may still fail together, so merge `origin/main` in (or
  rebase), then run `"$I" check --project stdlib` again.
- Never put `[skip ci]` on the last commit of a pull request. It starts no run,
  but it stops the run that was going, and then the merged tree is never
  checked.
- A run that fails only with `HTTP error 418`, `ResourceExhausted` or
  `rate limit exceeded` is a fault of the servers, not of the change: run the
  job again. A FlakeHub `Cannot find netrc` or `Unauthenticated` is a missing
  key. Do not run it again; put the key right.
- Do not commit test reports, proofs or run logs. They go in the pull request,
  or stay in the git history.

## Rules for the change

- A language change starts with the words of the standard
  ([docs/spec.md](docs/spec.md)), then a new case next to a related one in
  `tests/spec/`, then the code. It also says what it does to `tests/review`.
- The corpus, the `// expect` lines of the spec cases and the `.out` files are
  the agreement. When the words of an error message change, every expected
  output with those words changes in the same commit, after you read the new
  words. Do not take new output as right without reading it.
- Files made again by a script (`UPDATE=1 scripts/review-corpus …`) go in a
  last commit of their own, `Regenerate derived files`.
- A test fixes what the code does, not the order in which tasks get their
  turn. When an assertion is dependent on that order, make the test give the
  same answer every time. Do not make the assertion looser.
- Do not change shard counts or `ci/costs.json` by hand. Make it new with
  `scripts/ci/refresh-costs --logs <dir>` (and `--sync-keys` after adding or
  taking away units).
- The release Linux binary is static, for musl. A symbol that only glibc has
  needs a `syscall` call or a separate arm for the target, and a new
  dependency that wants shared libraries has to be linked statically. Before
  and after a change to `flake.nix`,
  `nix build --dry-run .#packages.x86_64-linux.i` may list only `i`.
  See [docs/development.md](docs/development.md).

## Fixing bugs

To fix a bug is not to take care of the wrong state. It is to make that state
impossible.

Every line of guard code says "the system may get into this state". The right
question is: why is the system able to get into this state?

A bug says that your picture of the system and what the system does are not
the same. There are two ways to fix it:

| | Fix the sign | Fix the picture |
| --- | --- | --- |
| Question | What do we do when this happens? | Why is this able to happen? |
| Change | Add a condition, a flag, a retry or a wait | Take away a state, a source or a path |
| Number of states | Gets bigger | Gets smaller |
| Bugs of the same sort | Come back at another time | All go away together |
| Lines of code | More | Frequently fewer |

A fix of the sign keeps the wrong picture and gives it one more special case.
Special cases have effects on one another. That is why a system can have many
rounds of fixes and still have many bugs.

### Rules

1. **First make it happen again, then make the change.** First write a test that
   fails. If you are not able to write one, you do not yet see the bug. When the
   test passes, it is the record of the rule that has to keep true.
2. **Keep asking why, down to the structure.** Go on until the answer is "the
   system lets in a state that is not meant to be there". Make the fix at that
   level.
3. **Make wrong states impossible to write.**
   - Keep one source for one fact, and get all the rest from it. Do not keep
     copies in step.
   - Put one clear state machine in place of a group of flags that are
     dependent on one another.
   - With nothing to keep in step, nothing gets out of step.
4. **Make the fix at the level that has the rule.** When the cause is in a
   lower level, do not fix it in the caller. A fix in the caller only gives the
   trouble to the next caller.
5. **One bug is one sort of bug.** After the fix, look for the same form in
   other places. To fix only one place is to keep the others for later.
6. **Take away code when you are able to.** A good fix frequently has fewer
   lines than before. If the only fix adds code, be able to say why nothing may
   be taken away.
7. **Keep outside trouble in one place.** A cause that truly comes from outside
   (a fault of the platform, the way another library works) goes in one
   adapter, with a test that makes it happen and the condition for taking it
   away. Do not put it here and there in the rest of the code.
8. **Have a stop line.** When the third bug of the same sort comes in one place,
   or one fix needs guard code in more than two places, stop fixing. Go back and
   make the picture new.

### Common causes

| Cause | Sign | Fix |
| --- | --- | --- |
| One fact has more than one source | States do not agree and need to be kept in step | Keep one source; get the rest from it |
| The state has no clear structure | Flags come together in ways no one had in mind | A clear state machine, so wrong mixes are not possible to write |
| The order of time decides | Which event comes first decides the answer; waits or second checks are needed | Do the side effect after the state is fixed, or take away the need for an order |
| A side effect keeps state | After a stop or a cancel, it is left half way | Put the last state in first; the side effect only shows it |
| The rule is at the wrong level | Callers have patches everywhere | Put the rule back in the level that has it |
| More than one path does the same thing | When one path is fixed, the other one breaks | Make them one path |

### After every fix, check

- Is there a test that failed before the fix and passes after it?
- Are you able to say which cause in the table above it was?
- Did the fix make the number of states smaller, or bigger?
- Is the same form still in other places?
