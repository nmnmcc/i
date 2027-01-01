# i Style Best Practices

[Overview](README.md) | [Guide](guide.md) | [Decisions](decisions.md) | [Best practices](best-practices.md)

This document is advice, not a rule. It collects patterns that solve common problems well. The
[guide](guide.md) and the [decisions](decisions.md) govern it.

- [Naming](#naming)
- [Modules and packages](#modules-and-packages)
- [Documentation](#documentation)
- [Idioms](#idioms)
- [Failures](#failures)
- [Services](#services)
- [Performance](#performance)
- [Tests](#tests)

## Naming

### Short names

In a function of a few lines, `x`, `n`, `i`, `a`, and `b` are clear. The farther from its definition a name is used, the
more it has to say. Do not put the type into a name: `users`, not `user_array`.

A short name keeps a short function readable. A long one there hides what the function does.

Good:

```i
// squares returns the square of each number.
squares = (numbers : Array[Int]) -> Array[Int] { arrays.map(numbers, (n) { n * n }) }
```

Bad:

```i
squares = (int_array : Array[Int]) -> Array[Int] {
	arrays.map(int_array, (number_to_square) { number_to_square * number_to_square })
}
```

### Names in branches

When a branch takes a value apart, name the part for what it is, such as `name`, not for how the branch got it, such as
`found` or `x`. Use `found` only where no noun says more.

The branch is where the reader learns what the part is.

Good:

```i
// greeting greets the user with the number, if there is one.
greeting = (names : #Map[Int, String], id : Int) -> String {
	maps.get(names, id) |> (#Some(name)) { "Hello, " <> name } & (#None()) { "Hello" }
}
```

Bad:

```i
greeting = (names : #Map[Int, String], id : Int) -> String {
	maps.get(names, id) |> (#Some(found)) { "Hello, " <> found } & (#None()) { "Hello" }
}
```

### Shadowing

Let an inner name hide an outer one only where both stand for the same thing, such as an `Option` and the value in it.

The reader cannot then confuse the two. A parameter named after its role, such as `count` or `table`, may also hide an
export of the module with that name, where the function does not use the export.

Good:

```i
// greet greets by name, or nobody in particular, and ends with 'mark'.
greet = (name : Option[String], mark : String) -> String {
	name |> (#Some(name)) { "Hello, " <> name <> mark } & (#None()) { "Hello" <> mark }
}
```

Bad, because `name` is first the option and then the whole greeting:

```i
greet = (name : Option[String], mark : String) -> String {
	name
	|> (#Some(text)) {
		name = "Hello, " <> text
		name <> mark
	}
	 & (#None()) { "Hello" <> mark }
}
```

## Modules and packages

### One responsibility

Give a module one responsibility, and name it for what it provides. Do not make modules such as `util`, `helpers`, or
`common`: a function belongs with the data that it works on.

Good:

```text
src/
	bookings.i
	prices.i
	main.i
```

Bad:

```text
src/
	types.i
	utils.i
	main.i
```

### Size

Split a module when you can name a part of it, not at a number of lines. Past about 1,000 lines of i, look for such a
part. Definitions that call each other stay in one module, because modules cannot import each other in a circle.

Good, two functions that one module keeps together:

```i
// is_even reports whether 'n', which is not negative, is even.
is_even : (Int) -> Bool = (0) { #True() } & (n) { is_odd(n - 1) }

// is_odd reports whether 'n', which is not negative, is odd.
is_odd : (Int) -> Bool = (0) { #False() } & (n) { is_even(n - 1) }

main = () { print(show(is_even(10))) }
```

### Directories

A directory under `src` either groups modules by what they are, such as `collections/`, or holds the parts of the module
of the same name beside it, such as `sql/` beside `sql.i`. A reader then knows where a part belongs. A part can be a
module that others import, such as `std/sql/orm`. One that is only there for the module says so in its module comment,
and the module exports from it what is meant for others.

Good:

```text
src/
	shapes.i               exports from the parts what others use
	shapes/
		circle.i
		square.i
		polygon_areas.i    its comment: "Not for other packages: import 'geometry/shapes'."
```

### A package with one module

A package that has one module for others names it after the package, so that the import says what it brings.

Good:

```text
jose/
	i.toml        name = "jose"
	src/
		jose.i    imported as jose/jose
```

## Documentation

### Read it as the editor shows it

A doc comment is Markdown. An empty `//` line separates paragraphs, `- ` starts an item of a list, and four spaces make
a block of code. Look at a long comment in hover before you commit it.

Good:

```i
// slug returns 'title' as a part of a URL:
//
// - in lower case,
// - with '-' in place of each space.
slug = (title : String) -> String { strings.replace(strings.to_lower(title), " ", "-") }

main = () { print(slug("Pride and Prejudice")) }
```

### Parameters

Do not list every parameter. Explain those whose meaning the name and type leave open, and what happens at their edges.

Good:

```i
// pad returns 'text' with spaces in front, up to 'width' characters. A longer text stays as it is.
pad = (text : String, width : Int) -> String { strings.pad_start(text, width, " ") }

main = () { print(pad("7", 3)) }
```

Bad: `// pad pads a text. 'text' is the text, and 'width' is the width.`

### Lifetimes and concurrency

Say who releases what a function opens or registers, and until when a value that it returns can be used. Where a
function calls a function that it receives from several tasks at once, say so: the type does not show it, and the
function that the caller passes has to allow it.

Good:

```i
// print_at_end writes 'message' when the scope of the caller ends.
print_at_end = (message : String) { scopes.defer(() { print(message) }) }

// fetch_all returns what 'fetch' gives for each name. It calls 'fetch' for up to four names at the same time.
fetch_all = [N](names : Array[String], fetch : (String) <- (..N) -> String) -> Array[String] {
	tasks.map(names, fetch, concurrency = 4)
}

main = () {
	scopes.run(() {
		print_at_end("done")
		print(show(fetch_all(arrays.of("ada", "alan"), strings.to_upper)))
	})
}
```

### Unusual code

Where a line looks like a common idiom but is not, say so, so that a reader does not misread it.

Good:

```i
// is_allowed reports whether 'name' may enter.
is_allowed = (guests : Array[String], name : String) -> Bool {
	// Without a list of guests, everybody may.
	arrays.is_empty(guests) || arrays.contains(guests, name)
}

main = () { print(show(is_allowed(arrays.of(), "Ada"))) }
```

### Section headers

In a module with several parts, start each part with `// ---- Title ----` and a blank line; without the blank line, the
header becomes the doc comment of the next definition. If the parts do not depend on each other, make them modules.

Good:

```i
// ---- Areas ----

// square returns the area of a square.
square = (side : Float) -> Float { side * side }

// ---- Borders ----

// border returns the length of the border of a square.
border = (side : Float) -> Float { 4.0 * side }

main = () { print(show((square(2.0), border(2.0)))) }
```

### TODO comments

A TODO comment says where the work is tracked, and stands in the body, so that it is not a part of the doc comment. A
limit that stays is not a TODO: it is written where the project lists its limits, as i does in its
[roadmap](../ROADMAP.md#known-limits).

Good:

```i
// port returns the port that 'text' names, if it names one.
port = (text : String) -> Option[Int] {
	// TODO(https://example.com/issues/12): Accept hexadecimal numbers as well.
	strings.parse_int(text)
}

main = () { print(show(port("8080"))) }
```

Bad:

```i
// TODO: fix this.
port = (text : String) -> Option[Int] { strings.parse_int(text) }

main = () { print(show(port("8080"))) }
```

## Idioms

### Pipelines

A pipeline is a series of steps on one subject, which a reader follows from top to bottom. Do not pipe a value into a
function only to give it a name, and keep at most one match in a pipeline: name the value between two choices. `|>`
binds looser than `&&`, `||`, and the comparisons, so `a == b |> show` shows a `Bool`.

Good:

```i
main = () <- (process : #Process) {
	names = process.arguments()
		|> arrays.filter((name) { name != "" })
		|> arrays.map(strings.to_upper)
		|> strings.join(", ")
	print(names)
}
```

Good, with the value between two choices named:

```i
main = () <- (process : #Process) {
	port = arrays.get(process.arguments(), 0) |> (#Some("serve")) { #Some(8080) } & (_) { #None() }
	port
	|> (#Some(number)) { print("serving on " <> show(number)) }
	 & (#None()) { print("nothing to do") }
}
```

Bad:

```i
main = () <- (process : #Process) {
	arrays.get(process.arguments(), 0)
	|> (#Some("serve")) { #Some(8080) } & (_) { #None() }
	|> (#Some(number)) { print("serving on " <> show(number)) }
	 & (#None()) { print("nothing to do") }
}
```

### Changed copies

Make a changed copy of a value by spreading it and naming what changes, so that the reader sees only the change.

Good:

```i
#Member = (id = Int, name = String)

renamed = (member : #Member, name : String) -> #Member { #Member(..member, name = name) }
```

### Options that travel together

Parameters with defaults are enough for most functions. Make a set type of options only when they are stored, passed on,
or shared by several functions, and pass it with `..`.

Good:

```i
Layout = (quoted = Bool, width = Int)

render = (text : String, quoted : Bool = #False(), width : Int = 0) -> String {
	strings.pad_start(@if(quoted, show(text), text), width, " ")
}

report = (names : Array[String], layout : Layout) -> String {
	arrays.map(names, (name) { render(name, ..layout) }) |> strings.join("\n")
}
```

### Functions that provide a resource

A function that gives its caller a resource takes the function that uses it, as `sqlite.open` does, and releases the
resource when that function ends. The caller cannot forget to.

Good:

```i
#Connection = (close = () -> ())

open = [A, N](connect : () -> #Connection, body : (#Connection) <- (..N) -> A) -> A {
	connection = connect()
	scopes.ensure(() { body(connection) }, connection.close)
}
```

### Queues, caches, pools, and states

The producer closes a queue when no more values come; consumers take them with `queues.each` or `drain`, which return
once the queue is closed and empty. In a long-running program, bound the queue, so that a producer that is faster than
its consumer waits. Share computed values between tasks with `caches`, costly resources such as connections with
`pools`, and state with `states`.

Good:

```i
main = () {
	prices = queues.bounded[Int](16)
	(_, total) = tasks.both(
		() {
			arrays.each(arrays.range(0, 100), prices.offer)
			prices.close()
		},
		() { arrays.sum(queues.drain(prices)) },
	)
	print(show(total))
}
```

### Text passed to a macro

Pass short text directly to a macro. A string fits on one line. If a macro accepts several lines, give each line
its own argument. This keeps line breaks visible and lets the compiler locate errors in the text (SPEC 7.1).

Good:

```i
@html(
	"page",
	"<h1>Guestbook</h1>",
	"<p>Nobody has written yet.</p>",
)

main = () { print(page) }
```

Bad:

```i
@html("page", "<h1>Guestbook</h1>\n<p>Nobody has written yet.</p>")

main = () { print(page) }
```

### Output and diagnostics

Write what a program was asked for with `print` or `#Console`, and what an operator needs to know with `#Log`, which
writes to standard error. The output of one program can then be the input of another, and a test captures each apart.
A command-line tool writes its progress to standard error with `console.write_error`, since `#Log` begins each line with
its level.

### Command lines

Describe a command line as procedures with `std/rpc/cli`, so that one description gives the parser, the help, and the
completions of the shell. The same procedures can answer HTTP and the other protocols of `std/rpc`.

## Failures

### Add context where you know more

Where a caller needs more than a failure says, raise your own failure and keep the cause in a key, so that the caller
can match it. Do not catch a failure only to raise it again: this adds nothing, and a test report then shows the second
`raise`. Do not log a failure and also raise it: whoever answers it decides what to log.

Good:

```i
(
	(FileError) = std/system/files,
)

// #Unreadable says that the settings cannot be read, and why.
#Unreadable = (path = String, cause = FileError)

// settings returns the text of the settings file.
settings = (path : String) <- (files : #Files) -> String {
	catch(() { files.read(path) })
	|> results.map_error((cause : FileError) { #Unreadable(path = path, cause = cause) })
	|> results.or_raise
}

main = () {
	print(show(files.memory(arrays.of(), () { catch(() { settings("app.conf") }) }).value))
}
```

Bad:

```i
// settings catches a failure only to raise it again, and a report then shows this line instead of the failing one.
settings = (path : String) <- (files : #Files) -> String {
	catch(() { files.read(path) }) |> (#Ok(text)) { text } & (#Error(error)) { raise(error) }
}

main = () {
	print(show(files.memory(arrays.of(), () { catch(() { settings("app.conf") }) }).value))
}
```

### Say what was expected

Where only a mistake of the program can leave an `Option` empty, match it, and panic with what was expected.
`options.or_panic` is enough where the reader sees why the value is there, as in a test or with a literal.

Good:

```i
// price returns the price of an item of the cart. Every item of a cart has a price.
price = (prices : #Map[String, Int], item : String) -> Int {
	maps.get(prices, item)
	|> (#Some(found)) { found }
	 & (#None()) { panic("cart.price: '" <> item <> "' has no price.") }
}

main = () {
	print(show(price(maps.of(tea = 3), "tea")))
}
```

Bad, because the message sends its reader to the code:

```i
// price stops the program without saying which price is missing.
price = (prices : #Map[String, Int], item : String) -> Int {
	maps.get(prices, item) |> (#Some(found)) { found } & (#None()) { panic("Missing.") }
}

main = () {
	print(show(price(maps.of(tea = 3), "tea")))
}
```

### Answer the failures of a cleanup

A cleanup that raises after the work has succeeded makes the whole call fail. Answer its failures unless that is what
you want, and say in a comment why one is dropped.

Good:

```i
// #Disconnected says that the other side of a connection is gone.
#Disconnected = ()

// #Connection sends messages to the other side until it is closed.
#Connection = (
	send  = (String) <- (#Fail[#Disconnected]) -> (),
	close = () <- (#Fail[#Disconnected]) -> (),
)

// deliver sends one message and closes the connection.
deliver = (connection : #Connection, text : String) <- (_ : #Fail[#Disconnected]) -> () {
	scopes.ensure(() { connection.send(text) }, () {
		// A connection that the other side has closed already needs no closing.
		catch(connection.close) |> (#Ok(_)) { () } & (#Error(#Disconnected())) { () }
	})
}

main = () {
	gone = #Connection(send = (_) { () }, close = () { raise(#Disconnected()) })
	print(show(catch(() { deliver(gone, "hello") })))
}
```

### Answer in main what a user can fix

Where a user can fix a failure, such as a missing file or a wrong argument, `main` answers it with a message that says
how, and returns a status that is not 0. Let the other failures end the program, which writes them to standard error.

Good:

```i
main = () <- (console : #Console, files : #Files) -> Int {
	catch(() { files.read("books.txt") })
	|> (#Ok(text)) {
		print(text)
		0
	}
	 & (#Error(files.#NotFound(..))) {
		console.write_error("Write your books into 'books.txt' first.\n")
		1
	 }
	 & (#Error(other)) { raise(other) }
}
```

## Services

### Give shared state a service of its own

Where public functions share state, give it a service with operations, such as `#Cart`, and keep `#State` inside the
module. There is one `#State` service, whatever its type argument, so a function cannot require the states of two parts
at once.

Good:

```i
// #Cart holds the items that a customer is about to order.
#Cart = (
	add   = (String) -> (),
	items = () -> Array[String],
)

// memory runs 'body' with an empty cart that is kept in memory.
memory = [A, N](body : () <- (..N, #Cart) -> A) -> A {
	states.cell(arrays.of[String](), (read, _, change) {
		body() <- (#Cart(
			add = (item) {
				_ = change((before) { arrays.append(before, arrays.of(item)) })
				()
			},
			items = read,
		))
	})
}

// shop fills the cart.
shop = () <- (cart : #Cart) -> Array[String] {
	cart.add("tea")
	cart.items()
}

main = () {
	print(show(memory(shop)))
}
```

Bad:

```i
// add requires '#State', so its callers cannot also require a state of their own.
add = (item : String) <- (cart : #State[Array[String]]) {
	cart.put(arrays.append(cart.get(), arrays.of(item)))
}

main = () {
	(_, items) = states.run(arrays.of[String](), () { add("tea") })
	print(show(items))
}
```

### Change a service by wrapping it

To change an operation for a part of a program, spread the service of the caller and replace that operation. To take
something away, as for files that can only be read, name every operation, so that a new one does not compile until you
have decided about it.

Good:

```i
// hurried runs 'body' with a clock that does not wait, and is otherwise that of the caller.
hurried = [A, N](body : () <- (..N, #Clock) -> A) <- (clock : #Clock) -> A {
	body() <- (#Clock(..clock, sleep = (_) { () }))
}

main = () {
	print(clock.virtual(0, () {
		hurried(() {
			time.sleep(time.seconds(60))
			show(time.now())
		})
	}))
}
```

## Performance

### Measure first

Write the clear version, measure it, and only then make it faster. State a claim about speed with the numbers that
support it. Measure with [benchmarks](#benchmarks).

### Costs of collections

Choose the [collection](decisions.md#collections) by the operation that the program repeats.

| Operation | Array | List | `#Map`, `#Set` |
|---|---|---|---|
| Read an element by its position | constant | grows with the position | — |
| Add an element | copies the whole array | constant, at the front | logarithmic |
| Find an element, or a key | visits each element | visits each element | logarithmic |
| Count the elements | constant | visits each element | constant |

### Growing, joining, and searching

Work that copies or visits a collection once for each of its elements takes time that grows with the square of its size.
Measured with `i run` on a 16-core x86-64 Linux machine; the times depend on the machine, but the growth does not:

| Work | One at a time | In one pass |
|---|---|---|
| Make an array of 10,000 numbers | `arrays.append` in a fold: 35 ms | `arrays.init`: under 5 ms |
| Make an array of 40,000 numbers | `arrays.append` in a fold: 2 s | `arrays.init`: under 10 ms |
| Make a string of 100,000 characters | `<>` in a fold: 2.5 s | `strings.join`: under 5 ms |
| Look up 10,000 values among 10,000 | `arrays.contains`: 5 s | `sets.contains`: 30 ms |

`arrays.of(..found, value)` copies the array too, and takes more than ten times as long as `arrays.append`.

### Collecting from a recursion

Where a recursion makes values one at a time, gather them with `coroutines.collect`, which makes the array in one pass.
Joining the arrays of each level copies the values again at every level.

Good:

```i
#Leaf = ()
#Node = (value = Int, left = Tree, right = Tree)
Tree = #Leaf | #Node

walk = [N](tree : Tree, emit : (Int) <- (..N) -> ()) -> () {
	tree
	|> (#Leaf()) { () }
	 & (#Node(value, left, right)) {
		walk(left, emit)
		emit(value)
		walk(right, emit)
	 }
}

in_order = (tree : Tree) -> Array[Int] { coroutines.collect((emit : (Int) -> ()) { walk(tree, emit) }) }
```

Bad:

```i
#Leaf = ()
#Node = (value = Int, left = Tree, right = Tree)
Tree = #Leaf | #Node

in_order : (Tree) -> Array[Int] =
	  (#Leaf()) { arrays.of() }
	& (#Node(value, left, right)) { arrays.concat(arrays.of(in_order(left), arrays.of(value), in_order(right))) }
```

## Tests

These patterns build on the [decisions about tests](decisions.md#tests).

### Real transports

Test a client or a server through a real transport. Where the library offers one in memory, such as `http.fixed` or
`rpc.local`, use it: the handler gets requests as it does in the program, and the test needs no port. Use the network,
with `server.serve` in `testing.real`, only where the network matters.

Good:

```i
(
	a_greeting_answers_by_name,
)

greet = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }

a_greeting_answers_by_name = () {
	response = http.fixed(greet, () { http.get("http://test/Ada") })
	testing.equal((response.status, response.body), (200, "Hello, /Ada"))
}
```

### Waiting for other tasks

On the virtual clock, time passes only while all tasks wait, so `clock.sleep` takes no time and can wait for a schedule.
On the real clock, wait for what must happen instead of a fixed time, which is too short on a slow computer and too long
on a fast one: take it from a queue, with a limit far above the need.

Good:

```i
(
	a_message_arrives,
)

// soon returns the next value of the queue, and fails the test if none comes within 30 seconds.
soon = [A](queue : queues.#Queue[A]) -> A {
	tasks.timeout(time.seconds(30), queue.take)
	|> (#Some(#Some(value))) { value }
	 & (#Some(#None())) { testing.fail("The queue was closed before a value came.") }
	 & (#None()) { testing.fail("Nothing arrived within 30 seconds.") }
}

a_message_arrives = () {
	inbox = queues.unbounded[String]()
	_ = tasks.start(() { inbox.offer("hello") })
	testing.equal(soon(inbox), "hello")
}
```

### Property tests

Use `testing.property` for what holds for every value: a round trip, an agreement with a simpler model, or an order that
a function keeps. A table has the cases that somebody thought of; a property also tries those that nobody did. Keep a
table for the cases that you know. The values come from a schema, among them extremes such as the greatest integer and
the empty text. Restrict them with the bounds of the schema rather than with `testing.skip`, which wastes runs.

Good:

```i
(
	what_is_encoded_is_decoded,
	a_square_root_is_not_negative,
)

what_is_encoded_is_decoded = () {
	testing.property(schemas.bytes, (value) {
		testing.equal(encoding.from_base64(encoding.to_base64(value)), #Some(value))
	})
}

a_square_root_is_not_negative = () {
	testing.property(schemas.float |> schemas.minimum(0.0), (x) {
		testing.check(math.sqrt(x) >= 0.0, "The square root of " <> show(x) <> " is negative.")
	})
}
```

### Snapshots

Use `testing.snapshot` for text that is easier to review than to write, such as a generated document. Otherwise, put the
expected value into the test, where the reader sees it. Give each snapshot a file of its own, with the extension of what
it holds. Make the text the same in every run, and review what `i test --update` changes.

Good:

```i
(
	the_stock_report_is_as_reviewed,
)

report = (stock : #Map[String, Int]) -> String {
	lines = arrays.map(maps.to_array(stock), ((fruit, count)) { fruit <> ": " <> show(count) })
	strings.join(lines, "\n") <> "\n"
}

the_stock_report_is_as_reviewed = () {
	testing.snapshot(report(maps.of(apples = 3, pears = 0)), "stock.txt")
}
```

### Conformance tests

When others implement a service, export a function that runs its conformance tests as steps, from a module that is not a
test module. Each implementation calls it from a test of its own, so all of them meet the same contract.
`drivers.verify` of `std/sql/drivers` does this for the drivers of databases. The example is one block: in a project,
such a module exports `#Store` and `verify`, and the rest is a test module. A double that runs a body keeps its state
with `states.cell`, not `states.run`: the needs of `states.run` exclude a `#State`, so a body that has one of its own
could not be given.

Good:

```i
(
	the_memory_store_keeps_the_last_value,
)

// #Store keeps one value.
#Store = (save = (String) -> (), load = () -> Option[String])

// verify checks, as steps of a test, that the store does what '#Store' says.
verify = () <- (store : #Store) {
	testing.step("a new store is empty", () { testing.equal(store.load(), #None()) })
	testing.step("the last value is loaded", () {
		store.save("a")
		store.save("b")
		testing.equal(store.load(), #Some("b"))
	})
}

// memory runs 'body' with a store that keeps its value in memory.
memory = [A, N](body : () <- (..N, #Store) -> A) -> A {
	nothing : Option[String] = #None()
	states.cell(nothing, (get, put, _) {
		body() <- (#Store(save = (value) { put(#Some(value)) }, load = get))
	})
}

the_memory_store_keeps_the_last_value = () {
	memory(() { verify() })
}
```

### Shared fixtures

A test module exports only tests, so other modules cannot use its definitions. Put what several test modules need, such
as sample data or a test double, into an ordinary module named for what it provides.

### Benchmarks

A benchmark is a step of a test, so it cannot stop working unnoticed: every run calls it once, and `i test --bench`
measures it. Make its inputs outside its body, and give it a name that says what is measured and how much.

Good:

```i
(
	the_cost_of_sorting,
)

the_cost_of_sorting = () {
	numbers = random.shuffle(arrays.range(0, 1000))
	testing.benchmark("sort 1,000 numbers", () { arrays.sort(numbers) })
}
```

### Coverage

Use `i test --coverage` to find behavior that no test reaches, such as the branch of a failure. Do not chase a
percentage: a line that ran is not a line that was checked.

### Flaky tests

`i test` can report a test that has passed without running it again, if the test does not need `#Foreign` and nothing on
which it depends has changed. While you look for a test that fails at random, run it with `--fresh`, and try other
random values with `--seed`.
