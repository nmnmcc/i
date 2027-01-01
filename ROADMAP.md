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
[runtime](runtime) and the libraries that ship with i link statically. The language server is a separate
program. The package manager is written in i.

A type is a set of values, so what can be said about sets can be written as a type: `A | B`, `A & B`, and `A - B`, and which
other keys a set has, as in `(name = String, ..)`. Every rule about types is one question, whether a set has a value, and a
branch leaves exactly what it does not take. `Data` is the type of the values that can be compared, shown, and written into
a program. `@` calls any function while the program compiles, also one that reads files, and what it has read is a part of
the program. A schema follows from a type that is written once. A typed definition with `@extern("symbol")` binds a C
function at compile time. It needs `#Foreign` unless the binding says `pure = #True()`. An adjacent C file can
provide the definition.

A macro can interpret a string and return syntax, as the [state machine and template examples](examples/languages)
show. The `#Compiler` service parses i code and maps the resulting syntax back to the arguments of the macro.

A single scheduler runs the tasks of a program. A wait frees it to run another task. The compiler inserts checks
so a computation can yield or respond to cancellation. Resources and tasks live in scopes, as in ZIO and Effect.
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

**A compiler written in i.** The [scanner](compiler/src/tokens.i), [parser](compiler/src/parser.i),
[module loader](compiler/src/modules.i), [resolver](compiler/src/resolution.i),
[type algebra](compiler/src/algebra.i), [type checker](compiler/src/checking.i),
[core printer](compiler/src/core/write.i) and [C emitter](compiler/src/emission.i) run alongside the
C compiler in the [comparison tests](tests/frontend). The [command line](compiler/src/main.i) and
[build driver](compiler/src/driver/build.i) can build the compiler itself. The
[macro evaluator](compiler/src/expansion.i) and [parser service](compiler/bridge.i) also run in i.
The [cache](compiler/src/driver/cache.i) and [watched tests](compiler/src/driver/watch.i) share
the inputs observed during expansion. `make bootstrap` compares generated C across three generations.
The [formatter](compiler/src/formatting.i) checks the layout of the compiler's own sources.
Switch the installed command to the compiler built by i and run the full suite with it.

## Later

**Large projects.** The command line caches native programs and macro expansions. It could also keep checked
interfaces across invocations, so a change to the body of one function would require less work.

## Known limits

### Native toolchain

- The runtime uses POSIX descriptors, signals and process groups. Native Windows builds need a port of those
  operations. On Windows, use the Linux tools in WSL.
- Clang and the platform's C development files must be present to compile a program. A macOS executable
  uses the system libraries. A glibc build that can use the system resolver keeps the host libc. PostgreSQL,
  MySQL and MariaDB use external client libraries. See [linking](runtime/README.md#linking).
- A task running synchronous foreign code can delay other tasks. Such code must return or cooperate with the
  scheduler before cancellation can take effect. The editor runs macro expansions in a separate process
  with a time limit.
- The scheduler runs on one thread. A task with an active stack reserves virtual address space, and pages it
  touches count towards the process's memory use.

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
