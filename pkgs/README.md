# Packages of the toolchain

Each directory here is a package that comes with the toolchain. It is an ordinary project: an `i.toml` file, a
`README.md`, and modules under `src`. The build places the packages beside the compiler, and the project loader reads
them as it reads any other dependency.

| Package | Contents |
|---|---|
| [`std`](std) | the standard library |

The toolchain gives these packages no private mechanism. What they can do, a package of yours can do. Two rules of the
language name `std` [SPEC 3.14, 5.1]: every package depends on it and imports what `std/prelude` imports, and
`std/host` runs `main`.

Check a package by itself with `i check pkgs/std`. It reports every error that a program could run into, including
names that are never used. Run its tests, which are the modules whose names end with `_test`, with `i test pkgs/std`.
The build leaves the tests out of the toolchain.
