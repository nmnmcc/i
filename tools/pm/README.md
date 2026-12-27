# pm: the package manager

The package manager of i, and the first large program that is written in i. The command line `i` runs it for the
commands of packages, and the build of the toolchain compiles it with the compiler that it has just built.
[`DESIGN.md`](../../DESIGN.md#packages-from-elsewhere) says why it works as it does.

```console
$ i lock     # choose versions for what i.toml asks, record them in i.lock, and fetch them
$ i fetch    # fetch what i.lock records, such as before a build without a network
```

A build, `i check`, `i test`, and the editor fetch what the lock records and the cache lacks. They never change
`i.toml` or `i.lock`: where the manifest asks for something that the lock does not have, they say to run `i lock`. It
needs `git` on the path, with your settings for SSH keys and credentials; it never asks for a password.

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
- A package can depend by path only on packages in its own directory, which are a part of it, and name assemblies only
  there.

## The lock and the cache

`i.lock` records each package with its repository, commit, and the SHA-256 of its files; commit it with the project.
The files of a package are those that git stores, without symbolic links and submodules, and a package whose files some
systems cannot hold, such as `con.i` on Windows, is refused. A download that does not have the hash of the lock is
refused. The cache is `.i/packages` in the home directory, or the directory of the variable `I_PACKAGES`, an absolute
path, and every project shares it.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the commands: procedures of `std/rpc`, from which `std/rpc/cli` makes the command line |
| [`commands/locking`](src/commands/locking.i) | `lock` and `fetch`, and what a program asks of repositories |
| [`resolution`](src/resolution.i) | which version of each package a build takes |
| [`repositories`](src/repositories.i) | releases and files of git repositories, and the cache; a service |
| [`manifests`](src/manifests.i) | the parts of `i.toml` that the package manager needs |
| [`locks`](src/locks.i) | `i.lock` |
| [`versions`](src/versions.i) | versions, and the ranges of npm |
| [`refusals`](src/refusals.i) | why a command refuses |

`i test tools/pm` runs the tests of the modules, which give the resolver repositories of their own. The tests with real
repositories are in [`tests/I.Tests/PackageTests.fs`](../../tests/I.Tests/PackageTests.fs).
