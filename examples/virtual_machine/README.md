# A virtual machine

Translates an expression tree into instructions for a stack machine, and executes them. It shows unions of nominal
types, patterns over a pair of values, maps and lists of the standard library, failures for the mistakes of a source
program, which the compiler checks to be handled, and a service through which the machine writes.

| Module | Contents |
|---|---|
| [`language`](src/language.i) | the source language |
| [`machine`](src/machine.i) | the instructions and their execution |
| [`compiler`](src/compiler.i) | from the source language to instructions |
| [`main`](src/main.i) | the demonstration |

```console
$ i run examples/virtual_machine
```
