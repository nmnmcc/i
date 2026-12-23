# Roadmap of the standard library

The goal is that a program needs no other dependency for what most services are made of: data and its validation,
HTTP on both sides, a database, and the control of concurrent work. The measure is the pair of libraries that many
TypeScript projects now depend on alone, [Effect](https://github.com/Effect-TS/effect) and
[Drizzle](https://github.com/drizzle-team/drizzle-orm). The library takes their ideas, not their types: everything
here is data and functions of i.

## Principles

- **A concept of the language before a concept of the library.** Effects are needs, a layer is a function, a test
  double is a value, and an error is a nominal type in a union.
- **One description of data.** A schema is written once. JSON, the HTTP interface and its documentation, the database
  table, and the GraphQL type follow from it.
- **A macro only where a type has to come from syntax**, such as the type of a record from the list of its fields.
- **Nothing to install.** The library uses what comes with .NET and with the operating system.
- **Compiles ahead of time.** Every module publishes as a native executable without warnings, so no module depends on
  reflection or on code generated at run time. A test checks it.
- **Pay for what you use.** What a program does not mention is neither checked nor compiled.

## Plan

| Stage | Modules | Effect or Drizzle | State |
|---|---|---|---|
| Effects | `console`, `files`, `clock`, `random`, `process`, `log`, `ensure` | Effect, Layer, Scope | done |
| Data | `syntax`, `json`, `schema`, `regex`; then `time`, `encoding`, `paths` | Schema, DateTime, Encoding, Path | in progress |
| Control | `schedules`, `tasks`, `queues`, `config` | Schedule, Fiber, Queue, Config | planned |
| Network | `http`, `server`, `api` | HttpClient, HttpServer, HttpApi, OpenAPI | planned |
| Database | `sql` with SQLite, `orm`, migrations | Drizzle | planned |
| Graphs | `graphql` | GraphQL | planned |
| Tools | `i test`, `args` | Vitest, CLI | planned |

A stage is done when its modules have tests, an example project uses them, and their documentation is written.
