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

The language with types as sets, inferred needs, macros, and regions in other languages; `i run`, `build`, `publish`,
`test`, `check`, `types`, `fmt`, and `lsp`; and `std` with effects, data, concurrency, HTTP on both sides, and SQL
with typed queries.

A type is a set of values, so what can be said about sets can be written as a type: `A | B`, `A & B`, and `A - B`, and which
other keys a set has, as in `(name = String, ..)`. Every rule about types is one question, whether a set has a value, and a
branch leaves exactly what it does not take. `Data` is the type of the values that can be compared, shown, and written into
a program. `@` calls any function while the program compiles, also one that reads files, and what it has read is a part of
the program. A schema follows from a type that is written once. A foreign function needs `#Foreign`, unless its region is
marked `pure`.

A region is a call of `@` with a text, and a language is the function that it calls. `csharp`, `fsharp`, and `html` are functions
of `std`, and a program can define others in the same way. Such a function has the parser of i and the compilers of C# and F#
as the service `#Compiler`, which is the step towards a compiler that is written in i: what is a function of this service today
can become a function of a package, one at a time, and no program notices.

Waiting costs no thread, and computing does not stop others (Section 5.6 of the specification). The functions that can
wait, which the compiler finds, are runtime-async methods of .NET 11, on a scheduler that preempts as that of Go does.
Measured on an M5 Pro: a program with 100,000 tasks that wait on a queue runs in 0.14 s and 95 MB, of which an empty
program takes 41 MB. Resources and tasks live in scopes, as those of ZIO and Effect do, and a panic in any task stops
the program after the cleanups. `queues.select` waits for several queues, and `clock.virtual` tests all of it without
waiting.

A test is a function that a module exports whose name ends with `_test`. `i test` runs all of them at the same time,
each with services of its own, and reports failures with their places. A service that no test receives is a compile
error. `testing.property` tries a function with values that a schema accepts, and finds the simplest one that fails.
`testing.snapshot` compares a text with a file that `i test --update` writes, and `i test --bench` measures the time and
the memory that a `testing.benchmark` takes. `i test --coverage` lists the statements that no test has reached, down to
the branches of a line. `i test --watch` shows the result about a second after a source is saved. As with `go test`, a
test that has passed runs again only when its code, a file of the project, or an environment variable on which it depends
has changed.

The editor knows every name: `i lsp` explains it, finds its definition and its uses, completes it, and renames it,
wherever it is written, including imports, labels, types, patterns, `std`, the calls in foreign regions, and the i code in regions
of other languages. A test asks these questions about names from all i code of this repository.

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

The package manager, the first large program that is written in i, is in `tools/pm`. All dependencies are in
`[dependencies]`, with versions as npm writes them, and come from NuGet, git repositories, directories, or the
toolchain; a program has one version of each. `i add`, `i remove`, and `i update` change `i.toml`, `i lock` and `i fetch`
keep `i.lock`, `packages.lock.json`, and a shared cache, to which builds and the editor keep, and `i list` and `i why`
show what a build takes. A call of `@` in a package of a repository reads only the files of that package.

A server knows who is asking. Passwords are kept as salted hashes, and it reads and sets cookies, lets the pages of other
sites call it where it allows them, signs and verifies tokens with `jose`, and remembers browsers in sessions, in memory
or a database. A procedure says in its description that it needs an authenticated caller, and every protocol carries the
caller to what answers it, which cannot be written without finding out who calls.

A program says what it is doing with the messages of `#Log` and the spans and measurements of `#Telemetry`, which follow
a request from one program to the next. The package `otel` sends them to a collector of OpenTelemetry.

Work outlives a program. `std/jobs` keeps jobs in the database until they are done, adds them at the times of a cron
schedule, and lets a job take steps that are not repeated and wait for days; `caches` keeps what a program computes.

One command installs a release of `i` for Linux (glibc and musl), macOS, or Windows on x64 or ARM64, and `i upgrade`
installs the latest one. Pushing a tag `v<version>` publishes a release once every platform has installed it. Nix builds
`i` from source on Linux and macOS: a flake runs it and builds projects with it, and a devenv module adds it to a shell.

The [style guide](style/README.md) says how i code is written. It is modeled on the Go Style Guide of Google, in three
documents of which the first governs the others, and the i code of the repository follows it. The tests compile and
format its examples, and check the doc comments of the modules.

## Next

The order is the order of dependence: each item is verified with the tools of the earlier ones. What is called done has
to work before anything is added. Nothing is chosen yet.

## Later

**A compiler that is written in i.** The one in F# is the step before it, and the functions of `#Compiler` can move into
i one at a time (see [Done](#done)).

**The command line on large projects.** With 42,000 generated lines, `i check` takes 10 s and a build after a change of
one line 20 s; the editor shows the errors of such a change after 0.4 s, because it analyzes only what has changed. This
is fast enough for now. The command line could keep what it knows of each module, as the editor does, and what each
package compiles to, which matters more with packages from elsewhere.

## Known limits

### From .NET

- `i publish` fails on ARM64 for a program with a method that has more than 256 places where it waits, because of a
  defect of Native AOT in .NET 11. .NET 12 has the fix, and a backport to .NET 11 is
  [requested](https://github.com/dotnet/runtime/issues/139825).
- A function that waits in many places takes long to start: .NET 11 compiles one with 200 calls of `print` in 1.2 s, and
  one with 400 in 8.2 s. A method of C# that waits 400 times takes 1.2 s as well, and one that waits 800 times 7.8 s.
- A module whose definitions become a method of more than 1 MB of ARM64 code can get wrong floating-point constants with
  `i publish`: in a method of 2.3 MB, Native AOT of .NET 11 loaded them from an address in the code. No module of this
  repository comes near that size.
- While nobody reads standard output, nothing can be written to standard error either, because .NET writes to one of them
  at a time on Linux and macOS. A task that is in the middle of writing is cancelled when that has ended, as in Go.
- A recursion that never ends is reported after 6 s, because .NET unwinds and lists the millions of calls that the stack
  of 256 MB holds.
- A loop of a foreign region that checks for no cancellation, such as `while (true)` in C#, cannot be stopped, because
  .NET cannot end a thread. When the editor gives up such a macro, its thread goes on until the server ends.
- On Windows, .NET cannot ask a program to end, and a program that `std/system/commands` cancels is ended at once, with
  the programs that it has started and that still know it: one that has ended by then leaves its own behind.

### Behavior

- The editor cannot find or rename the uses of a label of a type without a nominal name, such as `(x = Int)`, because no
  definition owns it.
- The editor cannot rename a parameter alone where a type elsewhere names it as well, such as that of an operation of a
  service: the names of the parameters are a part of the type of a function, so it refuses, with the type that would not
  fit.
- A set with labels, such as `(x = Int)`, crosses to .NET only if its type has a name.
- A value that a region passes to a generic function of i keeps its .NET form: `show` writes the fields of a struct, not
  what `to_source` of its module says, and `==` does not find it equal to a value that i made. Converting it there would
  need reflection, which a native executable does not have.
- At most 1,000 more tasks than there are processors take turns at computing in functions that cannot wait; beyond
  that, other tasks wait until one of them returns. Each such task holds a thread, and many of them slow down garbage
  collection (see [the scheduler](src/I.Runtime/README.md#the-scheduler)).
- `protobuf.document` writes one file for each package, so two packages that use each other's types cannot be written: the
  definitions of Protocol Buffers do not allow files that import each other. Definitions that follow from schemas have
  one package.
- A gRPC method that takes a stream of messages cannot be called or offered, because a procedure has one input.
- Only `clock.virtual` notices that all tasks wait for each other. Without it, such a program does not end and does not
  say why. Go reports such a deadlock.
- A call of `fail.raise` in tail position leaves its line out of the trace that a test report shows, because a call in
  tail position does not use up the stack (SPEC 5.2). `raise` does not call in tail position.
- A generic function that is passed where the type of the parameter still has an undetermined type parameter is not
  instantiated, such as a function that is generic over needs in `coroutines.start`. Write the type arguments of the
  call.
- The regions of the database drivers are marked `pure` although a connection reads the certificate files that its URL
  names, and Npgsql also reads `PG*` variables and the password file.

### Speed and size

i has to be fast enough, not the fastest.

- A call of a function that can wait costs about twice as much as that of one that cannot: a naive `fib(32)` takes
  0.27 s instead of 0.16 s when it calls a function value at its leaves. A function that takes a function can wait even
  when the function that it is given cannot, so higher-order code pays this: the ray tracer of the examples takes 11%
  longer with `dotnet` and 28% longer as a native executable than before functions could wait. Compiling such functions
  twice, as Koka does, would repay it.
- `queues.select` of two queues takes 1.8 µs if both have a value, and 7 µs if one has, because the task that waits for
  the other is cancelled, which takes an exception of .NET. ZIO, which also starts a fiber for each side, takes 1.7 to
  2.7 µs for `raceFirst`; Go 1.27.4, which starts none, 35 to 124 ns.
- `tasks.timeout` takes 3.6 µs around a task that ends at once, and 8.4 µs around one that waits (ZIO: 2.5 and 3.9),
  because the clock is waited for by a task, which has to be cancelled.
- A schema reads JSON, so a row of a database becomes JSON before it becomes a value of the program: the ORM takes 1.1 µs
  longer than `sql.rows` for each row of five columns, of which reading a time takes 0.2 µs.
- A JSON object takes 3 times as long to read as an array of the same values, because it becomes a map, whose members
  each cost a node.
- Reading long lines from standard input takes 5 times as long as in CPython, and sorting strings twice as long: .NET
  keeps two bytes for each character, where CPython keeps one for ASCII.
- A program that starts very many small tasks spends most of its time in garbage collection: with 64 MB for the youngest
  generation (`DOTNET_GCgen0size=0x4000000`), 100,000 tasks in a tree take 135 ns each instead of 504.
- A task that is started in a scope and joined takes 1 µs, about four times as long as one of `tasks.map`: its handle
  consists of functions, which each cost memory.
- Each part of a body or of a file passes between a thread of .NET and one of i, which costs a transfer on one computer
  dearly: 1 GiB over the loopback takes about 1 s each way, and twice the processor time of calls that hold their
  threads. Go avoids this because its scheduler waits for the network itself.
- `i run` checks and compiles the whole program each time: `i check examples/library` takes 1.3 s. A program of one line
  takes 0.43 s, and 0.22 s with a compiler that is itself compiled ahead of time (ReadyToRun).
- Every program compiles all the services that `main` can need. Those of `#Commands` and the operations of `#Files` that
  came with it added 15% to the time that `i run` takes for one line, and the allocations of compiling it went from 70 to
  129 MB. Keeping what the library compiles to between runs would remove most of it.
- A native executable is larger than it need be: 4.4 MB for one line of output, and 16 MB for `examples/library`, which
  includes a web server, in part for the code of each place that can wait.
