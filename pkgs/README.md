# Packages of the toolchain

Each directory here is a package that comes with the toolchain. It is an ordinary project: an `i.toml` file, a
`README.md`, and modules under `src`. The build places the packages beside the compiler, and the project loader reads
them as it reads any other dependency.

| Package | Contents |
|---|---|
| [`std`](std) | the standard library |
| [`postgresql`](postgresql) | the driver of PostgreSQL |
| [`mysql`](mysql) | the driver of MySQL and MariaDB |

Every project has `std`. It asks for another one in its `i.toml`, as in `postgresql = { toolchain = true }`.

The toolchain gives these packages no private mechanism. What they can do, a package of yours can do. Two rules of the
language name `std` [SPEC 3.14, 5.1]: every package depends on it and imports what `std/prelude` imports, and
`std/host` runs `main`.

## Services

A module that has a service exports these:

1. its type with the constructor, as in `#Files(..)`, so that other modules can call its functions, each of which has a
   comment;
2. `live`, the service of the real world, where the work is done;
3. what a test uses in its place, such as `files.memory`;
4. functions that do more than one call of the service, such as `random.shuffle`.

There is no function that only passes a call on to the service. It would be a second way to do the same, and hide where
the work is done. The one that calls the service names it, as in `<- (files : #Files)`. The value is not called `files`,
because a function that forgot to name the service would then use the real files, unnoticed by the compiler.

## Other types

A module exports the constructor of a type if the keys of its values are meant for others, as in `#Task(..)`, whose keys are
`join` and `cancel`. If only the module may know what is in a value, it exports the type alone, as `std/maps` does with
`#Map`, and defines `to_source`, so that `show` writes something that others can read [SPEC 5.8].

## Checking

Check a package by itself with `i check pkgs/std`. It reports every error that a program could run into, including
names that are never used. Run its tests, which are the modules whose names end with `_test`, with `i test pkgs/std`.
The build leaves the tests out of the toolchain. The tests of the databases are skipped unless environment variables
name servers for them; the job `databases` of the [workflow](../.github/workflows/ci.yml) runs them.
