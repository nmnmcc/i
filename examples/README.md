# Examples

Each directory is a project: an `i.toml` file, modules under `src`, a `README.md` that explains it, and the output
that it prints in `expected.out`. Run one from the root of the repository:

```console
$ i run examples/tour
```

Read them in this order to learn the language:

| Project | It shows |
|---|---|
| [`tour`](tour) | data, functions, recursion, services, failures, and arrays |
| [`packages`](packages) | a program of several packages |
| [`coroutines`](coroutines) | a function that pauses and is resumed |
| [`macros`](macros) | functions that run at compile time, on syntax and on values |
| [`interop`](interop) | C declarations, callbacks and HTML regions |
| [`languages`](languages) | two languages that are written in i: one for state machines, and one for texts with values in them |

Then some programs of a few hundred lines:

| Project | It shows |
|---|---|
| [`regex`](regex) | a regular expression engine: parsing with patterns, sets |
| [`raytracer`](raytracer) | a ray tracer: nominal types, unions, random numbers as a service |
| [`virtual_machine`](virtual_machine) | a compiler and a stack machine: maps, lists, failures |
| [`type_inference`](type_inference) | Hindley-Milner type inference: a substitution and failures as services |
| [`lisp`](lisp) | a Lisp interpreter |
| [`changelog`](changelog) | other programs and files: release notes from the commits of Git |
| [`catalog`](catalog) | data described once: JSON in and out, schemas, time |
| [`dispatch`](dispatch) | concurrent workers, queues, retries, and settings |
| [`bookmarks`](bookmarks) | a web service and its client from one description |
| [`guestbook`](guestbook) | a web application for browsers: pages, forms, sessions, and a database |
| [`notes`](notes) | the same service over HTTP, JSON-RPC, GraphQL, gRPC, and the Model Context Protocol, with news for those who follow it |
| [`library`](library) | a database: tables with typed columns, migrations, transactions, and an HTTP interface over them |
| [`club`](club) | jobs that a database keeps and workers share, in SQLite, PostgreSQL, MySQL, or MariaDB |
| [`checkout`](checkout) | work in steps that goes on where it stopped, with a wait of a week |

The tests compile and run every project, and compare what it prints with `expected.out`. To write a new expected
output, run the tests with the environment variable `I_ACCEPT` set to `1`, and review the difference.
