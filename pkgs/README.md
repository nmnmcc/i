# Packages of the toolchain

Each directory here is a package that comes with the toolchain. It is an ordinary project: an `i.toml` file, a
`README.md`, and modules under `src`. The build places the packages beside the compiler, and the project loader reads
them as it reads any other dependency.

| Package | Contents |
|---|---|
| [`std`](std) | the standard library |
| [`postgresql`](postgresql) | the driver of PostgreSQL |
| [`mysql`](mysql) | the driver of MySQL and MariaDB |
| [`jose`](jose) | signed tokens (JWT) |
| [`otel`](otel) | spans, measurements, and messages sent to a collector of OpenTelemetry |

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

## Failures

Ask of every parameter whether its value can come from a user, a file, or the network. If it can, a function that refuses
it raises `#Fail` with a nominal type that says what is wrong. `panic` is for mistakes in the program that calls, such as
a size that is not positive, because it stops the whole program.

## Regions

- Take an array that the region only reads as `ImmutableArray<T>`, and return a new one with
  `ImmutableCollectionsMarshal.AsImmutableArray`. i and .NET then share both, except where the elements have a type of
  their own in .NET, as those of `Array[Int]` do [SPEC 6.2].
- Return a union, such as `Option<T>` or one that the region declares. Do not take one function for each outcome.
- Take a function that can wait as a parameter, and not in a field of a struct: a delegate in a field returns no task, so
  it holds its thread.

## Other types

A module exports the constructor of a type if the keys of its values are meant for others, as in `#Task(..)`, whose keys
are `join` and `cancel`. If only the module may know what is in a value, it exports the type alone, as
`std/collections/maps` does with `#Map`, and defines `to_source`, so that `show` writes something that others can read
[SPEC 5.8].

## Checking

Check a package by itself with `i check pkgs/std`. It reports every error that a program could run into, including
names that are never used. Run its tests, which are the modules whose names end with `_test`, with `i test pkgs/std`.
The build leaves the tests out of the toolchain. The tests of the databases are skipped unless environment variables
name servers for them; the job `databases` of the [workflow](../.github/workflows/ci.yml) runs them.
