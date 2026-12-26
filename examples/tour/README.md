# A tour of i

Start here. Sets and functions, recursion, services, failures, and arrays, in a few lines each. The other modules of
the program are imported by `main`, which is also how a larger program is put together.

| Module | Contents |
|---|---|
| [`shapes`](src/shapes.i) | sets, and functions with one branch for each kind of them |
| [`numbers`](src/numbers.i) | types as sets of values: literals, unions, differences, and data |
| [`calls`](src/calls.i) | functions that take keys they do not know |
| [`recursion`](src/recursion.i) | repetition |
| [`services`](src/services.i) | what a function needs from its caller |
| [`main`](src/main.i) | the entry point |

```console
$ i run examples/tour
```
