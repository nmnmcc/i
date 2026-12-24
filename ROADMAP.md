# Roadmap

The goal is a language whose toolchain and packages are enough for a serious program: nothing else to install, one way
to do each thing, and no half-finished part. The measure for the libraries is the pair that many TypeScript projects
now depend on alone, [Effect](https://github.com/Effect-TS/effect) and
[Drizzle](https://github.com/drizzle-team/drizzle-orm), and for the toolchain, that of Go. i takes their ideas, not
their types: everything is data and functions.

## Principles

- **A concept of the language before a concept of the library.** Effects are needs, a layer is a function, a test
  double is a value, and an error is a nominal type in a union.
- **One description of data.** A schema is written once. JSON, the HTTP interface and its documentation, the database
  table, and the GraphQL type follow from it.
- **A macro only where a type has to come from syntax**, such as the type of a record from the list of its fields.
- **Compiles ahead of time.** Every module publishes as a native executable without warnings, so no module depends on
  reflection or on code generated at run time. A test checks it.
- **Pay for what you use.** What a program does not mention is neither checked nor compiled.
- **Finished means finished.** A part is done when it handles its edge cases, has tests, is used by an example project,
  and is documented. Its known limits are listed below until they are gone.

## Done

The language with types as sets, inferred needs, macros, and foreign C# and F# regions; `i run`, `build`, `publish`,
`check`, `types`, `fmt`, and `lsp`; and `std` with effects, data, concurrency, HTTP on both sides, and SQLite with
typed queries.

## Next

The order is the order of dependence: each item is verified with the tools of the earlier ones.

### 1. Tests are part of the toolchain

`i test`, with the features of Go's `testing` and of `@effect/vitest`:

- A test is a value of `std/testing`, and the runner finds it by its type. Groups, tables, and shared resources are
  functions; a layer replaces hooks such as `beforeEach`.
- A test says what it needs, and a test double that is missing is a compile error. Tests get a virtual clock, a seeded
  random source, and a captured console unless they ask for the real ones.
- A failed assertion raises a failure, so that cleanup runs. Today `testing.equal` panics, which skips `ensure`.
- Virtual time advances when every task waits. Today `clock.fixed` adds up concurrent sleeps.
- Property tests that generate values from schemas and shrink failures; snapshots; benchmarks; coverage; filtering;
  timeouts; cached results; watch mode; and `--json` output for editors and agents.

### 2. The editor knows every name

Hover, go to definition, references, rename, completion, and document symbols at every place where a name is written,
including imports, labels, types, patterns, `std`, and foreign regions, and code lenses that run tests.

### 3. Databases beyond SQLite

- A query is a fragment of text and values. A dialect is a value that says how one database writes it. A driver runs
  statements on one connection. Sessions, transactions, and migrations are written once, in i.
- SQLite, PostgreSQL, and MySQL, each driver in a package of its own, tested against real servers.
- Migrations with names and checksums that hold a lock while they run, and a comparison of tables with the database
  that never guesses a rename. Today only the number of steps is compared.
- Nested transactions of concurrent tasks must not mix their savepoints. Today they can.
- The query features that Drizzle users rely on: aggregates and grouping, `returning`, upsert, subqueries, set
  operations, common table expressions, row locks, streaming, and relations.

### 4. One description of a procedure, many protocols

A procedure is data: its name, input, output, errors, and whether it streams. Each protocol is a function from a list
of handlers to a server, and each client is a layer:

- HTTP with OpenAPI, and calls of i to i;
- JSON-RPC 2.0;
- the Model Context Protocol, revision 2026-07-28;
- GraphQL, with queries, mutations, subscriptions, introspection, and batched loading of nested values;
- gRPC with Protocol Buffers.

## Known limits

- Checking nested type aliases takes exponential time: 0.3 s at depth 8, 7.8 s at depth 16.
- `show` of a map or a set writes the nodes of its tree.
- A labeled constructor that is called by position gets a weak diagnostic.
- A task is a thread, which bounds how many run at once.
