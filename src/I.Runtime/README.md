# I.Runtime: what exists when a program runs

Compiled i programs reference this library. It is one file, [`Runtime.fs`](Runtime.fs), and it answers four
questions: what is a value, how does a function get its services, how is a function paused, and what stops a
program.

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
first, then labels in ordinal order. Shapes are **interned**: `Shape.Get` returns the same object for the same
constructor and keys. So the test "is this a `#Circle`?" is one reference comparison, however many constructors the
program has. Field access by label is a search of a small array of strings.

## Functions and services

A function is a subclass of `Function`:

```fsharp
abstract Invoke: arguments: SetValue * services: Services -> obj
abstract Apply1: a: obj * services: Services -> obj        // also Apply0, Apply2, and Apply3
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

Arrays, strings, files, `raise`, and coroutines are the business of the [standard library](../../pkgs/std), which reaches
.NET through C# regions like any program. The runtime holds only what compiled code itself needs: values, functions,
services, the operators, `show`, hashing, cancellation, and the conversions at the boundary of a region. A good test of a language
design is how short that list can be.

### Pausing a function

`start(body)` must let `body` stop in the middle, at any depth of calls, and continue later. .NET has no
continuations, so there are two honest choices:

1. rewrite every function that might pause into a state machine, as `async` methods are rewritten; or
2. give the paused code its own stack, which is what a thread is.

The first is faster and changes the whole code generator. The library takes the second, in
[`std/coroutines`](../../pkgs/std/src/coroutines.i): about a hundred lines of C#.

A coroutine owns two semaphores, one to wake itself and one to wake whoever resumed it. Control is handed back and
forth like a baton, so only one of the two threads ever runs:

```
resumer                          coroutine thread
───────                          ────────────────
start ──────────────────────────► run body
Wait() (blocked)                    │
                                    │ pause(o): signal; wait
◄──────────────────────────────────┘
returns #Wait(o, resume)          (blocked)
resume(i) ──────────────────────► pause returns i, body continues
Wait() (blocked)                    │
                                    │ body returns a: signal
◄──────────────────────────────────┘
returns #Done(a)
```

Four details make it correct:

- **One shot.** `resume` claims a flag with `Interlocked.Exchange`. A thread can continue only once, so a second
  call stops the program.
- **Nesting.** Each coroutine remembers who resumed it. `pause` walks that chain from the current coroutine; if its
  own coroutine is not on it, it was called from outside, and the program stops.
- **Failures.** An exception on the coroutine thread is captured and rethrown by the resumer, so a `raise` crosses
  coroutines like any call.
- **Abandonment.** A `#Wait` that is never resumed would leave a thread blocked forever. What `resume` holds has a
  finalizer: when the garbage collector finds it unreachable, it wakes the thread with an exception that unwinds it.

`catch` does not need any of this. Its continuation is never resumed, so
[`std/failures`](../../pkgs/std/src/failures.i) implements it as a .NET exception with a unique tag: much cheaper, and
indistinguishable from the outside.

### Cancellation

The tasks of [`std/tasks`](../../pkgs/std/src/tasks.i) are threads, so they need one thing from the runtime: a way to tell
a thread that its result is no longer wanted. `Cancellation.Current` is the .NET `CancellationToken` of the current
thread. A region that waits passes it on, as `Cancellation.Sleep` does, and then ends with an
`OperationCanceledException`, which no i code catches. `ensure` runs its cleanup on the way out. A coroutine inherits
the token of the thread that started it.

Cancellation is cooperative: a thread that never waits is never stopped from outside.

## Stopping

Overflow, division by zero, `panic`, a .NET exception, and misuse of a continuation end the program. They are not
values and no i code can intercept them; a failure that a program is meant to handle is a `#Fail` service instead.

`Runtime.Run` is the outermost frame. It runs the program on a thread with a 256 MB stack, because recursion is the
only way to repeat, prints an unhandled error with the places in the i source, and returns the exit status. Each
compiled function first calls `RuntimeHelpers.EnsureSufficientExecutionStack`, so a recursion that is too deep is an
error with a message instead of a crash of the process.

## Operations

The rest of the file is what compiled code calls directly: arithmetic with overflow checks, comparisons, string
concatenation, structural equality, and conversions to and from .NET. One of them repays a look.
`AreEqual` compares sets with an explicit stack instead of recursion, so that comparing two lists of a million
elements cannot overflow.
