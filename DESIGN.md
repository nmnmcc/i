# Design decisions

The [specification](SPEC.md) says what i does. The [compiler](compiler) and [runtime](runtime) guides explain how.
This document records the reasons for each choice and the alternatives considered. When a decision changes,
update this document together with the rule.

## The language

**A name changes nothing.** `name = value` gives a name to what stands on the right, and what can be written without a
name can be written with one and means the same. A difference needs a reason, and there are two: a function that refers
to itself, and a nominal type. Ask this of every rule: does it hold with a name, and without one? Where the answer
differs, that is a defect. Decided against: a notation that means one thing after `name =` and another elsewhere.

**One compound value has syntax: the set.** Positions and labels mix in one `( )`. A call passes one set, so whatever a
call can say, data can say, and the reverse. An array is another kind of value, which a function makes. Decided against:
literals for arrays, `(1, 2, 3)` as an array, and `..x` in a pattern as an array: it binds a set. The word is *set*,
although `std/collections/sets` has a type with this name.

**What is new stands on the left of `=`.** This holds for values, functions, aliases, and nominal types, whose names
start with `#`. A pattern takes a value apart in the opposite direction, as in `(a, b) = pair`. Decided against: a
keyword for each kind of definition.

**`[ ]` holds types, and `( )` holds values.** Type parameters and type arguments are written in the same way for types
and for functions. Decided against: `<T>`, which gives the comparison operators a second meaning.

**A type is a set of values, with every operation on sets.** There is a universal set, `Any`, and an empty one, `Never`,
and each rule about types is one question: is this set empty? `A & Data` says what other languages have upper bounds for.
Decided against: bounds as a concept of their own, and types that compute, as those of TypeScript can. Type checking
always ends, and computation while a program compiles belongs to `@`.

**`@` says when, and not what.** It calls an ordinary function while the program compiles. A macro sees only the types
that are written for it, so what a program means does not depend on what the compiler infers later. Decided against: a
separate kind of definition for macros.

**Declare a C function where it is used.** The built-in macro `@extern` binds a typed name to a literal C
symbol before the compiler evaluates user macros. This also lets the predefined `panic` and the macro evaluator
use the same interface as any package. The signature and the promise about effects belong to one binding.
Clang checks the implementation against a generated prototype. A macro can produce the same definition through
`#Compiler.parse`.

**A C function that calculates takes C numbers.** With `plain = #True()` an external function takes an `int64_t`, a
`double` or a `bool`, and borrows everything else. The functions of `std` on numbers, and those that read the length or
an element of a sequence, are declared in this way, as those of any package can be. So the compiler treats no C function
specially by its name. Decided against: a list of such functions in the compiler, which only the standard library could
use, and changing the convention for all external functions, because a function that keeps or returns an argument is
simpler if it owns it. Every number can be a result, so none means a failure: the caller asks after the call whether
there is one. Also decided against: a result that stands for a failure, because a C function that returns zero by
mistake would let the program go on with a wrong number. Clang leaves the question out after a function that it puts in
place and that cannot fail. Another result is lent, because reading an element of an array would otherwise cost two
changes of a count, which several processors have to do one after the other if they share the element.

**Keep one source grammar.** A function can interpret strings and return syntax. Call it with `@` and pass its
arguments explicitly. The lexer, formatter, and editor then see ordinary i code, and the compiler can point from
generated syntax back into string arguments. This removes the need for delimiters that switch languages.

**A provided service answers only what its type says.** `..N` can hold another `#Fail` than the listed one, so a
function cannot provide `#Fail`, or another service with type arguments, around a call that needs both. It states that
the function it receives has none, or keeps that function's services with `bound`, so its failures go to the caller.
Decided against: passing on what the provided service cannot take, which needs a test at run time of types that have
none, such as a type parameter.

**What is not used is an error.** A parameter or a service that a function does not use tells its reader something that
is not true. A name that starts with `_` says that this is intended.

**No path and no module has special access.** A module beside a directory with the same name is what others import, and
the directory holds its parts. A test sees what every other module sees. To test a function by itself, put it into a
module that exports it, and let the public module export only what is meant for others, as Effect does with its
directories named `internal`. Decided against: tests that see names that a module does not export, and a rule about paths
that contain `internal`.

**The standard library lies in directories by what its modules are,** such as `collections` and `system`, and a module
with parts, such as `sql` or `rpc`, has them in the directory of its name. At the top are the modules of the language
itself. Go groups its library in the same way. Decided against: all modules in one directory, which a reader has to
search.

## Defects, failures, and tasks

**A failure of the type `Never` is no failure,** as in Effect and ZIO, whose error type `never` or `Nothing` means that
there is none. A function that handles one error and raises the rest keeps the need `#Fail[Never]` when nothing is left,
and that need is met wherever it stands, so the function can be used where none may fail. Decided against: dropping it
from the types of functions, which would also lose what `#Fail[Never]` says when it is written, that there is no other
failure.

**A panic stops the program**, after its cleanups, in whatever task it happens, and no i code can prevent it. A defect
means that the program is not in a state that its author foresaw, and one that nobody notices is worse than one that
ends the program. There are two boundaries, because one request must not end the others, nor one test: a server answers
with status 500, and a test fails.

**What data can cause is a failure.** If a value can come from a user, a file, or the network, a function that refuses it
raises `#Fail`, and its caller can answer. A line break in a header of HTTP is an example: `http.#InvalidRequest`. A panic
is for the mistake of a programmer, such as an index outside an array.

**A server that stops answers what it has received.** Cancelling its requests would leave a client that asked for a
change not knowing whether it was made. Streams of events and WebSockets never end by themselves, so these are cancelled
at once, and their clients take them up again. Decided against: cancelling every request, and waiting for those that do
not end.

**An error of a procedure is always a case.** It has the member `$type`, as a case of a union has, also when it is the
only one, so that a procedure that gets a second error does not change how the first is written. Errors of Effect have a
tag, and problem details of RFC 9457 a type, for the same reason. Decided against: writing a single error as its data,
which a second one would change, and tagging every nominal value, which most data does not need.

**A failure of a task that nothing waits for is written to standard error** when it happens, as Racket prints the error of
any thread. A program that waits for a task only after it has failed sees the line although it handles the failure: a
task that is to fail without a word catches its failures itself. Decided against: the debug log of Effect and ZIO, which
hides the line until somebody looks for it; reporting when the scope ends, which a server reaches only when it stops; and
reporting when the garbage collector finds the handle, which an idle program may never do.

**Waiting and computing have the same syntax.** A task keeps its own stack. A queue or a socket suspends
the stack until progress is possible. Generated calls and long loops in the runtime give other tasks a turn and
observe cancellation. A scope waits for cleanups before it returns. This is why a cancelled pool borrower can
return its permit even when the caller has already stopped waiting.

**Tasks use all processors, and a program writes nothing for it.** Values cannot change, so tasks that run at the same
time cannot disturb each other, and a `State` or a queue is the only place where they meet. The price is the order: what
tasks do that do not wait for each other can happen in any order, as in Go and ZIO. The tasks of a virtual clock are the
exception. They run one at a time, so that a test does the same each time.

**Each processor has a queue of tasks, and what tasks share has a lock of its own.** A processor without tasks takes half of
those of another one, as in Go. Each queue, each group of tasks, and each connection to a server has a lock, and a task
that waits gives it up until it goes on, so the rules for code in C are the same as with one thread. Everything else in C
has one common lock, because it is rarely in use by several tasks at a time. The first version had only that one, and it
was simpler, but a server got slower with more processors: it answered 40,000 requests a second with one processor and
30,000 with eight, and now it answers about 100,000 with eight. Decided against: a processor that looks for
work without a pause, as in Go. It hands single tasks over sooner, but takes time from the other programs of the
computer.

**An object is counted atomically only once several tasks can reach it.** An atomic count for every object is simpler, but
makes new records 20% and map inserts 11% slower. A value becomes shared, with all that it refers to, when it is given to
a task, a queue, or the state of another task.

**Running a program is a service, and ending it ends what it has started.** `#Commands` is given by `main`, so the type of
a function shows whether it starts programs, and a test gives it values of its own. Arguments are passed as they are,
without a shell, and a name is looked for in `PATH` only, as Go has done since 1.19, because a file of the current
directory could stand in for a program. A program whose input and output come to the
program gets a group of its own, which is signalled when it is cancelled or its scope ends, as
[Effect](https://github.com/Effect-TS/effect) does, so a shell script does not leave its `sleep` behind; the signals of
the terminal are passed on to these groups. Such a program has no terminal to ask for a password, and `status` gives it
the console. Decided against: ending only the program itself, as Go does, and finding the programs that it has started
by their parents, which a program that has ended no longer has.

**A command line is another protocol of procedures.** The input of a procedure is the arguments of a command, and the
schema that HTTP, JSON-RPC, and the Model Context Protocol read makes the parser, the help, and the completions of the
shell. An error of the procedure ends the program with status 1, and wrong arguments with status 2, as the commands of Go
do. Decided against: combinators that describe options apart from the data, as Effect and ZIO have, which would be a
second description, and a `main` whose parameters are the options, which would need a macro.

**A cache keeps no failures.** The callers that wait for a computation all receive its failure, and the next call tries
again, because a failure is often transient; a function that is to keep its failures returns them as values. Effect
keeps them unless its cache is told otherwise. The computation belongs to the cache, so a caller that is cancelled does
not stop it for the others, and it has what `run` has: a value that a caller's transaction has not committed is not kept
for others.

**A queue of jobs is a table, and a part of the standard library.** A job is added in the transaction of the change that
asks for it, which a broker beside the database cannot do. A worker holds a job for a lease that it renews, and a worker
that disappears leaves the job for another, so a job is done at least once; a handler that must not act twice asks for
the number of its job. As in the persisted queue of Effect, the attempt of a job whose worker is cancelled does not
count, but the attempt of one whose program stops does, so a job that stops every program that takes it fails in the
end. A stop can end a claim that waits, such as for a lock, but not its commit, so that no job is left taken by nobody;
River, for the same reason, does not cancel its fetch at all. A handler that ends as a cancelled task does although its
worker was not told to stop has failed its attempt. Decided against: removing a job when it is taken, which loses it
when the worker stops, and a broker that runs beside the program.

**Work of several steps is a job whose handler asks for them.** What a step returns is kept in the database, so a job
that is tried again skips what it has done, as `step.run` of Inngest and DBOS does, and a wait puts the job back without
using an attempt. A step records its result only while the job is still that of its attempt, which a lock on the claim
of the job keeps until the transaction ends, so a step that changes only the database, inside a transaction, happens
exactly once. The claim is a row of its own, which the renewals of the lease do not change. Decided against: a second
kind of function for workflows, as Effect and Temporal have, with its own way to call an activity and to wait; here the
code between the steps runs again, and only the steps are remembered.

**Schedules are the expressions of the cron of Unix, with its two rules that surprise.** When both the day of the month
and the day of the week are restricted, either is enough, and where a change of the clock repeats a time, a schedule of
every so many minutes runs in both, while one of a certain time runs once. A skipped time runs as much later as the
clocks moved, as in Effect, whose schedules otherwise skip the repeated hour of a frequent schedule. `jobs.every` keeps
in the database up to which time it has added jobs under each name, which it asks for as `ClusterCron` of Effect does,
and only the program that moves that time adds the job, so no leader has to be chosen. Decided against: a scheduler that
runs in one of the programs, which needs an election.

**Spans and measurements are a service.** A test can capture them. A server can pass a trace across an
HTTP request. The `otel` package serializes them as OTLP and sends them using the ordinary HTTP client.
Keeping export in the package lets the program choose a collector without putting a network client in every log.

**A session is a name in a cookie and data in a store,** so that a server can end it at once, as when somebody signs out
or changes a password. The store knows only a digest of the name, and what the handler changes is written when it has
returned, as the session manager `scs` of Go does. Decided against: keeping the data in the cookie itself, signed, as
the `id-cookie` of Racket does, which a server cannot take back before it expires; `jose` does that for those who want
it.

**The HTTP client keeps no cookies.** As in Go, a program chooses when to store and resend a cookie.
A server that makes requests for several users must keep their state separate.

**A procedure says that it needs an authenticated caller, and what answers it has to find out who calls.** The
protocols over HTTP give the handlers the headers of the request as `#Caller`; on standard input and the command line,
where there are none, the program provides it. A server cannot answer such a procedure with `handle`, so that a missing
check cannot open it, and the OpenAPI document lists what needs a token. As with the middleware of Effect, the contract
says it and the server implements it. Decided against: authentication that each protocol does differently.

**Signed tokens belong in `jose`.** The key selects the algorithm and `#Clock` supplies the time. The
package calls OpenSSL for signatures. The standard library uses CommonCrypto on macOS and OpenSSL on Linux
for PBKDF2 with HMAC-SHA-256. This keeps the cryptographic primitives in maintained implementations.

**A decimal is a type of the library whose parts order as the numbers do:** its sign, the power of its first digit, and
its digits, with those of a negative number complemented. So `==`, `compare`, sorting, and maps work on it without a
special case, and the language has no new kind of value. Decided against: a built-in type, which needs literals and
operators of its own. The native implementation uses mpdecimal.

## Native code

**Decide as much as possible before the program starts.** A known call has an entry point and an argument
layout. A known label has a field offset. A service has a slot. The compiler computes those facts once,
emits constant tables for shapes, capture-free functions and initial services, and leaves a lookup only where
the value decides the answer. Calls to the program host and the expansion host follow the same argument
layout rules as other direct calls. Code for a match checks only the alternatives that can still fail. Moving
a check out of the program needs a proof in the type checker and a test of the generated code.

**Keep constants out of the frame.** The emitter distinguishes a constant from a slot whose contents must
be moved or released. A field at a known offset in a constant set is itself constant. Referring to such a
value from a nested function adds no capture. An initializer that can perform work or fail still runs in
the order of the source.

**Follow service reads through callbacks.** A provider that only constructs data and functions can be
left out when no reachable branch reads the service. A read can itself make another provider reachable.
Calls that may do work or fail still run in source order, even when the service goes unused. Coverage
builds retain the original computations so they can report every statement.

**The target is C.** Clang provides machine code, object formats, debugging information and guaranteed tail
calls. The implementation uses C and i. An application needs no managed runtime, intermediate language,
reflection, C++ runtime or runtime code generator. A package can use the same C interface as the standard library.

**Use the same representation on both sides.** An i value fits in a word. Small integers fit directly and a
pointer names a reference-counted object. A C function takes ownership of its arguments, borrows the service
environment and returns one owned result. Sets retain their layout even when their type has no name. The
compiler emits a prototype for each external function so the C compiler checks its definition.

**Read without counting.** A value cannot change, so a function that only reads an argument can trust its caller to keep
it. The compiler finds these parameters and the last use of each value, and a program has nothing to write for it. The
price is that a value can live until a call returns, although the function that was called has finished with it earlier.
A recursive call with a new value gives it away, so that the values of all levels do not exist at the same time.

**Change in place what nobody else can see.** A program describes a new value, and if nothing else has the old one, the
new one takes its memory and its parts. This is the same for an array, for a record, and for a record of arrays, so a
data structure such as the map of the standard library is ordinary i code. Koka and Lean do the same. Decided against:
values that can change as a part of the language, and a map that is written in C.

**A map is a tree with many keys in each node.** The hash of a key gives its level, so the shape depends only on the keys,
and two maps with the same content are equal however they were made. Decided against: a binary tree, which needs an
object and a jump in memory for each key; a B-tree, whose shape depends on the order of the changes; and a hash table,
which has no order and has to be copied as a whole when an older version is still in use.

**Link the parts that are used.** Static archives let the linker leave unused objects behind. On musl a program
with no external libraries can include libc as well. On glibc a program that can use system name services
keeps the host libc, so that its resolver and the installed modules agree. On macOS the operating system
provides libSystem. See the [runtime](runtime/README.md) for the resulting dependencies.

## Packages from elsewhere

The [package manager](tools/pm) takes its ideas from those of npm, Go, and Nix.

**All dependencies are in one table.** An entry in `[dependencies]` identifies a Git repository, a directory
or a toolchain package. The project needs no registry account. The address of the repository suffices to fetch a
package, and the lock file names a commit and a hash of its contents.

**The name in a manifest is how a package is imported, and the address is where it comes from.** A build has one
package of each name, because module paths start with it, so two addresses for one name are an error, which the program
settles in `[overrides]`.

**Versions are those of npm.** A manifest asks for a range, such as `^1.2.0`, and resolving takes the newest version
that is in every range that the build asks for. A version is a tag such as `v1.2.3`, or `directory/v1.2.3` for a
package in a directory of a repository, and a commit without a release is asked for by its hash. Where ranges have no
version in common, npm would install two; i has one package of each name, so this is an error, which `[overrides]`
settles. Decided against: the minimal version selection of Go, which takes the oldest version that is new enough. It
needs no solver and no lock file to repeat a build, but most programmers expect the newest version and the notation of
npm, and i needs a lock file for hashes anyway.

**Versions change only when asked.** `i add` and `i update` change what a program builds. `i lock` keeps what the lock
records as long as it is in the ranges, and its commit even where the tag has moved, as the checksums of Go do. A build
never changes `i.toml` or `i.lock`: it downloads what the lock records, and says to run `i lock` when the manifest asks
for something else.

**A change that cannot be locked changes nothing.** `i add` records a compatible range for a repository
with releases and a commit for one without them. `i update` changes the locked versions within those ranges.

**The lock file names each commit and the hash of its files.** A tag can be moved, so the commit and the hash say what
is built, and a download whose hash differs is refused. Only the lock of the program counts. There is no checksum
database, such as that of Go, so the first download is trusted.

**The cache is shared by all programs and addressed by content.** A package is downloaded into a temporary directory,
checked, and renamed into place, so processes need no locks, and its files are read-only. The variable that names the
cache takes an absolute path, as `GOMODCACHE` does, because programs that start each other run in different
directories.

**A package consists of the files in its directory.** The package manager rejects symbolic links, submodules,
names that differ only in case, and paths that cannot be represented on all supported filesystems. Path dependencies
of a downloaded package must remain inside the package.

**Building runs code from dependencies.** A compile-time call can invoke a C function declared `pure`.
The compiler checks the service requirements of the i code. It trusts the C implementation. A separate process
isolates compiler state and makes cancellation possible. It provides no sandbox. The editor therefore requires a
trusted workspace before it starts the language server.

**The package manager is written in i.** The compiler and language server call its source
graph functions as a library. They use one implementation of version ranges,
resolution and the lock format. An ordinary build can fetch a missing locked package. Changing versions requires
a package command.

## The toolchain

**Keep a way to build from source.** The compiler is written in i. A checkout can start with a C
toolchain because the repository includes the source of a seed compiler. A private copy of the
package manager with only its source graph entry point breaks the cycle between building the compiler
and expanding the macros of the package manager's command line. The seed builds the first generation,
which builds the compiler that ships. That compiler supplies the parser for macro expansion and builds
the full package manager and language server. Only these three tools are installed.

An existing compiler can take the place of the C seed and its private package manager. Choose
it explicitly so an unrelated program on the search path cannot affect a build. Use only its
executable. This keeps the runtime, headers and standard library at the revision being built.

Compare generated C before the platform linker adds paths or build identifiers. The two new
generations must agree. The compiler that builds the first of them, whether the seed or an earlier
release, may produce different C. Two generations can agree on a mistake, so also test the resulting
compiler against the language rules and packages. Compare the front ends of the seed and of the
compiler on the same inputs, including rejected programs and incomplete edits.

**The seed only starts a build.** It has to translate the compiler correctly, not as well as the
compiler does. Decided against: generating the same C with both. Every improvement of the emitter would
then need a second implementation in C, or a mode without the improvement, so that the code under test
would differ from the code that ships. Go builds each release with an earlier one and keeps no C compiler.

**The starting compiler is a build input only.** For a fixed revision and toolchain, a build
from source and a rebuild with the resulting compiler must install the same files. Compare
the installations after stripping symbols and rebuilding archive indexes. This includes
the libraries that will become part of a user's program. The timestamps on a release archive
have no bearing on those files.

**The editor uses the compiler as a library.** Both resolve names, check types, expand macros and
format source with the same code. The parser preserves the spelling of labels and type parameters.
The resolver can report each reference before expansion discards it. The editor uses these positions
to build its index. Only the editor keeps the index and the open documents.

**A module is checked again only when its meaning can have changed.** The standard library and most of a project
stay the same between two edits. Checks are recorded on disk, so the command line and each new process of the
editor use the same mechanism, and a process never has to repair its state after an edit. What counts for the
users of a module is its interface with the inferred types, because a body can add a service to the type of a
function. Decided against: requiring a written type for each exported function, which would make the interface
visible in the source, and an editor process that lives on and updates its tables, which the command line
could not use.

**The editor waits ten seconds for a macro**, and cancels it at once when the text that it reads changes, so that a macro
that does not end cannot stop the language server. The compiler of the command line waits as long as it takes, because a
slow machine is no reason to fail a build, and Ctrl+C ends it.

**The installer tests a release before selecting it.** It checks the archive digest, compiles and runs a
project, then points `~/.i/versions/current` at the new version. It keeps the previous one because an editor
may still use it. `i upgrade` calls the same installer.

**There is one layout.** Like `gofmt`, `i fmt` has no options, and the compiler accepts source with another layout: the
editor and continuous integration do the rest. Where one layout can be chosen, the formatter chooses it, such as one
import on each line. Decided against: an error of the compiler for layout, and settings.

**Testing is a part of the toolchain.** `i test` runs a test again only when something on which it depends has changed.
The tests of `std` take seconds and would not need this, but those of a project that uses databases and networks can take
minutes.

**Nothing is kept for compatibility yet.** i is experimental. What is wrong is changed, without an old form that still
works and without a message that points from the old form to the new one.
