# Design decisions

The [specification](SPEC.md) says what i does, and [`src`](src/README.md) explains how. This document says why, and what
was decided against, so that a question that has an answer is not opened again by accident. A decision can change: then
change this document together with the rule.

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

**A language is a function.** A region is the call `@name("argument", "text")`, so i has no list of languages, no
interface for plug-ins, and no difference between a foreign language and its own. The places that a language gives to its
syntax are all that an editor needs to explain names, complete them, and rename them. What the compiler can do becomes a
function of `#Compiler`, and moves into i one function at a time. Decided against: declarations that bind members of
.NET, which were an exception that mostly the standard library used, and an option of the command line that loads
languages.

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

**Waiting and computing have no syntax.** The compiler finds the functions that can wait. One that waits holds no
thread, one that computes does not stop others, and a task ends with the scope that started it. A cancelled computation
stops at the next call of a function that can call itself, and the loops of `std` check as well. Decided against: two
kinds of functions, as `async` makes them; leaving it to the program to interrupt a long computation; and a check
wherever .NET calls a function of i, because code that does so in a `finally`, as `std/concurrency/pools` does to return
a connection, would be left half done.

**Running a program is a service, and ending it ends what it has started.** `#Commands` is given by `main`, so the type of
a function shows whether it starts programs, and a test gives it values of its own. Arguments are passed as they are,
without a shell, and a name is looked for in `PATH` only, as Go has done since 1.19, because a file of the current
directory could stand in for a program. On systems other than Windows, a program whose input and output come to the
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

**Spans and measurements are a service of their own, recorded with the diagnostics of .NET,** whose sources and meters
are what tools such as `dotnet-counters` and the SDK of OpenTelemetry read, and whose HTTP client and server already
carry a trace from one program to the next. So `std` needs no package of NuGet, and the package `otel` sends them with
the SDK. Decided against: an exporter of our own, and telemetry as a part of `#Log`, which would make every log keep
spans.

**A session is a name in a cookie and data in a store,** so that a server can end it at once, as when somebody signs out
or changes a password. The store knows only a digest of the name, and what the handler changes is written when it has
returned, as the session manager `scs` of Go does. Decided against: keeping the data in the cookie itself, signed, as
the `id-cookie` of Racket does, which a server cannot take back before it expires; `jose` does that for those who want
it.

**The HTTP client keeps no cookies,** as the client of Go keeps none until it is given a jar. A server that calls
another service would otherwise send the cookies that it has received for one user with the requests of another. Decided
against: the cookie container of .NET, which all requests of a program share.

**A procedure says that it needs an authenticated caller, and what answers it has to find out who calls.** The
protocols over HTTP give the handlers the headers of the request as `#Caller`; on standard input and the command line,
where there are none, the program provides it. A server cannot answer such a procedure with `handle`, so that a missing
check cannot open it, and the OpenAPI document lists what needs a token. As with the middleware of Effect, the contract
says it and the server implements it. Decided against: authentication that each protocol does differently.

**Signed tokens are the package `jose`,** on the library that Microsoft maintains for them, because the standard library
depends on no package of NuGet and the checks of tokens are easy to get wrong. The key decides the algorithm, so that a
token cannot choose one, and the time is that of `#Clock`. Decided against: our own signatures and checks on the
cryptography of .NET.

**A password is hashed with PBKDF2** and HMAC-SHA-256, with as many iterations as OWASP asks for, in the format of the
Password Hashing Competition, which names the method and the iterations. Decided against: Argon2id, which OWASP prefers
but .NET does not have, so that every program that hashes would need a package of NuGet.

**A decimal is a type of the library whose parts order as the numbers do:** its sign, the power of its first digit, and
its digits, with those of a negative number complemented. So `==`, `compare`, sorting, and maps work on it without a
special case, and the language has no new kind of value. Decided against: a built-in type, which needs literals and
operators of its own, and `System.Decimal`, which holds 28 digits where a database holds more.

## .NET

**Both sides share a value, and the one that wants to change it makes a copy.** The type in the signature says which it
is: `ImmutableArray<T>` or `T[]`. Decided against: a copy each time that a value crosses, and a rule that a region must
not write to what it receives, which nothing checks.

**A value has the form that .NET has for it.** A union with a name is a `union` of C#, a set without labels is a tuple,
and a nominal type is a struct, so a region returns an `Option`, and a `switch` that forgets a case is an error. A struct
writes itself as i source does, as a record of C# writes its fields. Decided
against: a pair of functions as parameters, one for each outcome. A function is a parameter only where it runs during the
call, such as one that takes each part of a file.

**MSBuild builds, and NuGet restores.** `i.toml` describes a project, and the file for MSBuild is generated from it. The
.NET SDK is required, and i does not install it. Decided against: a build system of our own.

**A defect of .NET is repaired in .NET.** The compiler has no code that avoids one, such as the division of a method that
Native AOT cannot compile. The [known limits](ROADMAP.md#known-limits) say what the defect prevents, with a link to its
report.

## Packages from elsewhere

The [package manager](tools/pm) takes its ideas from those of npm, Go, and Nix.

**All dependencies are in one table**, `[dependencies]`, and each says where it comes from: a version is a NuGet
package, which needs nothing more, as the registry of npm does not; `git`, `path`, `toolchain`, and `assembly` name
the other sources. Decided against: a table for each source, which would make the place of a dependency, and not what
it says, its meaning.

**A package of i comes from a git repository, which its address names.** There is no registry: Go and Nix take code
from where it is developed, and a registry such as that of npm needs hosting, accounts, and rules for names. NuGet
remains the home of the libraries of .NET. Decided against: a registry of our own, and sources of i in NuGet packages,
which are snapshots with versions of their own.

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

**`i add` writes what npm would, and a change that cannot be locked changes nothing.** A package without a version gets
`^` and its newest release, and a repository without releases its latest commit. NuGet takes the oldest version that a
range takes, so for NuGet `i add` and `i update` start a range at the newest version in it, without moving its end.
`i update` leaves the ranges of git repositories alone, because the lock records their versions.

**The lock file names each commit and the hash of its files.** A tag can be moved, so the commit and the hash say what
is built, and a download whose hash differs is refused. Only the lock of the program counts. There is no checksum
database, such as that of Go, so the first download is trusted.

**The cache is shared by all programs and addressed by content.** A package is downloaded into a temporary directory,
checked, and renamed into place, so processes need no locks, and its files are read-only. The variable that names the
cache takes an absolute path, as `GOMODCACHE` does, because programs that start each other run in different
directories.

**A package is the files of its directory**, as git stores them, without symbolic links and submodules. It can depend
by path only on packages in its directory, which are a part of it, and name assemblies only there. Paths that differ only
in case, or that Windows cannot hold, are refused, so that a package unpacks everywhere, as the modules of Go do.

**Building runs the code of dependencies, so a dependency is trusted like the program.** Calls of `@` and foreign
regions that are marked `pure` run while a program compiles, and a NuGet package can add targets that MSBuild runs, as
build scripts do in Cargo. What runs is what `i.lock` records, and no package runs a script when it is installed. A call
of `@` in a package of a repository reads only the files of that package, so that what a build reads is what the lock
records; this is not a sandbox, as a foreign region can do anything that .NET can.
Decided against: approving each dependency that runs code while it compiles, as npm does for install scripts, which a
NuGet package could get around.

**NuGet restores NuGet packages.** `i add` takes them from the sources of `nuget.config`, and their lock file is that of
NuGet, `packages.lock.json`, which holds the hash of each package. `i lock`, `i add`, `i remove`, and `i update` write
it; a build restores what it records, and says to run `i lock` where `i.toml` asks for something else. A program has one
version of each package, so the range that MSBuild receives is the one that all ranges have in common, from which NuGet
takes the lowest version, as it does for what packages depend on. Decided against: a reference for each request, which
MSBuild accepts with a warning and then takes the lowest of.

**The package manager is written in i.** It is the first large program in i, so that what the language and its library
lack is found there first. The compiler only reads: the manifests, `i.lock`, and the cache, never the network. The
command line runs the package manager to change the lock or to fill the cache. Decided against: writing it in F# inside
the command line, which would need no build step of its own, but would show nothing about i.

## The toolchain

**The editor waits ten seconds for a macro**, and cancels it at once when the text that it reads changes, so that a macro
that does not end cannot stop the language server. The compiler of the command line waits as long as it takes, because a
slow machine is no reason to fail a build, and Ctrl+C ends it.

**One command installs the toolchain into the home directory**, as that of Claude Code does. A release on GitHub has an
archive for each platform, compiled ahead of time (ReadyToRun); `install.sh` and `install.ps1` check it against its
checksum and put it in `~/.i/versions`, and `i upgrade` runs the installer of the latest release, so that files are put
in place in one way. A program needs the .NET SDK, which the user installs: the installer links it to `~/.i/dotnet`,
where the command looks first, and without one it stops and names the download page of Microsoft. Decided against:
installing an SDK for `i`, a second copy that nothing keeps up to date; a .NET tool from NuGet, which needs an account
at NuGet.org to publish and `dotnet tool` to upgrade; packages of systems, such as of Homebrew or apt, each of which
would be one more to keep; and a self-contained executable, which would carry a second copy of .NET.

**There is one layout.** Like `gofmt`, `i fmt` has no options, and the compiler accepts source with another layout: the
editor and continuous integration do the rest. Where one layout can be chosen, the formatter chooses it, such as one
import on each line. Decided against: an error of the compiler for layout, and settings.

**Testing is a part of the toolchain.** `i test` runs a test again only when something on which it depends has changed.
The tests of `std` take seconds and would not need this, but those of a project that uses databases and networks can take
minutes.

**Nothing is kept for compatibility yet.** i is experimental. What is wrong is changed, without an old form that still
works and without a message that points from the old form to the new one.
