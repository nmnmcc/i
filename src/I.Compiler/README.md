# I.Compiler: from text to a .NET assembly

| File | Role |
|---|---|
| [`Syntax.fs`](Syntax.fs) | the syntax tree and diagnostics |
| [`Parser.fs`](Parser.fs) | text to syntax tree |
| [`Tokens.fs`](Tokens.fs) | the tokens of a text and their places, for the formatter and the index of names |
| [`Index.fs`](Index.fs) | every name of a module, with its place and what it stands for |
| [`Unused.fs`](Unused.fs) | names that are bound, imported, or defined and never used |
| [`Modules.fs`](Modules.fs) | the names of a module, and the order of modules |
| [`Project.fs`](Project.fs) | reading `i.toml` |
| [`Reads.fs`](Reads.fs) | what a program has read while it was compiled, and whether it is still the same |
| [`Language.fs`](Language.fs) | the regions of a file, and the interface of the compilers of C# and F# |
| [`Format.fs`](Format.fs) | the [one layout](../I.Cli/README.md#layout) of source text |
| [`Structs.fs`](Structs.fs) | the structs and unions of .NET that stand for types of i |
| [`Types.fs`](Types.fs) | what a type consists of |
| [`Emptiness.fs`](Emptiness.fs) | whether a set has a value, the one question behind the rules about types |
| [`Algebra.fs`](Algebra.fs) | unions, functions, needs, and type arguments |
| [`Interop.fs`](Interop.fs) | conversions between i types and .NET types |
| [`Signatures.fs`](Signatures.fs) | the .NET types that a region sees for the types and functions of i |
| [`Check.fs`](Check.fs) | names, types, and needs |
| [`Emit.fs`](Emit.fs) | IL generation |
| [`Macro.fs`](Macro.fs) | syntax as values, and expansion |
| [`Compiler.fs`](Compiler.fs) | the pipeline that joins them |
| [`../../pkgs`](../../pkgs) | the packages that come with the toolchain; they lie beside the compiler |

This page follows the data: parsing, then types, then checking, then code generation, then the two features that
reach outside (macros and .NET).

## 1. Parsing a language without keywords

The tree has very few kinds of expression: literal, name, set, call, function, block, key access, and
`<-`. Operators, `&&`, `||`, and `|>` are turned into calls by the parser, so no later stage knows they exist. That
is the cheapest possible place to remove a feature.

The parser is written with [FParsec](https://www.quanttec.com/fparsec/), so it reads like the grammar: a rule of
the language is a value, and `<|>`, `many`, and `sepEndBy` combine rules. There is no separate lexer. Each token
parser also skips the white space and comments that follow it.

**Tokens** are the longest possible, so `<-` is never read as `<` and `-`. `exactly` accepts a symbol only when no
longer symbol starts at the same place.

**Separators.** i programs have no `;`. A line break ends a statement when the previous token can end one, the next
token cannot continue one, and the innermost open bracket is not `(` or `[`. So a line that starts with `|>` or `+`
continues the line above, and a line that starts with `(` begins something new. The parser keeps the three facts
that this takes in its user state, and every token parser asks `lineEnds` before it reads. The rule is in one place,
and you can predict it without reading it.

**Two places need lookahead.** Without keywords, `(a, b)` might be a set or the start of a function:

```i
(x, y)       // a set
(x, y) { x } // a function
```

`startsFunction` skips to the matching `)` and looks at the next token. Similarly, `x : T = e` is a binding but `x`
alone is an expression; `statement` tries to read a pattern followed by `=`, and if it cannot, backtracks and reads
an expression.

**Names.** [`Index.fs`](Index.fs) walks the tree once and lists every name that is written: its place, and what it stands
for, such as a parameter, a definition of a module, or the label of a field. The tree does not say where a label stands,
so the walk asks the tokens: in `(day = 14)`, it is two tokens before the value. The report of names that nothing uses
rests on this list. A test compares it with the tokens of every file in the repository, so no name can be left out.

## 2. Types as sets

[`Types.fs`](Types.fs), [`Emptiness.fs`](Emptiness.fs), and [`Algebra.fs`](Algebra.fs) are the mathematical core. They know
nothing about programs.

```fsharp
type Ty =
    | Atom of string                       // Int, Float, String
    | Con of Def option * Key list * Ty list   // a set, made by a constructor or not
    // a set with '..'
    | Open of Key list * Ty list * positions: Ty * labels: Ty * optional: (string * Ty) list
    | ArrayOf of Ty
    | Union of Ty list                     // Union [] is Never
    | Where of Ty list * Ty list           // in each of these types, and in none of those
    | FunctionType of Var list * Signature list
    | App of Def * Ty list                 // a named type, not yet expanded
    | TVar of Var
    | Foreign of string
```

Everything the checker asks about types is one question: **does a set have a value?**

| Asked | Means |
|---|---|
| does A fit B? (`Fits`) | does no value of A lie outside B? |
| are A and B separable? (not `Meets`) | does no value lie in both? |
| is A empty? (`IsEmpty`) | does no value lie in A? |

`hasValue inside outside` answers it: is there a value in every type of `inside` and in no member of `outside`? It takes
one member of each type of `inside`, which leaves a few sets, arrays, literals, or functions, and looks for a value among
them.

### Sets with several keys

For `Int` or `String` it is membership. For sets it is subtle. Consider pairs:

> Does `(Bool, Bool)` fit `(#True, Bool) | (#False, Bool)`?

Yes: together the two rows cover every pair. Now:

> Does `(Bool, Bool)` fit `(#True, #True) | (#False, #False)`?

No: `(#False, #True)` is in neither. Comparing key by key is not enough, since each key of the left side *is* covered
by the union of the rows. A value outside a row misses it at *some* key. So `escapes` takes the first row and splits what is
left into cases: outside at the first key, or inside there and outside at the second, and so on. Each case is a set with
smaller types at its keys, for which the next row is asked. In the second question, one case leaves `(#False, Bool)` after
the first row. After the second row, `(#False, #True)` is left of it, which is the counterexample.

The cases have no value in common. That matters, because cases that overlap multiply with each row: for the 1,024 rows of
ten `Bool`, a prototype with such cases had not ended after a minute. The compiler takes 0.2 seconds. A row that meets
nothing of a case is passed over.

### Sets with other keys

`(name = String, ..)` holds sets with any other keys. `Open` keeps the keys that are written, the type of any further position,
and the type of any other label, which is `Never` where there can be none. So `(Int, ..String)` is
`Open([ 0 ], [ Int ], String, Never, [])`, and `(..)` is `Open([], [], Any, Any, [])`.

The last part, `optional`, has labels that a set can lack, and that have types of their own if it has them. A program cannot
write it in a type. It says which sets a function with defaults takes: with `size = s : Int = 0, .. = rest : String`, those in
which `size` is missing or an `Int`, and every other label is a `String`. A label of the type `Never` is one that no set has.
A prototype listed the sets with and without each such label instead. It had not checked a call that passes on unknown labels to
a function with eight defaults after 19 seconds. The compiler checks that program in 0.31 seconds, as it does without any
defaults, and in 0.32 seconds with forty.

The rows above work on a list of keys, and the keys of these sets have no end. But two keys that no type writes are alike. So
`isLeftOfSets` compares the types at the keys that at least one of them writes, once for each number of positions up to the
largest that is written, and stands for all other keys with *one more* position and *one more* label. A key that only the
types outside write may be missing from a set, so each entry of a row says whether it can be, and a set without a key is
outside of every type that writes it.

A call to such a function is a matter of cases as well: how many positions there are, and which of them are given by name,
decides where each value goes. `casesOf` in [`Types.fs`](Types.fs) lists these cases, and everything that asks what a function
accepts goes through it.

### Data

`Data` is the set of values without functions, and it could be written as a recursive type, if the constructors of all modules
could be listed. `isLeft` does not need the list. The other types of a question say of which kind a value is, and for one kind
`Data` is simple: `Array[Data]`, a constructor with `Data` at each key, or `(..Data, .. = Data)`. So `Data` is replaced as soon
as the kind is known. That `List[Int]` fits it takes one step through the list, as [Recursive types](#recursive-types) says.

A type parameter beside it stays, as in `A & Data`, which is how a function says that it compares what it receives.

### Intersections and differences

`A & B` is `Where([ A; B ], [])`, and `A - B` is `Where([ A ], [ B ])`: the same two lists as those of the question, so
`hasValue` only has to append them. What a program can do with such a value is another matter: a set has keys, and
`Where` has none. `Members` therefore writes it as sets where it can. `(Int, Bool) - (0, #True)` becomes
`(Int - 0, Bool) | (0, #False)`, split like the rows above. What nothing simpler says stays, such as `Int - 0` or `A & Int`,
and `Kinds` gives those who only want to use such a value what it is: an `Int`.

A recursive type would be written out without an end this way. So at the keys of a set its name stays, as in
`#Cons(Int, List[Int] - #Nil)`, until somebody asks for the members of that key.

### Recursive types

```i
List = [A] #Nil | #Cons[A]
#Cons = [A](A, List[A])
```

Asking whether one list type fits another asks the same question again, one level down. Values are finite, so if there is
a value at all, there is one that is found without asking the same question on the way. `hasValue` therefore keeps the
questions that it is answering on a *trail*, and says **no** when one comes back.

Each answer is kept, so a type that occurs many times is studied once, and names of names of names cost no more than their
number. A value that was found is final. That there is none can rest on a question further up the trail, whose answer is not
known yet. Such an answer waits in a table (`tentative`) until that question is answered: if it has no value, the answers
that wait for it are final too, and if it has one, they are forgotten and found again when they are needed.

While a question is open, only its absence of values may rest on an assumption. Where more follows from an answer, such as
that a row can be passed over or that a member of a union adds nothing, the compiler asks `hasNone`, which counts only what
is certain.

[`TypeTests.fs`](../../tests/I.Tests/TypeTests.fs) compares the answers with lists of values, and for recursive types with a
tree automaton. The automaton is exact but looks at all types at once, so it serves as a judge and not as a compiler.

### Functions and needs

A function type is a list of branches `input <- needs -> output` that all hold. `Apply` answers "what comes out if I
put this in?": the input must fit the union of the branch inputs, and the result is the union of the outputs of the
branches that could be selected. Function subtyping is then one sentence, "`f` fits `g` if applying `f` to each
input of `g` gives something that fits", and the familiar rule that inputs compare in reverse follows by itself.

A `Need` is a set of services plus variables such as `..N`. `Merge` combines the needs of two pieces of code. If both
require `#Fail`, it requires `#Fail` of the union of the error types, which is how error types accumulate without
being declared.

## 3. Checking

[`Check.fs`](Check.fs) walks the tree. Its central method is

```fsharp
Expr(e, environment, hint) : type * needs
```

It returns a type and what evaluating the expression requires. The `hint` is what the context expects. It flows
downward only, and it is only ever used to type a function or a set that could not type itself. This is
**bidirectional checking**, and it is why most programs need few annotations while error messages stay local.

### Where an input type comes from

- **From outside.** In `arrays.map(numbers, (n) { n + 1 })`, the signature of `map` says what `n` is. `Cases`
  checks each branch against the expected input.
- **From inside.** In `area = (#Circle(radius = r)) {...}`, nothing outside says anything, so `Heads` reads the
  patterns.

### Exhaustiveness is subtraction

A pattern is a set too: `Matched` returns the values that it matches. So `Cases` needs only the algebra. It keeps `rest`,
initially the input type. If `rest` and the set of a branch have no common value, the branch is unreachable. Otherwise
bind the names, whose types come from `rest`, check the block, and subtract the set. A guard is not certain to hold, so a
branch with one subtracts nothing. If anything remains at the end, it is the missing case, and it is printed.

Since every type can be subtracted, this is exact: after the branch `(0)`, an `Int` is `Int - 0`, and a second branch `(0)` is
found without a rule of its own. Only the cost needs care. A function can have thousands of branches with literals, and
removing them one after the other takes quadratic time, so `Cases` collects them and removes them together.

### Recursion

The block checker first records which definitions mention which, and groups the ones that are mutually recursive
with Tarjan's algorithm. A group without written types is solved by **iteration from the bottom**. Take

```i
fact = (0) { 1 } & (n : Int) { n * fact(n - 1) }
```

Round 0 assumes `fact : (Int) -> Never`. In round 1 the first branch yields `1`; the second multiplies `n` by
something of type `Never`, which contributes nothing. So the result is `Int`. Round 2 assumes `(Int) -> Int`, finds
`Int` again, and stops. If a group does not settle within a few rounds, the compiler asks for a written type rather
than looping.

The same grouping enforces evaluation order: using a value before it exists is a compile-time error.

### Type parameters

For `first = [A](items : Array[A], d : A) {...}`, a call `first(arrays.of(1, 2), "none")` collects what `A` receives, `Int`
and then `String`, and unites them: `A = Int | String`. `Bounds` records lower and upper bounds, and `Arguments`
decides in which order to check the arguments, so that one argument can inform the next (a list before the function
that is mapped over it).

Inference here is a guess, and guesses may be wrong. That is safe, because the call is then verified with `Apply`
like any other: a poor guess produces an error, never an unsound program.

### Facts

The checker does not build a second, typed tree. It writes the few things the code generator needs into side tables
(`Facts`), keyed by the identity of the syntax nodes: which constructor a pattern names, which types can reach a
type test, which services a branch receives.

## 4. Generating IL

[`Emit.fs`](Emit.fs) receives a program that is known to be correct, and can therefore be simple. Types are erased:
every value is an `object` (see the [runtime](../I.Runtime/README.md)).

| Source | Generated |
|---|---|
| a function | a class derived from `Function`, with a field for each captured variable |
| a function called where it is written, as in `x \|> (...) {...}` | branches inline, no closure |
| `a + b` | a call of `Operations.Add` |
| a call of a definition by its name | a direct call of a method that has one parameter for each argument |
| a tail call of a definition to itself | assignments to the parameters and a jump, so it is a loop |
| another call in tail position | a direct call, or a call that is left to the caller; see below |
| a call of a constructor | the set, allocated in place |
| `e <- (a, b)` | a new services list with `a` and `b` in front, used while emitting `e`; no set is made |

The second row matters most: it is how i spells `if` and `match`, so it must cost nothing extra.

The fourth row is why the arguments of a call are usually not a set at run time, although in the language they
are one. A definition whose branches all take the same number of positional arguments gets a method such as
`sum(object n, object total, Services services)`. The class still overrides `Invoke`, for the places that pass the
function as a value: it unpacks the set and calls the method. For up to three arguments, `Function` also has
`Apply0` to `Apply3`, so that calling an unknown function allocates nothing either.

Definitions at the top level are evaluated once, so they are static fields, and their methods are static. Only
functions inside functions are closures. Mutual recursion between closures needs a small trick: all closures of a
block are created first and their fields are filled in afterwards.

The definitions of each module are evaluated by a method of its own, one after another in the order of the
dependencies. .NET does not optimize a very large method, and then saves every local variable at every place where the
method waits, so one method for the whole program grows with the square of its size: the tests of `std` in one method
started in 0.47 s and made a native executable of 28.9 MB, instead of 0.10 s and 25.2 MB.

### Which functions can wait

C# and F# make a method asynchronous when its author says so, with `async` or `task { }`, because even an `async`
method that never waits costs several times as much to call. i has nothing to say: the compiler sees the whole program
and finds out. A function can wait if it calls a function value, or a method of a region that returns a task, or a
function that can wait. Every other function is an ordinary method, exactly as if nothing in i could wait.

The emitter runs over the program twice. The first pass treats every function as one that can wait, records what each
calls, and is thrown away. From those calls follows which functions can wait, and the second pass emits the program.
One piece of code classifies the calls in both passes, so the analysis cannot disagree with the code.

A function that can wait is a runtime-async method of .NET: it returns `Task<object>`, and a call awaits it. It gives
its thread back while it waits, without a state machine in the generated code. Where it starts, it also asks whether
the scheduler wants it to [yield](../I.Runtime/README.md#the-scheduler), as does a function of the other kind that can
come to call itself, because every loop of i passes through there.

### Calls in tail position

A chain of tail calls must not use up the stack:

- A definition that calls itself jumps to its start.
- A call that names a function which can never call the current one again is an ordinary call. Such calls stack at most
  as high as there are functions in the program, and an error names the places that led to it.
- Any other call of a function that cannot wait has the `tail.` prefix.
- A runtime-async method cannot use `tail.`. There, any other call returns a `Pending` value, which holds the function
  and its arguments, and the caller makes the call.

One thing cannot be erased. A pattern such as `n : Int` on a value of type `Int | String` must be decided at run
time. `test t u` generates a method that answers "this value is known to be in `t`; is it in `u`?", looking only as
deep as needed to tell the two apart. The checker has already rejected cases that no run-time test could decide.

The result is written with `PersistedAssemblyBuilder`, so `i run` loads it from memory and `i build` writes the same
bytes to a file. The test suite runs every accepted example through the IL verifier.

The assembly carries a portable PDB, so a runtime error lists places in `.i` files and a .NET debugger can set
breakpoints in them. The JIT of .NET loses most of those places when it optimizes, so a debug build, the default,
turns its optimizer off for i code. `--release` turns it on. The runtime library is optimized either way.

A debug build of tests also notes which statements run: before each, it sets one element of an array of booleans
(`Notes`), and the constant that names their places is given to `Coverage` of the runtime. What `@` calls is compiled in
the same way and runs in the compiler, so what it has reached is already set when the program starts. The tests of `std`
take as long with the notes as without them, 2.4 s.

## 5. Macros

`@f(x)` calls an ordinary function while the program compiles. A parameter of type `#Syntax` receives the syntax of its
argument, and a function that has one is a macro. There is no macro language.

```i
unless = (condition : #Syntax, body : #Syntax) {
	`{ ~condition |> (#True()) { () } & (#False()) { ~body } }
}
```

Three steps make this work.

1. **Syntax is a value.** `encode` and `decode` translate between the F# syntax tree and `#Syntax(kind, text,
   children)` by reflection over the types in `Syntax.fs`. A new node in the tree is visible to macros without any
   further code.
2. **A template is construction.** `` `{ ... } `` is rewritten into nested calls of the `#Syntax` constructor, with
   `~x` left as the expression `x`. After this step no later stage knows that templates existed.
3. **Expansion is compilation.** To run `@unless(...)`, the compiler gathers the definitions that `unless` uses,
   compiles them with the pipeline you have just read, loads the assembly, and calls the function.

The checked type of the function says what each parameter receives. A function is compiled once for all calls that give it
syntax and literals, because a function value takes its arguments in any form; the type checker checks each form once. An
argument that is evaluated early becomes a part of the call, so such a call is compiled for itself, with the definitions that
the argument uses. A result that is not syntax is written into the program as an expression, with the type that the call would
have at run time: `written` turns a value of `Data` into syntax, as `encode` does for a part of the tree. Compiling a small
function takes 2 to 3 ms, and one that uses 180 definitions of `std` 70 ms, on an M5 Pro.

A type that an invocation gives, as in `@schemas.of[#Book]()`, is syntax as well. `Syntax` adds the definitions of the types that
it mentions, as far as the module could use them itself. Nothing is inferred for a macro: expansion comes before types.

**A call can read files.** `expand` of [`std/host`](../../pkgs/std/src/host.i) makes a call that needs services, as `run`
does for `main`. It is ordinary i, and its signature is the only place that says what such a call can need. It tells the
compiler each path before the call reads it. The compiler notes a digest of what is there, and the unit of the module
keeps the digests: a session analyzes the module again when one of them differs, and a build compares them before it asks
MSBuild. So `std/host` and what it imports are analyzed before every other module that has a call of `@`. A function that
needs services takes 17 ms to compile on an M5 Pro, and a call of it less than 1 ms.

**A region is a call.** `--- name argument` and the lines below it are `@name("argument", "text")` (Section 7.4), and nothing else
in the compiler knows about languages: `withRegions` in [`Compiler.fs`](Compiler.fs) writes the calls into the module, and
`link` in [`Modules.fs`](Modules.fs) makes each call at the top level in its turn, because the call can mention the names above it
and defines names for what is below. The service `#Compiler` is what the compiler offers to such a function. `parse` is the
parser of i, so a language that is written in i uses i for the parts that are i code. `compile` is the way to C# and F#.

**Places are the whole interface to an editor.** `parse` and `at` give syntax a place in the text of the region. It is not a
part of the value, so a macro cannot see it, but errors, hover, renaming, and completion rest on it: a text that `parse` has read
at its own place is i code of the file, with tokens and names like any other. To complete a name, the editor puts one at the
cursor and lets the language read the text again.

The first call that a process makes takes 0.1 s on an M5 Pro, because .NET compiles what makes calls then. `i check` of a program
that prints a line takes 0.5 s.

**Hygiene.** A name that a template binds gets a suffix containing `#`, which no source program can write, and a
fresh number in every expansion. So a macro's `value` can never capture yours.

## 6. Calling .NET

i has no member access to .NET. A program writes C# or F# in a region (Section 6.4), and the public methods of the
region are names of the program. The method signatures are the whole declaration: [`Interop.fs`](Interop.fs) finds the
conversion of each .NET type, `Check` its type in i, and `Emit` generates a `Function` class around the method, so it is a
value like any other function. In the other direction, [`Signatures.fs`](Signatures.fs) finds the .NET type of each type of i
that a region mentions, and of the functions that it calls, which it receives as delegates.

A nominal type is a struct there, and a union with a name is what `union` declares in C# 15: a struct with a constructor for
each case and the case in `Value`. [`Structs.fs`](Structs.fs) writes both into an assembly of their own, whose name is the
hash of the definitions, so two modules that see the same type see the same struct. A union boxes its case, which takes 24
bytes for one with a number, but it can contain itself, and C# checks that a `switch` forgets no case. The conversions are methods, one for each type
and direction. Returning an `Option<long>` and matching it takes 14 ns on an M5 Pro, as much as making and matching the
`Option` in i, where calling back one of two functions takes 44 ns.

An array of i is an `object[]`. A region sees it as an `ImmutableArray<T>` without a copy if its elements are values of i
for .NET as well, which is so for a type parameter. The elements of an `Array[Int]` are objects to i and numbers to .NET,
so that array is converted, at 0.7 ns for each element on an M5 Pro, and 4 ns in the other direction, which makes the
objects.

A signature does not say whether a method reads a file. `Check` therefore adds the need `#Foreign` to the type of a
function from a region that is not `pure`. The service is a value without content that only the entry point constructs, so
the permission costs an argument, and everything else about it is the type system that is there anyway: what is checked
for `#Files` is checked for `#Foreign`.

## The pipeline

[`Compiler.fs`](Compiler.fs) joins the stages, one module at a time, each after those that it imports:

```
parse -> link -> compile the regions -> expand -> check
```

The result is a `Unit`: the statements of the module, their types, and its errors. It never changes. A `Session` keeps
the units, and analyzes a module again only if its text is another, a module that it imports has a new unit, or a file
has changed that a call of `@` in it has read.

An editor asks for more than errors. A unit also has `Facts`, the type of each name and of what stands before each `.`,
which the checker notes as it goes, and `Names`, the index of its names. `Analyze` with `only` stops at the modules that
one file needs, and `Try` analyzes one module with another text, for a question such as "what could be written here?",
without a trace in the session.

Linking gives every top-level definition a name that is unique in the program: `area` of the module `drawing/shapes`
becomes `area~drawing/shapes`, which no source can write. Then all modules can share one scope and one block. Generating
code starts when no module has an error.

One idea is worth stealing: the standard library is not special.
It is a project in [`pkgs/std`](../../pkgs/std) with an `i.toml` file, which the compiler loads as it loads yours.
Every package depends on it, and `i check pkgs/std` checks it by the rules that every package follows. Its modules join
yours:

```
{ predefined; { modules of the library; your modules; run(main) <- (#Foreign()) } }
```

The last expression calls `main` through [`std/host`](../../pkgs/std/src/host.i), an ordinary module whose signature says
which services `main` can need. That is the whole entry point. If the sources include test modules, the last expression
instead calls `main` of [`std/testing`](../../pkgs/std/src/testing.i) with every test.

A module imports what [`std/prelude`](../../pkgs/std/src/prelude.i) imports without writing it. The front end adds only the
items that the module mentions, and then [`Modules.prune`](Modules.fs) leaves out of every dependency the functions that
nothing reaches, with the regions that only those functions use. So a program pays for what it uses:
`print("hello")` compiles nine small regions, the one that runs `main` and those behind `raise` and the services that
`main` can need. Each region is compiled once and cached, so only the first program that a new toolchain compiles waits
for them, 1.8 seconds in place of 0.5. A program also leaves out the functions that only calls of `@` have used, such
as those behind `@schemas.of`: the assembly of [`examples/library`](../../examples/library) is 20% smaller for it, and its
native executable 7%.

### All errors, and only errors

A compiler that stops at its first error needs one run for each mistake. One that goes on without care reports, for each
mistake, everything that depends on it. Two rules avoid both:

- `Faults` collects the errors. A stage reports an error and goes on with the next expression, statement, or definition.
  A definition that does not parse is skipped to the line where the next one starts.
- What has an error is of type `Never`. That is the empty set, which is a subset of every type, so nothing that uses it
  can be wrong because of it. The algebra of types needs no special case.

A name is not reported as missing if its definition was skipped, or is in a region with an error that mentions it. The
tests hold the compiler to this: each of the rejected examples of the specification has exactly one error.
