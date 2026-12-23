# A regular expression engine

An engine after Ken Thompson: it follows all the ways to match at once, so it never backtracks. It supports
concatenation, `|`, `*`, `+`, `?`, groups, `.`, and character classes. It shows a syntax tree as a union of nominal
types, a parser written as patterns on a list of characters, failures that the caller catches, and immutable sets and
folds where other languages change state.

| Module | Contents |
|---|---|
| [`syntax`](src/syntax.i) | the syntax tree |
| [`parser`](src/parser.i) | from a pattern to a tree |
| [`compiler`](src/compiler.i) | from a tree to the program of a small machine |
| [`matcher`](src/matcher.i) | the machine |
| [`main`](src/main.i) | the demonstration |

```console
$ i run examples/regex
```
