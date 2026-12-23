# How i works: a preface

This is a guided tour of a complete programming language implementation: a parser, a type checker, a code
generator, a macro system, and a runtime, in about 4,600 lines of F#. It is written for people who want to learn how
such a thing works. The language is small enough that you can hold all of it in your head, and the implementation is
small enough that you can read all of it in a few evenings.

The [specification](../SPEC.md) says *what* the language does. These pages explain *how* and *why*. A reference such
as `[4.3]` in the source code means Section 4.3 of the specification.

## The language in one page

A program is data and functions.

```i
#Circle = (radius = Float)
#Square = (side = Float)

area = (#Circle(radius = r)) { 3.14 * r * r } & (#Square(side = s)) { s * s }

main = () {
	print(show(area(#Circle(radius = 1.0))))
}
```

- `#Circle = (radius = Float)` defines a nominal type and a constructor with the same name. A definition without `#`,
  such as `Point = (Float, Float)`, is an alias.
- A function is one or more **branches** joined by `&`. Each branch is a pattern and a block.
- There is no `if`, no `while`, and no `return`. A branch chooses, and recursion repeats.
- There are no keywords at all.

Ask the compiler what it learned, without having written a single function type:

```console
$ i types shapes.i
#Circle : (radius = Float) -> #Circle
#Square : (side = Float) -> #Square
area : (#Circle | #Square) -> Float
main : () -> ()
```

`#Circle | #Square` is not something anyone declared. It is what `area` accepts.

## Three ideas

Almost everything in the implementation follows from three ideas. If you understand these, the rest is detail.

### 1. A type is a set of values

`Int` is the set of 64-bit integers. `#Circle | #Square` is the union of two sets. `Never` is the empty set.
"Can an `A` be used where a `B` is expected?" becomes "is `A` a subset of `B`?"

This one definition answers questions that usually need separate features. Exhaustiveness checking is set
subtraction: start with the input type, remove what each branch handles, and complain about what is left.

```console
$ i check missing.i
missing.i(7,7): error I0407: The patterns are not exhaustive. Missing: (#Triangle(base = _)).
    	s |> (#Circle(radius = r)) { 3.14 * r * r } & (#Square(side = a)) { a * a }
    	     ^
```

### 2. A function asks its caller for what it needs

```i
#Clock = (now = () -> Int)
stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }
log = (m : String) { print(stamp(m)) }
```

`log` never mentions a clock, yet the compiler knows that it needs one:

```console
log : (String) <- (#Clock) -> ()
```

The caller supplies it with `log("up") <- (#Clock(now = () { 42 }))`. This is dependency injection, checked
statically, with no container, no registration, and no runtime reflection. A failure is a service too
(`raise` requires `#Fail(E)` from its caller), so checked exceptions come for free.

### 3. One way to suspend

`start` runs a function until it calls `pause`, and hands you the rest of that function as a value. Generators,
scripts that wait for a player, and asynchronous code are ordinary library functions on top of it. The language
needs no `async`, `await`, or `yield`.

## The path of a program

```
source text
   │  Parser.fs      FParsec grammar, automatic ';', syntax tree
   │  Modules.fs     names of modules become unique, and modules become one block
   ▼
syntax tree
   │  Macro.fs       templates and '@' calls are expanded (by running them)
   ▼
expanded tree
   │  Check.fs       names, types, needs          uses Types.fs and Interop.fs
   ▼
checked tree + facts
   │  Emit.fs        IL, with all types erased
   ▼
.NET assembly   ──►  runs with I.Runtime
```

Each arrow is one function call in [`Compiler.fs`](I.Compiler/Compiler.fs), which is the best place to start reading.

Follow `area` through the pipeline:

1. **Parsing.** `area = (...) {...} & (...) {...}` becomes a binding of the name `area` to a function node with two
   branches. `r * r` becomes a call of the name `*`. There is no special node for operators.
2. **Expansion.** There are no macros here, so nothing changes.
3. **Checking.** Nothing outside says what `area` receives, so the patterns do: the first branch takes a `#Circle`,
   the second a `#Square`. In the first, `r` is a `Float` because the definition of `#Circle` says so. Both blocks
   yield `Float`. The result is `(#Circle | #Square) -> Float`.
4. **Code generation.** `area` becomes a class with an `Invoke` method that tests the shape of its argument.
   Written as C#, it is roughly this:

   ```csharp
   object Invoke(Data arguments, Services services) {
       object a = arguments;
       if (Position(a, 0) is Data { Shape: CircleShape } c) { object r = Label(c, "radius"); return ...; }
       if (Position(a, 0) is Data { Shape: SquareShape } s) { object x = Label(s, "side");   return ...; }
       throw NoMatch();   // unreachable: the checker proved that the branches are exhaustive
   }
   ```

## Where to read next

| Order | Page | You will learn |
|---|---|---|
| 1 | [I.Runtime](I.Runtime/README.md) | what a value is at run time, how services are found, and how a function is paused |
| 2 | [I.Compiler](I.Compiler/README.md) | parsing without keywords, types as sets, inference, IL generation, macros, foreign regions |
| 3 | [I.Cli](I.Cli/README.md) | the driver: diagnostics, output, and exit codes |

The runtime comes first because it is the smallest, and because knowing the target makes the compiler easier to
follow.

## What this implementation is not

It is the implementation that exists before the language can compile itself, and it chooses clarity over speed.
Every value is a .NET object, so integers are boxed; most calls allocate their arguments; a coroutine costs an
operating system thread. Measured on an Apple silicon Mac in December 2026, including runtime startup:

| Program | Time |
|---|---|
| naive `fib(32)` | 0.41 s |
| a tail-recursive loop of 100 million iterations | 3.48 s |
| 1,000 entities updated for 600 frames | 0.32 s |

Those numbers are the baseline that a future compiler has to beat.
