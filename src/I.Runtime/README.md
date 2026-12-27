# I.Runtime: what exists when a program runs

Compiled i programs reference this library. It is one file, [`Runtime.fs`](Runtime.fs), and it answers four
questions: what is a value, how does a function get its services, how do functions run at the same time, and what
stops a program.

## Values

Types exist only in the compiler. At run time every i value is a plain .NET `object`.

| i value | .NET object |
|---|---|
| `Int` | a boxed `int64` |
| `Float` | a boxed `double` |
| `String` | `string` |
| array | `obj[]` |
| `Bytes` | `I.Runtime.Bytes`, one byte for each byte |
| set, including `#True()` and `#False()` | `SetValue` |
| function | a subclass of `Function` |

This is the simplest representation that works, and it is the reason the code generator is short: every local,
field, and parameter has the same type. The price is allocation. To soften it, `Operations.Int` keeps the integers
from -256 to 1023 boxed once and reuses them.

No value is ever null and no value ever changes. An array or a `SetValue` can therefore be shared freely.

### Shapes

A `SetValue` is two fields:

```fsharp
type SetValue(shape: Shape, fields: obj[])
```

The `Shape` says which constructor made the value and which keys it has; `fields` holds the values, positions
first, then labels in ordinal order. If the module of the constructor defines `to_source`, the shape also has that
function, which `show` calls. Shapes are **interned**: `Shape.Get` returns the same object for the same
constructor and keys. So the test "is this a `#Circle`?" is one reference comparison, however many constructors the
program has. Field access by label is a search of a small array of strings.

A pattern that names all keys of a set compares the shape, and then knows the index of each value. One that ends with
`..` or `..name` takes sets of several shapes. It finds the indexes for a shape once and keeps them (`Parameters`), so
that such a pattern takes no more time than the other: about 3 ns on an M5 Pro, instead of 37 ns when it looked for
the labels in every set.

## Functions and services

A function is a subclass of `Function`:

```fsharp
abstract Invoke: arguments: SetValue * services: Services -> Task<obj>
abstract Apply1: a: obj * services: Services -> Task<obj>  // also Apply0, Apply2, and Apply3
```

The arguments are one set, because in i they are one: `f(a, b)` passes the set `(a, b)`, and a function can
receive it whole or spread it into another call. Allocating that value for every call would be wasteful, so a call
with up to three positional arguments uses `Apply0` to `Apply3`, which by default build the value and call `Invoke`.
Compiled functions override them and never build it.

The last parameter is how `<-` works. `Services` is an immutable linked list:

```
Services(#Fail) ──► Services(#Clock) ──► Services(Console) ──► null
```

- `e <- (x)` evaluates `e` with `x` pushed on the front.
- A branch that declares `<- (clock : #Clock)` searches the list for the first entry made by the constructor `#Clock`.
- A call passes the current list on.

That is all. There is no global state, so two calls can use different services at the same time, and an inner
provider hides an outer one simply by being nearer the front. The search cannot fail: the type checker proved that
a provider exists.

Notice that the list is passed by the **caller**. A function value does not remember the services that were
available where it was written. Compare a closure, which does remember the variables around it. i has both, and they
are deliberately different.

## What is not here

Arrays, strings, files, `raise`, coroutines, and tasks are the business of the
[standard library](../../pkgs/std), which reaches .NET through C# regions like any program. The runtime holds only what
compiled code itself needs: values, functions, services, the scheduler, the operators, `show`, hashing, cancellation,
and the conversions at the boundary of a region. A good test of a language design is how short that list can be.

## Waiting

A function can wait: for time, input, output, or another task. It must not hold a thread while it does, or a program
could only wait for as many things as it can have threads. So an i function that can wait is a
[runtime-async](https://github.com/dotnet/runtime/blob/main/docs/design/specs/runtime-async.md) method of .NET 11,
which returns `Task<obj>`. The runtime sets its frame aside when what it awaits is not ready, and continues it later.
The [compiler](../I.Compiler/README.md#which-functions-can-wait) finds those functions; the others are ordinary
methods. `Function`, through which a value is called, always returns a task.

A region is part of this when its signatures say so. A method that returns a task is awaited, and a delegate that
returns one is an i function that can wait. A delegate that returns no task cannot wait, so the thread waits with it.
The standard library uses only the first two.

### Calls in tail position

A runtime-async method cannot use the `tail.` prefix of .NET. Where a plain call would let a chain of tail calls grow
the stack without bound, the function returns a `Pending`, a call that its caller is to make, and the caller loops
until it has a value. Only calls that need it pay for it: see the
[compiler](../I.Compiler/README.md#calls-in-tail-position).

## The scheduler

`Scheduler` runs the tasks of a program. It has the design of [Go](https://go.dev/src/runtime/proc.go), which the schedulers
of Tokio and of ZIO share. A thread needs a `Processor` to run i code, and there is one for each processor of the
computer. Each thread has a 256 MB stack, because recursion is the only way to repeat. A task that waits is on none.

**Finding work.** Each processor has a queue of its own. A task that starts or wakes another adds it there, where no other
thread gets in the way. The one that was added last runs next, so two tasks that hand values to each other stay on one
processor. A thread whose queue is empty takes half of the queue of another. When there is new work and a processor is
idle, one more thread is woken, unless one already looks for work; it wakes the next when it has found some. Two
queues belong to all processors: `woken` for what a timer or the network has woken, which goes first, so that a task
that mostly waits is not held up by those that compute; and `turns` for what has been preempted, which goes last. Every
61st pick reverses that, so that nothing can be kept out.

**Sleeping.** A thread that has found no work sleeps, and does not spin first. The threads of the .NET
thread pool, which hand over what arrives from the network, do not spin either: `Runtime.Run` sets
`System.Threading.ThreadPool.UnfairSemaphoreSpinLimit` to 0, unless the program has set it. An HTTP server that answers one
connection then uses 52 µs of processor time for each request instead of 155, and answers 5% to 10% more of them. The
price is that two tasks that do nothing but hand values to each other take about 15% longer, because the system has to
wake a thread more often.

**Changing hands.** A thread that cannot go on hands its processor to another thread, and continues when it is given one
again. This is the only mechanism for everything that follows.

**Preemption.** A monitor thread sleeps while no work waits. Otherwise it looks every 10 ms for a processor that has run
the same task since it last looked, and asks that task to yield. A function that can wait, and a function that can come
to call itself, asks `Scheduler.Preempting` where it starts, which is one read of a field. On a naive `fib`, which does
nothing else, it costs about 6%.

- A function that can wait returns, which gives the thread to the next task, and the rest of its task is queued. That is
  done after it has returned, so that no other thread runs the task before this one has left it.
- A function that cannot wait has its state on the stack of the thread, so the thread keeps it, hands over its processor,
  and sleeps until its turn comes again. So does a function that can wait inside a call through a delegate that returns
  no task, or deep in a recursion, which would be slow to set aside.
- A task cannot be asked inside a loop of a region. If it has not yielded by the next look, the monitor takes the
  processor away and gives it to another thread, as Go does with a system call. The loop then runs beside the others
  until it ends or enters a function.

The last two hold a thread for each task, so they happen only while there are fewer than 1,000 threads more than
processors. A thread that has had no processor for two seconds ends.

So a task that computes does not stop the others, however it computes. Measured on an M5 Pro with 15 cores: while 300
tasks compute in functions that cannot wait, the longest of 400 sleeps of 50 ms took 100 ms.

Each of those tasks holds a thread, and a garbage collection visits the stack of each. With 100 that allocate all the
time, the work takes 1.4 times as long as with a thread for each task and no preemption; with 10 or 300 there is no
such difference.

What it costs to start tasks and to hand values between them, in nanoseconds, on the same computer: `start` starts
10,000 tasks that do nothing and waits for them, `hand over` passes values between two tasks and back, `share` has five
tasks fill a queue that five others empty, and `tree` starts ten tasks that each start ten, down to 100,000.

| | start | hand over | share | tree |
|---|---|---|---|---|
| i | 220 | 800 | 210 | 530 |
| ZIO 2.1.22 on JDK 25 | 325 | 705 | 138 | 50 |
| Go 1.27.4 | 181 | 158 | 33 | 117 |

### Tasks

A task of i is a `Fiber`, as in [ZIO](https://github.com/zio/zio/blob/series/2.x/core/shared/src/main/scala/zio/internal/FiberRuntime.scala)
and [Effect](https://github.com/Effect-TS/effect), because .NET already uses the word `Task`. It is an object that knows
whether it has been cancelled, and it is the .NET `SynchronizationContext` of its code. Wherever that code waits, .NET
asks the context how to continue, so the rest runs as part of the same fiber, on the processor of whoever woke it.
Nothing goes through the thread pool of .NET, and a region finds the task that it is part of in `Fiber.Current`.

A fiber starts with the `AsyncLocal` values of the code that made it, as a `Task` of .NET does, and what it sets is seen
by the tasks that it starts and by nobody else. So a region can keep there what belongs to a task and all that the task
does, such as the transaction of `std/sql`.

Tasks that must take turns, such as those that change one variable, use `Permits`. A `SemaphoreSlim` of .NET does the
same, but continues who waited by way of the thread pool: ten tasks that change one `#State` then need 3,660 ns for each
change instead of 350.

A `Bubble` knows when none of its tasks can go on before another one does. It is the bubble of
[`testing/synctest`](https://pkg.go.dev/testing/synctest) of Go, and `clock.virtual` is made of it: when all wait, the
time of the next task that sleeps has come. A task counts as one that can go on unless the code that waits says
otherwise with `Bubble.Idle`, as queues, `Permits`, and `std/concurrency/tasks` do. So a wait that nobody has thought
of, such as for the network, keeps the time from passing, but never makes it pass too early. A task that is in no bubble
pays one comparison for each piece of it that runs. Code that reaches the real world, as `testing.real` does, leaves the
bubble for that time with `Bubble.Leave`.

How tasks belong together is not the business of the runtime:
[`std/concurrency/tasks`](../../pkgs/std/src/concurrency/tasks.i) starts fibers, cancels them, and waits for them to
end, with what any package can use.

### Cancellation

`fiber.Cancel()` says that the result of a task is no longer wanted. The task ends with an
`OperationCanceledException`, which no i code catches, and `ensure` runs its cleanup on the way out.

- **A task that waits.** A region passes `Fiber.Cancellation`, a .NET `CancellationToken`, to what it waits for. The
  source of the token is made when it is first asked for, so a task that never waits does not pay for it.
- **A task that computes.** The fiber knows its thread, and asks it what the monitor asks to preempt: the check at the
  start of a function then finds that the task is cancelled. No check was added for this. A loop of a region that calls
  functions of i checks itself, as those of `std/collections/arrays` do: `if (Scheduler.Preempting &&
  Scheduler.Preempt()) await Turn.Next;`.
- **A task that must finish something.** While `Shielded` is true, the token is one that is never cancelled, and the
  check passes. [`std/concurrency/scopes`](../../pkgs/std/src/concurrency/scopes.i) sets it for the time of a cleanup.

### Coroutines

`start(body)` must let `body` stop in the middle, at any depth of calls, and continue later. A fiber can already do
that, so a coroutine is a fiber that waits for its next `resume`, in
[`std/concurrency/coroutines`](../../pkgs/std/src/concurrency/coroutines.i): the two sides hand control to each other through
`TaskCompletionSource`, and neither holds a thread.

- **One shot.** `resume` claims a flag with `Interlocked.Exchange`, so a second call stops the program.
- **Nesting.** Each coroutine remembers who resumed it. `pause` walks that chain from the current fiber; if its own
  coroutine is not on it, it was called from outside, and the program stops.
- **Failures.** An exception in the body reaches the resumer, so a `raise` crosses coroutines like any call, and
  cancelling the resumer cancels the body.
- **Abandonment.** A `#Wait` that is never resumed is memory that nothing refers to, which the garbage collector takes.

`catch` does not need any of this. Its continuation is never resumed, so
[`std/failures`](../../pkgs/std/src/failures.i) implements it as a .NET exception with a unique tag: much cheaper, and
indistinguishable from the outside.

## Stopping

Overflow, division by zero, `panic`, a .NET exception, and misuse of a continuation are panics: they end the program.
They are not values and no i code can intercept them; a failure that a program is meant to handle is a `#Fail` service
instead.

A panic travels as an exception, as a failure and the end of a cancelled task do, so the cleanups run on its way. The
type tells them apart: a failure derives from `FailureException`, cancellation is an `OperationCanceledException`, and
every other exception is a panic. When two meet, because a cleanup or a second task ends badly as well,
`Runtime.Worse` says which goes on, and reports the panic that does not.

`Runtime.Run` is the outermost frame. It runs the program on the scheduler, prints an unhandled error with the places in
the i source, and returns the exit status. Each compiled function first calls
`RuntimeHelpers.EnsureSufficientExecutionStack`, so a recursion that is too deep is a panic like the others instead of a
crash of the process.

## Operations

The rest of the file is what compiled code calls directly: arithmetic with overflow checks, comparisons, string
concatenation, structural equality, and conversions to and from .NET. One of them repays a look.
`AreEqual` compares sets with an explicit stack instead of recursion, so that comparing two lists of a million
elements cannot overflow.
