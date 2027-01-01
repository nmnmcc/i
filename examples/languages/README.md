# Languages of your own

A region is a call: `--- machine Door` and the lines below it are `@machine("Door", "...")`. So a language is a function that
takes the rest of the divider and a text, and returns the syntax of definitions. The compiler calls it during expansion. The standard library uses the same interface for `html`.

| Module | Contents |
|---|---|
| [`machines`](src/machines.i) | a language for state machines, whose states become types |
| [`text`](src/text.i) | a language for texts with values in them |
| [`main`](src/main.i) | a door and a letter about it |

A door that is locked has no `open`, and the type checker knows it, because `machine` gives each state a type and each event a
function that takes only the states with this event. With `print(show(open(#Locked())))` in `main`, the program does not compile:

```console
main.i(36,25): error I0405: Argument 1 must be #Closed, but it is #Locked.
```

Both languages need the service `#Compiler`, which every function that the compiler calls can have:

- `parse` reads the i code in the text. The template language finds what is between `{{` and `}}`, and leaves the rest to i.
- `at` says where in the text a piece of syntax comes from. An error is then reported there, and an editor shows the type of
  `door` in the letter, completes its name, and renames it together with the parameter on the divider.

A language reports mistakes in the same way, with `syntax.error` at a place. This is what a line `Locked kick` in the region gives:

```console
main.i(15,1): error I0704: A transition is a state, an event, and the next state, such as 'Closed open Open'.
```

```console
$ i run examples/languages
```
