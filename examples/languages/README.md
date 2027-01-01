# State machines and text templates

Run `i run examples/languages` from the repository root. The program prints a letter about a door and the
state of the door after it closes and locks.

[The main module](src/main.i) calls two functions at compile time. Each takes strings and returns i syntax.
For example, these two lines describe the transitions of a door that can open and close.

```i
@machine("Door", "Closed open Open", "Open close Closed")
```

[The machine macro](src/machines.i) defines a type for each state, their union `Door`, and one function per event.
The full example adds a lock. The type of `open` accepts `#Closed`, so `open(#Locked())` is a type error.

[The template macro](src/text.i) takes a function signature followed by lines of text. It uses `#Compiler.parse`
through `syntax.expression` to read the i expressions between `{{` and `}}`. The generated function inserts
their values in the letter.

Both macros use [`#Compiler`](../../SPEC.md#71--invocation) to associate generated syntax with the string
arguments. Try replacing `"Locked unlock Closed"` with `"Locked kick"`. The compiler points to `Locked` and
explains that a transition needs a state, an event, and the next state.
