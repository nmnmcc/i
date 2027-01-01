# Calling C from i

Run `i run examples/interop` from the repository root. A typed definition binds an i function to its C symbol.

```i
sqrt : (Float) -> Float = @extern("sample_root", pure = #True())
builder : () -> Builder = @extern("sample_buffer")
```

The compiler takes the signature from [native.i](src/native.i) and emits a prototype. Clang checks the definition
in [native.c](src/native.c) against that prototype. For example, `sample_root` takes an i value and a borrowed
service list, converts the value to a `double`, calls `sqrt` from the C math library, and returns an i value.

- [callbacks.i](src/callbacks.i) passes functions to [callbacks.c](src/callbacks.c). A callback can need a service,
  yield to another task, or fail. A zero result tells the caller to release its references and return zero.
- [machines.i](src/machines.i) wraps two operating system calls in a service so a test can supply another machine.
- [native.i](src/native.i) gives a C buffer a private type. Its last reference releases the buffer.
- [shapes.i](src/shapes.i) passes two nominal types across the boundary. [shapes.c](src/shapes.c) returns a value
  with the original constructor.

By default, `@extern` adds `#Foreign` to the services a function needs. Use `pure = #True()` only when the
signature describes all the effects of the implementation. The function always owns its arguments and borrows
the service list. See the [calling convention](../../SPEC.md#62--values).
