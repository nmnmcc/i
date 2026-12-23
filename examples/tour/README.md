# A tour of i

Start here. Data and functions, recursion, services, failures, and arrays, in a few lines each. The other modules of
the program are imported by `main`, which is also how a larger program is put together.

| Module | Contents |
|---|---|
| [`shapes`](src/shapes.i) | data, and functions with one branch for each kind of it |
| [`recursion`](src/recursion.i) | repetition |
| [`services`](src/services.i) | what a function needs from its caller |
| [`main`](src/main.i) | the entry point |

```console
$ i run examples/tour
```
