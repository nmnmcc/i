# A Scheme interpreter

An interpreter for a small subset of Scheme. It runs several programs, one of which is an evaluator written in that
subset, and prints the value of each form that has one.

## What it demonstrates

- **Values as unions.** A Scheme value is one of several nominal types, and the compiler checks that the functions that
  describe errors handle every case.
- **Functions as branches.** The evaluator recognizes special forms by matching the shape of a list, with guards where
  the shape is not enough.
- **Services instead of global state.** The heap of the interpreter is behind the service `#Machine`, so the inferred
  types show which functions read or change it.
- **Failures as a service.** An error in a Scheme program is raised with `raise`, and `catch` ends only the form that
  failed.
- **The standard library.** Lists, maps, options, and strings do the work that is not specific to Scheme.
- **Files as a part of the program.** The programs are Scheme files. `@read("programs")` reads them while the interpreter
  is compiled, and `i run` compiles it again when one of them has changed.
- **A project with modules.** Each module exports only what the others use.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | runs each program on a new machine and prints the results |
| [`programs`](src/programs.i) | the Scheme programs, from the files of the directory [`programs`](programs) |
| [`values`](src/values.i) | Scheme values, errors, and conversion between Scheme lists and i lists |
| [`reader`](src/reader.i) | source text to tokens, and tokens to values |
| [`syntax`](src/syntax.i) | the shapes of special forms, `define`, and `let` |
| [`evaluator`](src/evaluator.i) | special forms and the application of procedures |
| [`builtins`](src/builtins.i) | the primitive procedures |
| [`machines`](src/machines.i) | the heap and the global names, as a service |
| [`printer`](src/printer.i) | values and errors as text |

## Limitations

- The reader has no notation for dotted pairs.
- Locations in the heap are never freed, so memory grows with the number of procedure calls.
- Integer overflow stops the whole interpreter, because an i program cannot handle it.

```console
$ i run examples/lisp
```
