# Macros

A macro is a function from syntax to syntax that runs while the program compiles. It is an ordinary function: a module
exports it, and another invokes it with `@`.

| Module | Contents |
|---|---|
| [`control`](src/control.i) | three macros |
| [`main`](src/main.i) | their use |

```console
$ i run examples/macros
```
