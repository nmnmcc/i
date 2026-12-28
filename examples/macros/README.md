# Macros

`@` calls a function while the program compiles. It is an ordinary function: a module exports it, and another calls it. If
one of its parameters has the type `#Syntax`, it receives the argument as syntax, and can return syntax that takes the
place of the call. Such a function is a macro. Any other parameter receives a value, and a result that is not syntax
becomes a constant of the program. The [Scheme interpreter](../lisp) reads files this way.

Write a macro only for what a function cannot do. The macros here see the names in their arguments, define names, and
reject a wrong value while the program compiles.

| Module | Contents |
|---|---|
| [`macros`](src/macros.i) | three macros |
| [`checksums`](src/checksums.i) | a table that is computed while the program compiles |
| [`main`](src/main.i) | their use |

```console
$ i run examples/macros
```
