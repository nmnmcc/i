# pm: the package manager

The package manager of i, and the first large program that is written in i. The command line `i` runs it for the
commands of packages, and the build of the toolchain compiles it with the compiler that it has just built.
[`DESIGN.md`](../../DESIGN.md#packages-from-elsewhere) says why it works as it does.

```console
$ i add github.com/someone/i-colors@~1.2    # a package of a git repository
$ i add ../shapes                           # a package in a directory
$ i add postgresql                          # a package of the toolchain
$ i remove colors                           # take a dependency out of i.toml
$ i update                                  # the newest versions that i.toml allows
$ i list                                    # every package that the build takes, and from where
$ i why shapes                              # which dependencies bring a package in
$ i lock                                    # choose versions, record them in i.lock, and fetch them
$ i fetch                                   # fetch what i.lock records, such as before a build without a network
$ i upgrade                                 # the latest version of i, if the installer installed this one
```

`add`, `remove`, and `update` work on the project in the current directory, or that of `--project`, and lock it. Where
it cannot be locked, `i.toml` stays as it was, and the message says why. A build, `i check`, `i test`, and the editor
fetch what the lock records and the cache lacks. They never change `i.toml` or `i.lock`: where the manifest asks for
something that the lock does not have, they say to run `i lock`. git needs your settings for SSH keys and credentials;
it never asks for a password.

## What `i add` writes

| Given | Written to `[dependencies]` |
|---|---|
| `name@range` of a dependency of a repository | the range, for the same repository |
| `host/path`, `https://...`, or `git@host:path` | `{ git = "...", version = "^1.2.0" }`, its newest release |
| `url@range` | `{ git = "...", version = "range" }` |
| `url@commit`, or a repository without a release | `{ git = "...", commit = "..." }` |
| `./path` or `../path` | `{ path = "..." }` |
| `jose`, `mysql`, `otel`, or `postgresql` | `{ toolchain = true }` |

The name of a dependency of a repository or a directory is that of its `i.toml`; `--directory` names a package in a
directory of a repository. The tag of a release in that directory has the directory as its prefix, as in `shapes/v1.2.3`.

## Dependencies from git repositories

```toml
[dependencies]
colors = { git = "https://github.com/someone/i-colors", version = "^1.2.0" }
shapes = { git = "git@example.com:team/monorepo.git", directory = "shapes", version = "~0.3.0" }
unreleased = { git = "https://example.com/fix", commit = "0123456789abcdef0123456789abcdef01234567" }

[overrides]    # of the program only: what it takes instead, wherever a package asks
colors = { path = "../colors" }
```

- A release is a tag `v1.2.3`, or `shapes/v0.3.1` for the package in the directory `shapes`.
- A version is a range as npm writes it: `^1.2.0`, `~1.2`, `1.2.x`, `>=1.0.0 <1.5.0`, `1.x || 2.x`, or an exact
  version. [`tests/ranges.txt`](../../tests/ranges.txt) has what each takes.
- The build takes one version of each package: the version that the lock has, while every range takes it, and else the
  newest that every range takes. A newer version that conflicts makes the search try an older one. It goes back only to
  the choices that took part in the conflict, so a conflict does not try every combination of the other packages.
- The lock keeps its commit even where the tag has moved or is gone.
- A package can depend by path only on packages in its own directory. A call of `@` in it reads only its files.

## The lock and the cache

`i.lock` records each package with its repository, commit, and the SHA-256 of its files. Commit it with the project.

The files of a package are those that git stores, without symbolic links and submodules, and a package whose files some
systems cannot hold, such as `con.i` on Windows, is refused. A download that does not have the hash of the lock is
refused. The cache is `.i/packages` in the home directory, or the directory of the variable `I_PACKAGES`, an absolute
path, and every project shares it.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the commands: procedures of `std/rpc`, from which `std/rpc/cli` makes the command line |
| [`commands/locking`](src/commands/locking.i) | `lock` and `fetch`, and what a program asks of repositories |
| [`commands/editing`](src/commands/editing.i) | `add`, `remove`, and `update` |
| [`commands/editing/dependencies`](src/commands/editing/dependencies.i) | the changes of `i.toml` and the lock that they make |
| [`commands/listing`](src/commands/listing.i) | `list` and `why` |
| [`commands/listing/graphs`](src/commands/listing/graphs.i) | the packages of a build, and what takes each of them |
| [`commands/upgrading`](src/commands/upgrading.i) | `upgrade`, of the i that the installer installed |
| [`commands/upgrading/installations`](src/commands/upgrading/installations.i) | a release, installed by the installer of the latest one |
| [`specs`](src/specs.i) | what `i add` takes |
| [`edits`](src/edits.i) | changes of `i.toml` that keep its comments and layout |
| [`resolution`](src/resolution.i) | which version of each package a build takes |
| [`repositories`](src/repositories.i) | releases and files of git repositories, and the cache; a service |
| [`repositories/package_files`](src/repositories/package_files.i) | which files a package can have, and their hash |
| [`manifests`](src/manifests.i) | the parts of `i.toml` that the package manager needs |
| [`locks`](src/locks.i) | `i.lock` |
| [`versions`](src/versions.i) | versions, and the ranges of npm |
| [`refusals`](src/refusals.i) | why a command refuses |

`i test tools/pm` runs the module tests. They use test doubles for Git and the release server.
[`tests/packages.py`](../../tests/packages.py) builds local repositories and runs the commands against them.
Neither test suite needs the network.
