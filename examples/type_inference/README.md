# Hindley-Milner type inference

Algorithm W for a lambda calculus with `let`. It shows recursive types, and two services that keep the algorithm close
to its description on paper: a substitution holds what the inference has learned so far, and a failure ends the
inference at the first type error.

| Module | Contents |
|---|---|
| [`syntax`](src/syntax.i) | expressions |
| [`types`](src/types.i) | types, type schemes, and how to write them |
| [`errors`](src/errors.i) | what can be wrong |
| [`substitutions`](src/substitutions.i) | the substitution and unification |
| [`inference`](src/inference.i) | Algorithm W |
| [`main`](src/main.i) | the demonstration |

```console
$ i run examples/type_inference
```
