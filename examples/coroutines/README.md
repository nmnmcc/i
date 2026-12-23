# Coroutines

`start` runs a function until it pauses. The rest of the function is a value that can be resumed once. With that one
primitive, a generator and a conversation that waits for its answers are a few lines of i.

| Module | Contents |
|---|---|
| [`generators`](src/generators.i) | a function that pauses with each number |
| [`dialogs`](src/dialogs.i) | a function that pauses with each question |
| [`main`](src/main.i) | the entry point |

```console
$ i run examples/coroutines
```
