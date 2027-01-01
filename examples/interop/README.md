# Calling C from i

Run `i run examples/interop` from the repository root. Each C region declares the i type and the C symbol of a
function. The compiler builds the matching `.c` file beside the module and checks the C declarations against a
generated header.

- [callbacks.i](src/callbacks.i) passes functions to [callbacks.c](src/callbacks.c). A callback can need a service,
  yield to another task, or fail. A zero result tells the caller to release its references and return zero.
- [machines.i](src/machines.i) wraps two operating system calls in a service so a test can supply another machine.
- [native.i](src/native.i) gives a C buffer a private type. Its last reference releases the buffer.
- [shapes.i](src/shapes.i) passes two nominal types across the boundary. [shapes.c](src/shapes.c) returns a value
  with the original constructor.

The functions in a `--- c` region need `#Foreign`. Use `--- c pure` only for a function whose type already describes
all its effects. In both cases a function takes ownership of its arguments and borrows the service list.
