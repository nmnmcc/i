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
- **Compile ahead of time.** Each program builds as a native executable. An operation that can be resolved
  from the types and bindings of the program belongs in the compiler.
- **Pay for what you use.** Compile reachable definitions. Keep unused code and data out of the executable.
- **Finished means finished.** A part is done when it handles its edge cases, has tests, is used by an example project,
  and is documented. Its known limits are listed below until they are gone.

## Done

The [compiler](compiler) checks i, expands macros and emits C. Clang builds the executable. The
[runtime](runtime) and the libraries that ship with i link statically. The [language server](tools/ilsp)
and [package manager](tools/pm) are separate programs written in i. The editor checks open
documents with the same compiler modules as the command line.

The [compiler](compiler/src/main.i) builds itself. Make starts from the [C seed](compiler/seed)
or a [compatible i executable](compiler/README.md#starting-with-an-existing-compiler) and builds
two generations from i sources. The second supplies the parser for macro evaluators and builds
the package manager and language server. `make reproduce` compares the generated C. The Nix
checks rebuild the toolchain with the seed directory excluded and compare the two installations.
Both builds can run the full suite. The [comparison tests](tests/frontend) check the
implementations on the same inputs,
including errors and incomplete programs.

A type is a set of values, so what can be said about sets can be written as a type: `A | B`, `A & B`, and `A - B`, and which
other keys a set has, as in `(name = String, ..)`. Every rule about types is one question, whether a set has a value, and a
branch leaves exactly what it does not take. `Data` is the type of the values that can be compared, shown, and written into
a program. `@` calls any function while the program compiles, also one that reads files, and what it has read is a part of
the program. A schema follows from a type that is written once. A typed definition with `@extern("symbol")` binds a C
function at compile time. It needs `#Foreign` unless the binding says `pure = #True()`. An adjacent C file can
provide the definition.

A macro can interpret a string and return syntax, as the [state machine and template examples](examples/languages)
show. The `#Compiler` service parses i code and maps the resulting syntax back to the arguments of the macro.

The tasks of a program run on all processors, or on as many as `I_PROCESSORS` says. A wait frees a processor to run
another task. The compiler inserts checks so a computation can yield or respond to cancellation. Resources and tasks
live in scopes, as in ZIO and Effect.
A panic stops the program after the cleanups. `queues.select` waits for several queues, and `clock.virtual` tests
the program without waiting for real time to pass.
If every task is waiting and no timer or I/O can wake one, the scheduler reports a deadlock.
A virtual clock can detect the same condition among its own tasks.

A test is a function exported by a module whose name ends in `_test`. Each test receives its own services.
`testing.property` tries values accepted by a schema and simplifies a failing case. `i test --update` writes
snapshots. `--bench` measures benchmarks, `--coverage` reports the statements that tests missed and `--watch`
reruns tests when inputs change. `--fresh` runs tests even when their results are cached.

`i lsp` provides diagnostics, completion, hover text, navigation, references and rename. The tests check
names throughout the repository and exercise the Language Server Protocol against a running server.

A procedure is data: its name, input, output, errors, and whether it streams. `std/rpc` describes it, and a protocol is
a function from a list of handlers to a server, and one that makes a client: `std/rpc/api` over HTTP with an OpenAPI
document, `std/rpc/json_rpc` with an OpenRPC document, `std/rpc/graphql`, `std/rpc/grpc` with Protocol Buffers, and
`std/rpc/mcp` for language models. All of them pass the steps of `protocols.verify`, and the last four were checked
against the conformance suite, the reference implementation, or a library of somebody else.

`std/sql` and `std/sql/orm` know no database: a driver runs statements on one connection, and a dialect is a value that
says how a database writes what differs. SQLite, PostgreSQL, MySQL, and MariaDB pass the same tests against real
servers, and the drivers publish as native code without warnings.

`std/system/commands` runs other programs, with streams for their input and output, and ends them, with the programs
that they have started, with the task or the scope that started them. `#Files` reads a file line by line, copies,
renames, tells what a path holds, removes a directory with its contents, makes temporary directories that last as long
as a scope, and reports changes, and all of it also works in memory.

`std/rpc/cli` makes the command line of a program from the procedures that it offers: the input of a procedure is the
arguments of a command, and from its schema follow the parser, the help, the messages about wrong arguments, and the
completions of bash, zsh, and fish.

The [package manager](tools/pm) resolves one version of each dependency from the toolchain, Git repositories
and local directories. `i add`, `i remove` and `i update` change `i.toml`. `i lock` and `i fetch` maintain `i.lock`
and the package cache. `i list` and `i why` show what a build uses. A compile-time call in a cached package can
read only files of that package.

A server knows who is asking. Passwords are kept as salted hashes, and it reads and sets cookies, lets the pages of other
sites call it where it allows them, signs and verifies tokens with `jose`, and remembers browsers in sessions, in memory
or a database. A procedure says in its description that it needs an authenticated caller, and every protocol carries the
caller to what answers it, which cannot be written without finding out who calls.

A program says what it is doing with the messages of `#Log` and the spans and measurements of `#Telemetry`, which follow
a request from one program to the next. The package `otel` sends them to a collector of OpenTelemetry.

Work outlives a program. `std/jobs` keeps jobs in the database until they are done, adds them at the times of a cron
schedule, and lets a job take steps that are not repeated and wait for days; `caches` keeps what a program computes.

The installer and `i upgrade` use releases for Linux (glibc and musl on x64 and ARM64) and macOS on Apple silicon.
Pushing a tag `v<version>` publishes a release once every platform has installed it. Nix builds the toolchain
from source. A flake runs i and builds projects with it, and a devenv module adds it to a shell.

The [style guide](style/README.md) says how i code is written. It is modeled on the Go Style Guide of Google, in three
documents of which the first governs the others, and the i code of the repository follows it. The tests compile and
format its examples, and check the doc comments of the modules.

## Next

**Large projects.** `i check` and the editor keep the types of valid modules, so a change to the body of one
function leads to a check of one module. `i run`, `i build` and `i test` still check every module, because the
emitter needs the types inside the bodies. Names are resolved and sources are parsed each time.

## Known limits

### Native toolchain

- The runtime uses POSIX descriptors, signals and process groups. Native Windows builds need a port of those
  operations. On Windows, use the Linux tools in WSL.
- Clang and the platform's C development files must be present to compile a program. A macOS executable
  uses the system libraries. A glibc build that can use the system resolver keeps the host libc. PostgreSQL,
  MySQL and MariaDB use external client libraries. See [linking](runtime/README.md#linking).
- A task running synchronous foreign code keeps its processor, unless the code uses `I_BLOCKING`. It must return or
  cooperate with the scheduler before cancellation can take effect. The editor runs macro expansions in a separate process
  with a time limit.
- One lock guards the scheduler, the queues, files, connections and databases. A file system or a statement of SQLite
  that takes long delays all tasks that need one of these, but not those that compute.
- A task with an active stack reserves virtual address space, and pages it touches count towards the process's memory
  use.

### Speed and size

Go is the standard: a program should not be slower in i than in Go, least of all with one processor. The numbers are
medians of at least five runs of release builds on an M5 Pro with 15 processors, unless an item names another computer.
Those of tasks on several processors come from a virtual machine with 16 processors of an EPYC Genoa, where programs
that have nothing to do with each other slow each other down as well. They have not been measured on the M5 Pro yet.

- Eight tasks that each compute `fib(33)` take 0.63 s with one processor of the virtual machine, 0.14 s with two, 0.07 s
  with four, and 0.04 to 0.06 s with 16. On the M5 Pro they took 0.28 s with one processor. The runtime on .NET, which
  used all processors, took 0.27 s there, and Go 1.27.4 takes 0.008 s.
- A server that answers each request with a short text answers 41,800 requests a second of 64 connections with one
  processor of the virtual machine, and that of Go 1.27.4 answers 40,300. A thousand more connections that do nothing
  change neither. With more processors, the server of i does not get faster, and that of Go answers about 70,000: one
  lock guards the scheduler and the connections together.
- Eight tasks that read the same tree take 1.6 times as long as one, and eight separate programs 1.3 to 2 times. But if a
  function passes the tree on in its last call, which is a jump, every visit counts a reference, and then eight tasks
  take 2.3 times as long as one.
- Counting for several processors and looking up the processor make the compiler 5% slower than before on the virtual
  machine. Calls, maps and records are not slower.
- Compared with Go 1.27.4 on the virtual machine, with one processor each: the best of five runs, in milliseconds. The
  remaining distance is what the next steps have to remove.

  | | i | Go |
  |---|---|---|
  | `fib(40)` | 400 | 583 |
  | Build a tree of 262,143 nodes, and read it 200 times | 299 | 241 |
  | Add one to 10,000 integers 2,000 times, with `arrays.map` | 39 | 28 |
  | Make 100,000 numbers into strings and sort these, 10 times | 233 | 219 |
  | Add 400,000 keys to a map | 202 | 43 |
  | Add 400,000 keys to a map and read them | 262 | 67 |

  The map of Go is a hash table. That of i keeps its keys in order, and an older version of it stays as it is.

- A function that is used as a value takes a reference to each argument, even if it only reads it. So does a C function,
  unless it is declared with `plain = #True()`.
- The cost of tasks in nanoseconds: `start` starts 10,000 tasks that do nothing and waits for them, `hand over` passes a
  value to another task and back, `share` has five tasks fill a queue that five others empty, and `tree` starts ten tasks
  that each start ten, down to 100,000. The numbers are from the time when all tasks ran on one processor.

  | | start | hand over | share | tree |
  |---|---|---|---|---|
  | i | 78 | 198 | 189 | 235 |
  | i on .NET, measured earlier | 220 | 800 | 210 | 530 |
  | Go 1.27.4 | 219 | 166 | 42 | 142 |

  Such short tasks gain nothing from more processors. On the virtual machine, the four take 150, 360, 340 and 830 with
  one processor, and 200, 400, 350 and 1,350 with 16.

- A program of one line takes 0.16 s with `i run`, and 0.43 s if nothing of it is in the cache. Its executable has
  138 KB. That of `examples/library`, which includes a web server and SQLite, has 7.9 MB.
- The first `i check` of a project takes 6 to 10% longer than without the records that make the next ones faster.

### Behavior

- The editor cannot find or rename the uses of a label of a type without a nominal name, such as `(x = Int)`, because no
  definition owns it.
- The editor cannot rename a parameter alone where a type elsewhere names it as well, such as that of an operation of a
  service: the names of the parameters are a part of the type of a function, so it refuses, with the type that would not
  fit.
- `protobuf.document` writes one file for each package, so two packages that use each other's types cannot be written: the
  definitions of Protocol Buffers do not allow files that import each other. Definitions that follow from schemas have
  one package.
- A gRPC method that takes a stream of messages cannot be called or offered, because a procedure has one input.
- A generic function that is passed where the type of the parameter still has an undetermined type parameter is not
  instantiated, such as a function that is generic over needs in `coroutines.start`. Write the type arguments of the
  call.
- Database connections can read client configuration, environment variables and certificate files even though
  their external declarations use `pure = #True()`. Use an explicit connection configuration when these inputs matter.
