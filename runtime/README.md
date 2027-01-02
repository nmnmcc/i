# The native runtime

The compiler supplies the [value interface](i.h) and [native helpers](native.h) to the C translation units
it builds. The generated program starts in [values.c](values.c). It initializes the constant tables and
runs its entry point under the [scheduler](scheduler.c).

## Linking

The compiler links archive members for the runtime functions a program uses. Unused function and data
sections can be discarded. The toolchain includes static libraries for decimal arithmetic, UTF-16 regular
expressions, compression, SQLite, HTTP/2 and TLS. The build inputs and licenses are listed in
[third-party notices](../THIRD-PARTY-NOTICES.md).

| Target | Default link |
|---|---|
| Linux with musl | Static, including libc, unless an `@extern` declaration requests an external library. |
| Linux with glibc | Static when the build has a static libc and the program uses neither the resolver nor companion C files. The system resolver can load host-specific name service modules. |
| macOS on Apple silicon | System libraries from macOS, including libSystem. The toolchain's own libraries are static. |

The compiler's own C files are known at build time. They use no host name services, so the
compiler itself can link statically with glibc. The package manager uses the host resolver.

The build detects the availability of `libc.a` on Linux. Set `STATIC_LIBC=no` when building with a
toolchain that requires a shared libc. Rebuild with `make clean` when changing compilers or link settings.
Use `readelf -d` on Linux or `otool -L` on macOS to inspect the result. Nix builds can retain store references.

Supply pkg-config names after the C symbol in `@extern`. The PostgreSQL module uses
`@extern("i_pg_open", "libpq", pure = #True())`. MySQL and MariaDB use `libmariadb`. The compiler requests
these libraries when the program uses an external function of that module. The system's clients can introduce
additional shared dependencies. A program using only SQLite needs neither client.

Some services read operating system data even in a fully static executable. Named time zones require
the zoneinfo database, usually supplied by `tzdata`. `TZDIR` selects another directory. HTTPS verification
uses system trust roots or a certificate authority supplied by the caller. Name lookup uses the host's
resolver configuration.

## Representation and ownership

An `I` is one machine word. An odd word holds a signed small integer. Larger integers, strings, sets,
functions, arrays and other heap values have an object header. A zero result signals a pending failure,
panic or cancellation. Use `i_unit` for the i value `()`.

- The caller transfers one reference per argument to an external C function. Return a reference, pass it
  on or release it with `i_drop`. Use `i_keep` when two operations need the same value.
- A function that is declared with `plain = #True()` borrows its arguments, and takes and returns numbers and Booleans as
  `int64_t`, `double` and `bool`. It has no `Services *` parameter. Another result is lent: it is a part of the first
  argument that is an `I`, and the function does not count it. Use this form for a short function that only calculates or
  reads. To fail, `return i_panic(...)` as elsewhere: the caller finds the reason and does not use the result. In the
  runtime, the names of these functions start with `i_n_`.
- The final `Services *` parameter of an external function is borrowed. Pass `i_keep_services(services)`
  when calling an i function with an `i_apply` helper. The helper consumes the function, arguments and
  services.
- Strings contain UTF-16 code units. `i_text` copies a null-terminated UTF-8 string. `i_c_string` consumes its
  argument and returns an allocated C string. It fails if the value contains an embedded null. Call `free`
  when you have finished using the result.
- A `Handle[T]` can own a C resource through `i_host`. Its release callback runs when the handle is freed.
  Code that closes a resource explicitly must also handle that final release.

The runtime reuses storage when a value has a single owner. Releasing a tree uses an explicit work list.
A separate pass handles cycles through mutable cells. `I_LEAKS=1` reports the count of live i objects on exit
and changes the exit status to 99 if any remain. It does not count independent allocations by C libraries.

An object has one of two kinds of counts. As long as only one task can reach it, its count is positive, and ordinary
instructions change it. `i_share` gives a value, and all that it refers to, a negative count, which several threads can
change at the same time with atomic instructions. If the last reference to a shared object is about to change it, the
object belongs to one task again. An atomic count for every object is simpler, but on an M5 Pro it makes new records 20%
and map inserts 11% slower. With several processors, whatever gives a value to another task calls `i_shared`. A
`Services` table is never shared: `i_copy_services` makes one for the other task.

A cell that one task can reach is in a list of its stack, and the collector of cycles looks at it without stopping
anything. A shared cell is in a list of the program, and its collector stops all processors at their next check.

What a running function needs most is reached from the address of its stack. Each stack is in a region whose address is a
multiple of its size. The end of the region has a `Here`, with the reason why functions are being left and the
`Processor` that runs the task: its free lists, its spare stacks and the task itself. A thread-local variable would do
on one thread. But C can keep the address of one while a task waits, and the task can go on in another thread. Code that
uses values of i must therefore run on such a stack, and not in a thread that C has started.

The tables of labels and shapes, and what a pattern has found out about shapes, only grow. Reading them needs no lock.

## Calling a function

The compiler places known arguments in declaration order. A direct entry can take up to four values in
addition to the closure and service environment. The general entry takes one set and places its fields
according to a constant plan. Both have the same C function type, so Clang can enforce a jump for a tail
call. A 64-bit word holds the indices of two tail-call locations for panic traces.

A shape describes a set's constructor and ordered fields. Generated shapes, labels and functions without
captures are read-only. The compiler initializes a shape's `to_source` function by address, even if that
function uses the same shape. A set made entirely of literals and other constant sets can live in the
executable. At module scope it can also contain functions and constructors. The compiler places the fields
in layout order and shares identical initializers. Only a value computed at startup needs a writable global
slot. The runtime also interns shapes built from values whose keys become known during execution.

The program starts with a read-only service table that grants `#Foreign`. A provider copies the table
before writing to it. Later providers can reuse a table that they own exclusively.

See [Section 6](../SPEC.md#6--interoperation-with-c) and the
[interoperability example](../examples/interop).

## The scheduler

A processor is a thread that takes a ready task, runs it until it waits, and takes the next. The program starts with one,
and starts more when tasks that take some time are ready and no processor is free. No more of them work at a time than
the computer has, or than `I_PROCESSORS` says.

Each processor has a [queue](scheduler.c) of the tasks that are ready. A task that starts or wakes goes to the queue of the
processor that does it. A processor whose queue is empty takes half of those of another one, and sleeps if there are none.
One that has more tasks than it runs wakes one that sleeps, and that one wakes the next. While tasks wait in a queue, a
thread asks the processors every millisecond to let the next one run.

What tasks share has a [lock](locks.c). `I_HOLDS` takes one until the end of its block, and a task that waits gives it up
until it goes on. So for code that has the lock, nothing changes between two waits. Queues, groups of tasks, and the
connections to a server have their own. All other C functions of the runtime that keep a state share one, which `i_lock`
and `I_LOCKED` take. They take it at their start, and call i code in `I_FREELY`, which runs without a lock. A task can take
a second lock for a few steps, but it cannot wait with two.

A lock is an integer that says whether it is free. A processor that finds it taken tries again for a few microseconds, and
then sleeps. It is calm while it sleeps, as it is when it waits for work or for a C function: it does not touch a value of
i. To look for cells that only refer to each other, a processor waits until all others are calm.

A C function that waits for something outside of i can do so in `I_BLOCKING`. Another processor then takes the place of its
own. The function must not use values of i meanwhile.

Each running task has a [stack](fibers.c). The runtime
reserves virtual memory and guards its lower boundary. It switches stacks at a wait or after a computation
uses its current budget. A switch stores the registers that a call preserves, and does not enter the kernel.
Each processor architecture needs a few lines of assembly for it. The runtime keeps the stacks of tasks that
have ended for later tasks, except those that a deep recursion has used. When the program waits, it returns
all but 64 to the system. A queue keeps a ready waiter's place until that waiter runs. Cancellation releases
its place and wakes the successor.

The scheduler waits for nonblocking sockets and timers. The PostgreSQL and MySQL clients use this same
interface while waiting for data. One idle processor waits for all. [The list of descriptors](events.c) is kept by
the system, with `epoll` on Linux and `kqueue` on macOS, so an open connection on which nothing happens costs no time.
The connections of the runtime itself are in the list until it closes them. For other descriptors, a task asks for the next
event whenever it waits for one, because the system forgets a descriptor that is closed, and C libraries close theirs
without a word. What the system cannot watch, such as a file, is looked at
every 10 ms. While tasks are ready, a processor looks for events after 64 tasks, or after a millisecond.
Synchronous foreign code keeps its processor until it returns.

The server of HTTP gives up the lock while the system copies bytes. It sends a body that is known together with the
headers, and looks whether the client is still there only when an answer takes longer than 20 ms.

Each clock keeps a min-heap of deadlines. The earliest deadline comes first and the oldest wait wins a
tie. A task stores its position so cancellation and I/O can remove its timer without searching the heap.
A virtual clock advances when all tasks in its world are waiting. These run one at a time. Each keeps its turn until it
waits, so that a test does the same on a slow computer. After 100 ms of the time of its processor, it loses its turn
anyway, because it can be waiting for another one without saying so. If nothing can wake any task, the scheduler reports
a deadlock and runs the cleanups.

The first blocking wait opens a pipe for interrupts. The scheduler watches its read end alongside the
program's descriptors. The signal handler sets a flag and writes a byte without blocking. This also wakes
the scheduler if the system delivered the signal to a different thread or immediately before the wait.
When no descriptor is available for the pipe, the scheduler waits for at most 50 ms
so it can check the flag. The first signal cancels the main task. A second signal ends the process immediately.
