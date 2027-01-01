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

## Conventions

These packages follow the [style guide](../style/README.md), as all i code of this repository does. For a package of
the toolchain, see in particular its decisions about [services](../style/decisions.md#modules-with-a-service),
[failures](../style/decisions.md#failures-and-panics), and [external functions](../style/decisions.md#external-functions).

## Checking

Check a package by itself with `i check pkgs/std`. It reports every error that a program could run into, including
names that are never used. Run its tests, which are the modules whose names end with `_test`, with `i test pkgs/std`.
The build leaves the tests out of the toolchain. The tests of the databases are skipped unless environment variables
name servers for them; the job `databases` of the [workflow](../.github/workflows/ci.yml) runs them.
