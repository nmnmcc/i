# i Style Decisions

[Overview](README.md) | [Guide](guide.md) | [Decisions](decisions.md) | [Best practices](best-practices.md)

This document is normative. It decides specific points of style, with their reasons. The [guide](guide.md)
governs it, and it governs the [best practices](best-practices.md).

- [Naming](#naming)
- [Commentary](#commentary)
- [Imports and exports](#imports-and-exports)
- [Layout](#layout)
- [Types and data](#types-and-data)
- [Functions](#functions)
- [Control flow](#control-flow)
- [Loops and text](#loops-and-text)
- [Failures and panics](#failures-and-panics)
- [Needs and services](#needs-and-services)
- [Concurrency](#concurrency)
- [Macros and foreign regions](#macros-and-foreign-regions)
- [Tests](#tests)

## Naming

The [guide](guide.md#names) gives the core of naming. This section decides the details.

### Case and initialisms

Write values and labels in `snake_case` and types in `PascalCase`. Write an initialism or an acronym as a word:
`HttpError`, `#ApiKey`, `to_url`, `is_https`. Abbreviate only with words that the subject itself uses, such as `url`,
`id`, `abs`, or `params`.

A value name has no capitals, and a type name has no `_` (SPEC 3.2), so in a type name only a capital begins a word.
Names cross to .NET in the same way: `http_get` is `HttpGet` in C# (SPEC 6.4).

Good:

```i
// An #ApiKey lets one user call one service.
#ApiKey = (user_id = Int, url = String)
```

Bad:

```i
#APIKey = (userid = Int, url = String)
```

### Packages, modules, and directories

- Give a package a short lowercase name that says what it is for. A build has one package of each name, so a vague
  name can collide with another. The name `std` is taken (SPEC 3.14).
- Write a module name in lowercase, with `_` between words. Name a module of operations on a type for the plural of the
  type (`arrays`, `tasks`, `schemas`, `decimals`). Name any other module for its subject (`json`, `math`, `clock`).
- Group modules into directories by what they are, and keep the parts of a module in a directory with its name.
- Name the test module of `carts` `carts_test`.
- Do not name a module `util`, `helpers`, or `common`. Say what it does.

The plural leaves the singular free for values: a parameter `schema` can stand beside the module `schemas`.

Good:

```text
src/carts.i            operations on #Cart
src/carts/prices.i     a part of carts
src/carts_test.i       the tests of carts
```

### Repetition

Do not repeat the name of a module in the names that it exports: `maps.map`, not `maps.map_values`; `json.parse`, not
`json.parse_json`. The main type of a module and the function that makes a value can repeat the module's name in the
singular: `tasks.#Task`, `commands.command`.

A caller reads each name together with its module.

### Function names

- A verb names an operation, including one that returns a changed copy: `add`, `map`, `sort`. Do not write `sorted`:
  values are immutable, so no `sort` changes its argument.
- A noun names a part or a property of the argument: `length`, `keys`, `total`. Do not start it with `get_`.
- A participle or `with_x` names a copy with one setting changed: `capped`, `with_header`.
- Use `x_of` only where the name `x` is taken (`syntax.text` makes text, and `syntax.text_of` reads it), or for the `x`
  that belongs to another kind of value: `code_of(status)`.
- Where the subject has its own name for an operation, use it, as in `union`, `intersection`, and `sqrt`.
- The names `main` and `to_source` have meanings of their own (SPEC 5.1 and 5.8).

The name tells a caller whether the function acts or answers.

Good:

```i
// A #Cart holds the prices of what a customer means to buy.
#Cart = (prices = Array[Int])

// total returns the sum of the prices.
total = (cart : #Cart) -> Int { arrays.sum(cart.prices) }

// add puts one more price into the cart.
add = (cart : #Cart, price : Int) -> #Cart { #Cart(prices = arrays.append(cart.prices, arrays.of(price))) }
```

Bad:

```i
#Cart = (prices = Array[Int])

get_total_of_cart = (cart : #Cart) -> Int { arrays.sum(cart.prices) }

cart_added = (cart : #Cart, price : Int) -> #Cart { #Cart(prices = arrays.append(cart.prices, arrays.of(price))) }
```

### Names that say what happens

These names have one meaning in every module, so a reader learns each of them once.

| Name | Meaning | Example |
|---|---|---|
| `get` | reads a value, as an `Option` where there can be none | `maps.get` |
| `at` | reads at an index or a position, and panics when there is nothing | `arrays.at` |
| `or_panic`, `or_raise` | returns the value, or panics or raises | `results.or_panic` |
| `_or` | takes what to use when there is no value | `maps.get_or` |
| `_with` | takes the function that does the work | `arrays.sort_with` |
| `_by` | takes a function that gives the key | `arrays.sort_by` |

A verb phrase such as `starts_with` is a predicate, not this form. Where the subject itself uses one of these words,
such as HTTP's `GET` or SQL's `GROUP BY`, keep its word. `std/syntax` names a function for the syntax that it builds,
as `syntax.get` and `syntax.at` do.

### Predicates and Boolean names

A predicate starts with `is_`, `has_`, or `can_`, is a verb in the third person (`contains`, `starts_with`), or is the
quantifier `all` or `exists`. A `Bool` parameter or label is an adjective (`secure`), a participle (`prepared`), a verb
in the third person (`compresses`), or starts with `is_`, `has_`, or `can_`. It is never a bare noun. A label that names
a command-line flag is the name of the flag, such as `dry_run`.

Such a name reads as a question that yes or no can answer.

Good:

```i
// A #File is a file or a directory.
#File = (name = String, is_directory = Bool, is_hidden = Bool)

// is_visible reports whether a listing shows the file.
is_visible = (file : #File) -> Bool { not(file.is_hidden) }
```

Bad, because `directory` reads as the name or the path of a directory:

```i
#File = (name = String, directory = Bool, hidden = Bool)
```

### Conversions

- `to_x(value)` writes the value in another form: `to_float`, `to_array`.
- `from_x(x)` makes a value of the module's type from an `x`: `from_array`, `from_json`. Do not write `of_x`.
- `of` builds a value from what the program itself writes: elements (`arrays.of`), a literal text (`decimals.of`), or a
  type (`@schemas.of`). A wrong text is a defect of the program, so `of` panics on it.
- `parse` reads data, which can be wrong, and tells its caller when it is.

The name says which way a conversion goes, and whether its input can be wrong.

Good:

```i
// A #Celsius is a temperature in degrees Celsius.
#Celsius = (degrees = Float)

// from_fahrenheit returns the temperature of the degrees Fahrenheit.
from_fahrenheit = (degrees : Float) -> #Celsius { #Celsius(degrees = { degrees - 32.0 } * 5.0 / 9.0) }

// to_fahrenheit returns a temperature in degrees Fahrenheit.
to_fahrenheit = (temperature : #Celsius) -> Float { temperature.degrees * 9.0 / 5.0 + 32.0 }
```

Bad names for the same functions are `of_fahrenheit` and `fahrenheit_of`.

### Factories

Name a function that makes a value for what it makes, or for the kind that it makes: `account`, `queues.bounded`,
`maps.empty`. Do not start it with `new_`, `make_`, or `create_`. The constructor `#T` already makes values, so add a
function only where it does more, such as give a starting value.

The call shows that a value is made, so the name only has to say which one.

Good:

```i
// An #Account holds the money of one owner.
#Account = (owner = String, balance = Int)

// account returns a new account, which holds nothing.
account = (owner : String) -> #Account { #Account(owner = owner, balance = 0) }
```

Bad names for the same function are `new_account` and `create_account`.

### Type names

Name a type or an alias with a singular noun. A service that is named for what it gives access to can have a plural
name, as `#Files` does. Name a union for what its values have in common (`Option`, `Shape`), and each member for what it
is (`#Some`, `#Circle`). Do not add words that say nothing, such as `Type`, `Data`, or `Info`.

The reader meets a type name in each signature, so every word of it has to tell something.

Good: `Shape = #Circle | #Square`. Bad: `ShapeType = #CircleData | #SquareData`.

### Type parameters

Name a type parameter with one letter:

| Letter | Stands for |
|---|---|
| `A`, `B` | values and elements |
| `K`, `V` | keys and values; `K` also a kind |
| `E`, `F` | failures |
| `S` | a state |
| `I`, `O` | an input and an output |
| `R` | a row or a result |
| `N`, `M`, `L`, `P` | needs |

This includes the type parameters of a C# or F# function that a region exports, because they are part of its i type
(SPEC 6.4).

With the same letters everywhere, a reader takes in a signature at a glance.

Good:

```i
// tally returns how many items have each key.
tally = [A, K, N](items : Array[A], key : (A) <- (..N) -> { K & Data }) -> #Map[K, Int] {
	arrays.fold(items, maps.empty(), (counts, item) {
		group = key(item)
		maps.insert(counts, group, maps.get_or(counts, group, 0) + 1)
	})
}
```

Bad type parameters for the same function are `[Element, Key, Services]`.

### Labels

Name the role of a value, without repeating its type: `book.title`, not `book.book_title`. Label the values of a set
that holds two or more values of one type. Use positions where the meaning is plain, such as a key and its value.

A label says at every use what a value is. A position does not.

Good:

```i
// A #Range is the numbers from 'low' up to, but not including, 'high'.
#Range = (low = Int, high = Int)

// width returns how many numbers the range holds.
width = (range : #Range) -> Int { range.high - range.low }
```

Bad:

```i
#Range = (Int, Int)

width = (range : #Range) -> Int { range.1 - range.0 }
```

### Parameters

The names of parameters are a part of a function's interface: a caller can give an argument by its name (SPEC 4.16),
also to a function that a region exports (SPEC 6.4). In a function with branches, a position that two branches name
differently has no name, so give it one name.

Put the subject first, so that a call can be written with `|>`. Then come the other arguments, then the function that
the call applies or runs, and last the parameters with defaults and a `..` parameter.

Use these names:

| Role | Name |
|---|---|
| the subject | the word for its type: `items`, `list`, `map`, `option`, `text`, `query` |
| two values with the same role | `first`, `second` |
| how many | `count` |
| where | `index` |
| how large each part is | `size` |
| how many decimal places | `places` |
| a media type, such as `text/plain` | `media_type` |
| a maximum | what it limits: `concurrency`, `connections` |
| the function that changes each element | `change` |
| the predicate that keeps elements | `keep` |
| the predicate of a search | `wanted` |
| the function that gives a key | `key` |
| the function of a fold | `step` |
| the function that receives each item | `action` |
| the function that runs with a service | `body` |

Do not name a parameter for how it reaches the function, such as `given` or `found`. In a function that others call, use
a single letter only where mathematics does, such as `x` and `y`.

Good:

```i
// indent returns the text with the prefix before each of its lines.
indent = (text : String, prefix : String = "  ") -> String {
	strings.join(arrays.map(strings.lines(text), (line) { prefix <> line }), "\n")
}

main = () { print(indent("a\nb", prefix = "> ")) }
```

Bad, because a caller has to write `p`:

```i
indent = (s : String, p : String = "  ") -> String {
	strings.join(arrays.map(strings.lines(s), (line) { p <> line }), "\n")
}

main = () { print(indent("a\nb", p = "> ")) }
```

### Service names

Name a service type for what it gives access to: `#Files`, `#Clock`, `#Mailer`. Name the function that makes the real
service `live`. Where the service holds a resource, `live` runs a `body` with the service instead of returning it. Name
a substitute for what it does, such as `memory`, `fixed`, `virtual`, `seeded`, `silent`, or `capture`, and not with
`Mock` or `Fake`.

Bind a service under one name, the same in every function:

- the name of its type in lowercase: `files`, `console`, `clock`, `log`, `process`, `telemetry`, `mailer`;
- where the functions of a module are the usual way to use the service, a name that does not hide them: `db` for `#Sql`,
  `client` for `#Http`, `numbers` for `#Random`, and `runner` for `#Commands`;
- `fail` for `#Fail`, and what it holds for a `#State` (`count`, `seen`);
- `_` for a service that the function only requires.

A reader then knows each service at once, and the functions of its module stay in reach. Where such a name would hide a
module that the module imports, as `client` would hide `std/rpc/mcp/client`, name the service for what it is used for,
such as `network`.

Good:

```i
// A #Mailer sends a text to an address.
#Mailer = (send = (address : String, text : String) -> ())

// live returns the mailer of the program, which writes to the console.
live = () <- (console : #Console) -> #Mailer {
	#Mailer(send = (address : String, text : String) { console.write(address <> ": " <> text <> "\n") })
}

// silent runs 'body' with a mailer that sends nothing.
silent = [A, N](body : () <- (..N, #Mailer) -> A) -> A {
	body() <- (#Mailer(send = (_address : String, _text : String) { () }))
}

// welcome greets a new member.
welcome = (address : String) <- (mailer : #Mailer) -> () { mailer.send(address, "Welcome!") }
```

Good, because `db` leaves the functions of `sql` in reach:

```i
// enroll adds a member and a card for the member, both or neither.
enroll = (name : String) <- (db : #Sql) -> Int {
	db.transaction(() {
		id = options.or_panic(sql.execute("insert into member (name) values (?)", name).id)
		_ = sql.execute("insert into card (member) values (?)", id)
		id
	})
}
```

Bad, and does not compile, because `random` is here the service and not the module:

```text
roll = () <- (random : #Random) -> Int { random.int(1, 7) }   // error I0413
```

### Failure names

A failure says what happened (`#NotFound`, `#Busy`, `#Exited`, `#IoFailed`), and a value that is wrong is `#InvalidX`
(`#InvalidUrl`, not `#BadUrl`). A union of failures is `XError` (`FileError`, `SqlError`), and only the union ends in
`Error`. Label the values of a failure, and call the text for people `message`.

A caller matches a failure by its name and reads its values by their labels.

Good:

```i
// #NotFound says that no file is at the path.
#NotFound = (path = String)

// #InvalidName says why a name cannot be used.
#InvalidName = (name = String, message = String)

// LoadError is what loading a file can raise.
LoadError = #NotFound | #InvalidName
```

Bad:

```i
#FileError = (String)

#BadNameError = (String, String)

Errors = #FileError | #BadNameError
```

### Constants

A constant is a value, written in `snake_case`. Name it for its role, not for its value. A value without a role needs no
name.

A name for the value says nothing, and it becomes wrong when the value changes.

Good:

```i
// max_attempts is how often a request is tried.
max_attempts = 3

// retry_delay is the wait between two attempts.
retry_delay = time.seconds(5)
```

Bad:

```i
three = 3

five_seconds = time.seconds(5)
```

### Unused names

Write `_` for a parameter that nothing reads, or `_name` where the name says what is ignored. The compiler rejects a
parameter that nothing reads under any other name (SPEC 3.10). To a caller, `_name` is still the name `name`.

Good: `(_address : String, _text : String)` in `silent` under [Service names](#service-names) says what the substitute
ignores.

### Names that hide modules

A value with the name of an imported module hides the values of that module: `strings.length` then reads a key of the
value (SPEC 3.14). Do not name data after a module: write `words`, not `strings`. Services are the exception, as
[Service names](#service-names) says. Give a module another name only where its own is taken, use the same one
everywhere, and never give a module its own name, as in `options = std/options`.

A reader expects `strings.length` to be the function of the module.

Good:

```i
// lengths returns the length of each word.
lengths = (words : Array[String]) -> Array[Int] { arrays.map(words, strings.length) }
```

Bad, and does not compile:

```text
lengths = (strings : Array[String]) -> Array[Int] { arrays.map(strings, strings.length) }   // error I0413
```

## Commentary

A comment says what the code cannot say: why, and what a caller has to know. Names, types, and structure say the rest
([Clarity](guide.md#clarity)). Comments wrap at 120 columns, with a tab counted as four; do not break a URL or a line of
code to fit.

### Doc comments

Every export of a module that is not a test module has a doc comment on the lines directly above its definition. `main`
needs none beyond the [module comment](#module-comments). Another definition has one where its name and type leave a
question. The editor shows the comment with the name and the type, in hover and completion, so that a reader of a call
does not have to open the module.

A doc comment is one or more full sentences. The first begins with the name of what it documents, so that it stands on
its own wherever it is shown or found. An article may come first.

| Definition | First sentence |
|---|---|
| function | `size returns the number of keys.`, `ensure runs 'cleanup' after 'body'.` |
| function that returns `Bool` | `is_empty reports whether the map has no keys.` |
| type | `A #Stat is what is at a path.`, `Shape is a shape that 'area' can measure.` |
| value | `empty is a map without keys.` |

Good:

```i
(
	#Seat(..),
	is_free,
)

// A #Seat is a seat of a train, and who holds it.
#Seat = (car = Int, number = Int, holder = Option[String])

// is_free reports whether nobody holds the seat.
is_free = (seat : #Seat) -> Bool { options.is_none(seat.holder) }

main = () { print(show(is_free(#Seat(car = 1, number = 4, holder = #None())))) }
```

Bad, because neither comment begins with the name, and neither says anything that the code does not:

```i
(
	#Seat(..),
	is_free,
)

// Represents a seat.
#Seat = (car = Int, number = Int, holder = Option[String])

// Calls 'options.is_none' on the holder of the seat.
is_free = (seat : #Seat) -> Bool { options.is_none(seat.holder) }

main = () { print(show(is_free(#Seat(car = 1, number = 4, holder = #None())))) }
```

### Comments of unions

The comment of a union covers the cases whose names and keys are clear, and is then their doc comment. Give a case its
own comment where they are not: a comment on each clear case only repeats its name.

Good:

```i
// Direction is a way to move on a board.
Direction = #Up | #Down | #Left | #Right

#Up = ()
#Down = ()
#Left = ()
#Right = ()
```

### What a doc comment says

Say what the name and the type do not: what happens at the edges, when the function stops the program, how often and in
what order it calls a function that it receives, the units of a number, and what the caller has to release. Say which
failures a function raises, and when, where their names do not say it. Refer to a parameter by its name. Do not repeat
the types or the needs: the reader sees the signature.

Good:

```i
// #OutOfStock says that none of an item is left.
#OutOfStock = (item = String)

// sell returns the stock with one fewer of 'item'. It raises '#OutOfStock' also for an item that was never in stock.
sell = (stock : #Map[String, Int], item : String) <- (_ : #Fail[#OutOfStock]) -> #Map[String, Int] {
	count = maps.get_or(stock, item, 0)
	@if(count > 0, maps.insert(stock, item, count - 1), raise(#OutOfStock(item = item)))
}

main = () { print(show(catch(() { sell(maps.of(tea = 1), "coffee") }))) }
```

Bad: `// sell takes a map and a string, and returns a map.`

### Module comments

Every module that is not a test module starts with a comment that says what the module is for. It comes after the
license header, if there is one, and a blank line follows it; without the blank line, the editor does not take it for
the comment of the module. It need not begin with the name of the module, and it does not begin with "This module". A
module that other programs import gives a short example and the conventions that hold for all of it. The comment of the module
`main` says what the program does. Notes for maintainers go after the imports and exports.

Good:

```i
// Books the seats of a train, one holder to a seat.
//
//     bookings = book(no_bookings, 4, "Ada")

(
	no_bookings,
	book,
)

// no_bookings is a train whose seats are all free.
no_bookings : #Map[Int, String] = maps.empty()

// book returns the bookings with 'holder' in the seat. A seat that is taken keeps its holder.
book = (bookings : #Map[Int, String], seat : Int, holder : String) -> #Map[Int, String] {
	@if(maps.contains_key(bookings, seat), bookings, maps.insert(bookings, seat, holder))
}

main = () { print(show(maps.size(book(no_bookings, 4, "Ada")))) }
```

### Comment style

Write `// ` and then sentences, each with a capital letter, or the documented name, at its start and a period at its
end. Write the names of code in single quotes, as in 'body', 'arrays.map', and '#Ok', as the compiler does in its
messages; the name that begins a doc comment has none, and a backtick is a token of i. Put a comment above the code that
it is about. Use a comment at the end of a line only for a result in an example, or for a few words about that line: the
editor does not show it as documentation.

Good:

```i
// twice calls 'action' two times, one call after the other.
twice = [N](action : () <- (..N) -> ()) {
	action()
	action()
}

main = () { twice(() { print("again") }) }
```

Bad:

```i
patience = time.seconds(30) // how long a request may take
```

### Examples in comments

Show how to use something with a short example: after an empty `//` line, indented by four spaces, which the editor
shows as code. Write it as `i fmt` would, with names that the reader has at that place, and write `...` only for code
that is left out. An example shows the use; a test checks the behavior.

Good:

```i
// distinct_words returns the words of 'text' without repeats, in the order in which they first appear.
//
//     distinct_words("to be or not to be") // arrays.of("to", "be", "or", "not")
distinct_words = (text : String) -> Array[String] { arrays.distinct(strings.words(text)) }

main = () { print(show(distinct_words("to be or not to be"))) }
```

### License headers

A license header comes first, and a blank line follows it. Without the blank line, the header and the comment below it
are one comment, and the editor does not show a comment that has an SPDX line. The headers of this repository are in
[`AGENTS.md`](../AGENTS.md#licensing).

Good:

```i
// SPDX-License-Identifier: GPL-3.0-or-later

// Greets whoever runs it.

main = () { print("Hello") }
```

Bad:

```i
// SPDX-License-Identifier: GPL-3.0-or-later
// greeting is what the program prints.
greeting = "Hello"

main = () { print(greeting) }
```

### READMEs of packages and projects

Every package and every project has a `README.md`. It says what it is; how to add it (`[dependencies]`) or how to run it
(`i run`); shows, for a package, a short, complete program; lists the modules in a table if there is more than one; says
what a user has to know; and says how to run tests that need services. Doc comments are the reference for names: the README does not
copy them.

Good, the parts of the README of a package:

```text
# Bookings

What the package does, and on what it is built.
How to add it, with the line for [dependencies].
A short program that uses it.
A table of its modules.
What a user has to know.
Tests: what they need, and how to run them.
```

Fence i code as `i`, shell commands as `console`, and manifests as `toml`. The code of an `i` block compiles in the
project that it is for, and is formatted as `i fmt` formats it. Fence code that does not compile as `text`.

## Imports and exports

### One group of imports

Write the imports as one group, without blank lines. `i fmt` sorts them by path, and the first part of a path names the
package, so groups add nothing.

Good:

```text
(
	shop/prices,
	std/system/commands,
)
```

Bad:

```text
(
	std/system/commands,

	shop/prices,
)
```

### Imports of the prelude

Do not import what the prelude gives. Every module except those of the standard library already has what `std/prelude`
imports: modules such as `arrays` and `options`, and names such as `#Some`, `print`, and `catch`. Import only a module
that the prelude lacks, or a name that it does not give.

Good:

```i
(
	std/system/commands,
)

main = () {
	catch(() { commands.status(commands.command("git", "--version")) })
	|> (#Ok(status)) { print(show(status)) }
	 & (#Error(commands.#NotStarted(program, message))) { print(program <> ": " <> message) }
}
```

Bad, because the prelude already gives all of it:

```i
(
	std/collections/arrays,
	options = (#None, #Some, Option) = std/options,
)

main = () {
	first : Option[Int] = arrays.first(arrays.of(1))
	print(show(first |> (#Some(n)) { n } & (#None()) { 0 }))
}
```

### Names of modules

A module has the last part of its path as its name, so write `name =` only to give it another one. Rename a module only
where its name collides with that of another module, and give it the same name everywhere in a package. Where it
collides with a local name, rename the local name instead. Where it collides with a definition that the module exports,
such as the `bytes` schema of `schemas`, import the module under a name that says what it is, such as `binary`. A reader
then learns one name for each module.

Good:

```i
// stamp returns 'message' with the time of day of 'instant' in front.
stamp = (message : String, instant : time.#Instant) -> String { time.format(instant, "HH:mm") <> " " <> message }

main = () { print(stamp("Hello", time.#Instant(milliseconds = 0))) }
```

Bad, because the module is renamed to make room for a parameter:

```i
(
	clocks = std/system/time,
)

// stamp returns 'message' with the time of day of 'time' in front.
stamp = (message : String, time : clocks.#Instant) -> String { clocks.format(time, "HH:mm") <> " " <> message }

main = () { print(stamp("Hello", clocks.#Instant(milliseconds = 0))) }
```

### Qualified names

Use a name of a module through the module: `maps.insert`, `queues.#Queue`, `time.#Instant`. A reader then sees where
each name comes from, as in Go. Import a name by itself only where it reads the same without the module: the names
that the prelude gives, such as `#Some`, `catch`, and `#Files`; the cases that a file matches throughout; and a name
that says what it belongs to, as `add_bookmark` does.

Good:

```i
// double returns each number times two.
double = (numbers : Array[Int]) -> Array[Int] { arrays.map(numbers, (n) { 2 * n }) }

main = () { print(show(double(arrays.of(1, 2)))) }
```

Bad:

```i
(
	(map) = std/collections/arrays,
)

// double returns each number times two.
double = (numbers : Array[Int]) -> Array[Int] { map(numbers, (n) { 2 * n }) }

main = () { print(show(double(arrays.of(1, 2)))) }
```

### Exports

Export only what other modules use. List types first, and then the other names in the order of their definitions: the
list is the index of the module, and `i test` reports tests in the order of the exports. Export a constructor, `#T(..)`,
only if the keys of the type are part of its interface. A module that keeps the keys of a type of data to itself
defines `to_source`, so that `show` writes something that others can read [[SPEC 5.8](../SPEC.md#58--values-as-source)];
for a secret, such as a key, it writes only the name of the type. The names that a region defines count as defined
where the region stands. Keep names that belong together, such as a conversion and its inverse, next to each other.

Good:

```i
(
	#Book(..),
	is_lent,
	describe,
)

// A #Book is a book, and who has it.
#Book = (title = String, borrower = Option[String])

// is_lent reports whether somebody has the book.
is_lent = (book : #Book) -> Bool { options.is_some(book.borrower) }

// describe returns the title of the book, and says whether it is lent.
describe = (book : #Book) -> String { book.title <> @if(is_lent(book), " (lent)", "") }

main = () { print(describe(#Book(title = "Emma", borrower = #None()))) }
```

Bad, because the list follows no order:

```text
(
	describe,
	#Book(..),
	is_lent,
)
```

### Parts of modules

Do not import a part of another package's module that is meant only for that module; the module comment of such a part
says so ([Modules and packages](best-practices.md#modules-and-packages)). A part can change without notice.

Good:

```text
(
	geometry/shapes,
)
```

Bad:

```text
(
	geometry/shapes/polygon_areas,
)
```

## Layout

`i fmt` decides indentation, spaces, the order of imports, and the blank lines around definitions of several lines. The
author decides where lines break and where other blank lines stand. For the length of lines, see [Line
length](guide.md#line-length).

### Sets, lists, and calls

Keep a set, a list of parameters, or a call on one line while it reads at a glance. Otherwise write one item on each
line; `i fmt` then adds the last comma. A function that is the last argument starts on the line of the call, and its
body takes the lines, so that the arguments before it stay together.

Good:

```i
// prices is the price of each drink, in cents.
prices = maps.of(
	coffee = 300,
	tea    = 250,
)

main = () {
	captured = console.capture("", () {
		print(show(prices))
	})
	print(captured.output)
}
```

### Chains of branches

Put each branch on its own line, so that a reader, and a change, sees each case by itself. One line is only for two
short branches, such as those of a yes or no.

Good:

```i
// amount says how many there are.
amount : (Int) -> String =
	  (0) { "none" }
	& (1) { "one" }
	& (_) { "many" }

// word returns the word for 'flag'.
word : (Bool) -> String = (#True()) { "on" } & (#False()) { "off" }

main = () { print(amount(3) <> " " <> word(3 > 0)) }
```

Bad:

```i
amount : (Int) -> String = (0) { "none" } & (1) { "one" } & (_) { "many" }

main = () { print(amount(3)) }
```

### Pipelines

A pipeline stays on one line only while it is short and has at most two steps. Otherwise each step starts a line, so
that the steps read as a list.

Good:

```i
// adults returns the ages from 18, in order, as texts.
adults = (ages : Array[Int]) -> Array[String] {
	ages
	|> arrays.filter((age) { age >= 18 })
	|> arrays.sort
	|> arrays.map((age) { show(age) <> " years" })
}

main = () { print(show(adults(arrays.of(40, 3, 18)))) }
```

Bad:

```i
// adults returns the ages from 18, in order, as texts.
adults = (ages : Array[Int]) -> Array[String] {
	ages |> arrays.filter((age) { age >= 18 }) |> arrays.sort |> arrays.map((age) { show(age) <> " years" })
}

main = () { print(show(adults(arrays.of(40, 3, 18)))) }
```

### Blank lines

In a body, a blank line separates the stages of a long sequence, as in `main` or a test; anywhere else, split the
function instead. A blank line separates definitions that have doc comments; definitions of one line that belong
together, such as the cases of a union, can stand together.

Good:

```i
// Side is a side of a road.
Side = #Left | #Right

#Left = ()
#Right = ()

// opposite returns the other side.
opposite : (Side) -> Side = (#Left()) { #Right() } & (#Right()) { #Left() }

main = () { print(show(opposite(#Left()))) }
```

## Types and data

### Nominal types for data with a meaning

Give data that has a meaning of its own and crosses modules a nominal type with labels. No other set can then be taken
for it, and `show` writes its name. A positional set is for a short result whose order the name of the function makes
clear, as with `tasks.both` and `arrays.partition`. Label members that share a type, so that a caller cannot swap them.

Good:

```i
// A #Place is a line and a column of a text.
#Place = (line = Int, column = Int)

end_of = (text : String) -> #Place {
	lines = strings.split(text, "\n")
	last = arrays.at(lines, arrays.length(lines) - 1)
	#Place(line = arrays.length(lines), column = strings.length(last) + 1)
}
```

Bad, because nothing says which number is the line:

```i
end_of = (text : String) -> (Int, Int) {
	lines = strings.split(text, "\n")
	(arrays.length(lines), strings.length(arrays.at(lines, arrays.length(lines) - 1)) + 1)
}
```

### Closed sets of values

A closed set of values that are text or numbers by nature, such as the tokens of a protocol, is a union of literals, not
`String`. Cases that carry data are nominal types. The compiler then knows every case, and [a new one is a compile
error](#name-every-case).

Good:

```i
// Method is a method that the server answers.
Method = "GET" | "POST"

status_of : (Method) -> Int = ("GET") { 200 } & ("POST") { 201 }
```

An absent value is an `Option`, not a value that stands for "nothing", such as `-1` or `""`, which a caller can forget
to check. A limit that means "no limit" is `math.max_int`, not its digits.

Good:

```i
position = (names : Array[String], name : String) -> Option[Int] {
	arrays.find_index(names, (other) { other == name })
}
```

Bad:

```i
position = (names : Array[String], name : String) -> Int {
	arrays.find_index(names, (other) { other == name }) |> options.default_value(-1)
}
```

### Collections

Choose a collection by how it is used:

- Fields that the program names are a set with labels, usually of a nominal type.
- Keys that the program computes are a `#Map`.
- An array is the default.
- A list is for adding at the front and for taking apart with patterns.
- A `#Set` is for asking whether it holds a value.
- An array of pairs is for keys whose order or repetition matters, such as headers.

Good:

```i
#Person = (name = String, born = Int)

main = () {
	person = #Person(name = "Ada", born = 1815)
	print(person.name)
}
```

Bad, because every value must be a `String`, and a misspelled key is found only when the program runs:

```i
main = () {
	person = maps.of(name = "Ada", born = "1815")
	print(maps.get_or(person, "name", ""))
}
```

### Types of exported functions

An exported function writes the type of each parameter and of its result. The signature is its contract, and a mistake
is then reported at the definition and not at a caller. A test, which takes nothing and returns `()`, writes neither.

Good:

```i
(
	#Circle(..),
	#Square(..),
	Shape,
	area,
)

// Shape is a shape that 'area' can measure.
Shape = #Circle | #Square

#Circle = (radius = Float)
#Square = (side = Float)

// area returns the area of a shape.
area : (Shape) -> Float =
	  (#Circle(radius)) { 3.14159 * radius * radius }
	& (#Square(side)) { side * side }
```

### Types that the reader already sees

Do not write a type that the call or a written type already gives where the reader sees it there. Keep it where the
reader would have to look far to know it, and write it where nothing else determines it or where it is a pattern that
chooses a branch. Clarity comes before [concision](guide.md#concision).

Good:

```i
tally = (words : Array[String]) -> #Map[String, Int] {
	arrays.fold(words, maps.empty(), (counts, word) { maps.insert(counts, word, maps.get_or(counts, word, 0) + 1) })
}
```

Bad:

```i
tally = (words : Array[String]) -> #Map[String, Int] {
	arrays.fold(words, maps.empty(), (counts : #Map[String, Int], word : String) -> #Map[String, Int] {
		maps.insert(counts, word, maps.get_or(counts, word, 0) + 1)
	})
}
```

### Type arguments

Where nothing determines a type parameter, give the type argument at the call. Without it, the parameter is `Never`,
which no value fits. Annotate the binding instead only where there is no type argument to give.

Good:

```i
main = () {
	lines = queues.unbounded[String]()
	lines.offer("a line")
	lines.close()
	print(strings.join(queues.drain(lines), "\n"))
}
```

### Generics

A type parameter says that two places hold the same type. Add one only when a type flows from a parameter to the result,
to another parameter, or to the needs; use `Any` where a function only shows or inspects its values. Do not make a
function generic for the one type that it is used with.

Good:

```i
second = [A](items : Array[A]) -> Option[A] { arrays.get(items, 1) }

describe = (items : Array[Any]) -> String { arrays.map(items, show) |> strings.join(", ") }
```

Bad, because the caller gets an `Any` and has to find out what it is:

```i
second = (items : Array[Any]) -> Option[Any] { arrays.get(items, 1) }
```

### Empty collections

Where there is nothing, return an empty collection, not `#None`, unless "nothing" and "not there" mean different
things. A caller then treats every result alike.

Good:

```i
// words returns the words of 'text', which can be none.
words = (text : String) -> Array[String] { strings.words(text) }

main = () { print(show(arrays.length(words("")))) }
```

Bad, because every caller has two ways of having no words:

```i
words = (text : String) -> Option[Array[String]] {
	@if(text == "", #None(), #Some(strings.words(text)))
}
```

## Functions

### Functions that only match

Write a function that only matches its parameter as its branches, not as a function with a pipeline inside, which names
the parameter only to match it. With several parameters, do this when every branch matches them, and keep the pipeline
when the others are only passed through. Such a function has a parameter name only where a branch binds it
[[SPEC 4.16](../SPEC.md#416--names-and-defaults)]: where a caller can pass the argument by name, write the name in the
type of the function, and bind it, or `_name`, in a branch.

Good:

```i
#Leaf = ()
#Node = (value = Int, left = Tree, right = Tree)
Tree = #Leaf | #Node

total : (Tree) -> Int =
	  (#Leaf()) { 0 }
	& (#Node(value, left, right)) { total(left) + value + total(right) }
```

Bad:

```i
#Leaf = ()
#Node = (value = Int, left = Tree, right = Tree)
Tree = #Leaf | #Node

total = (tree : Tree) -> Int {
	tree
	|> (#Leaf()) { 0 }
	 & (#Node(value, left, right)) { total(left) + value + total(right) }
}
```

### Functions as arguments

Pass a function by its name, not inside a function that only passes the arguments on. Generic
functions and functions with `..` parameters, such as `sets.add` and `arrays.of`, can be passed as they are.

Good:

```i
lengths = (words : Array[String]) -> Array[Int] { arrays.map(words, strings.length) }
```

Bad:

```i
lengths = (words : Array[String]) -> Array[Int] { arrays.map(words, (word) { strings.length(word) }) }
```

### Named arguments

Put [parameters](#parameters) with defaults after the required ones, and pass them by name. Pass a Boolean by name, and
any other literal whose meaning the call does not show, so that the call can be read without the signature. Where a
Boolean chooses between two behaviors, a union of literals says more, such as `unit : "kilometers" | "miles"`.

Good:

```i
render = (text : String, quoted : Bool = #False(), width : Int = 0) -> String {
	strings.pad_start(@if(quoted, show(text), text), width, " ")
}

main = () { print(render("a", quoted = #True(), width = 8)) }
```

Bad:

```i
render = (text : String, quoted : Bool = #False(), width : Int = 0) -> String {
	strings.pad_start(@if(quoted, show(text), text), width, " ")
}

main = () { print(render("a", #True(), 8)) }
```

## Control flow

### Conditions

`@if` is the conditional of i. It evaluates only the value that it chooses. Do not match on `#True()` and `#False()`,
which says the same with more to read, except where a function matches a Boolean parameter, as `not` does.

Good:

```i
sign = (n : Int) -> String { @if(n < 0, "negative", "not negative") }
```

Bad:

```i
sign = (n : Int) -> String { n < 0 |> (#True()) { "negative" } & (#False()) { "not negative" } }
```

State the condition positively, because a `not` is easy to miss, and write `()` in the branch that has nothing to do.

Good:

```i
#UnknownName = (name = String)

require = (names : Array[String], name : String) <- (_ : #Fail[#UnknownName]) -> () {
	@if(arrays.contains(names, name), (), raise(#UnknownName(name = name)))
}
```

### More than two choices

For three or more conditions, use branches with guards, or match several values together as one set, so that each case
is one line at the same depth. With two conditions, one `@if` inside another is fine; do not nest deeper.

Good:

```i
size : (Int) -> String =
	  (n ? n < 0) { "negative" }
	& (0) { "zero" }
	& (n ? n < 10) { "small" }
	& (_) { "large" }

fizz = (n : Int) -> String {
	(n % 3, n % 5)
	|> ((0, 0)) { "FizzBuzz" }
	 & ((0, _)) { "Fizz" }
	 & ((_, 0)) { "Buzz" }
	 & (_) { show(n) }
}
```

Bad:

```i
size = (n : Int) -> String {
	@if(n < 0, "negative", @if(n == 0, "zero", @if(n < 10, "small", "large")))
}
```

### Name every case

Name every case of a union of your program in the branches that take it apart. A new case is then a compile error, not a
value that falls into `_`. Use `_` for open types, such as `Int` and `String`, and where a function asks only about one
or a few cases, as a predicate does.

Good:

```i
#Sent = (attempts = Int)
#Refused = (message = String)
#GivenUp = ()
Outcome = #Sent | #Refused | #GivenUp

line : (Outcome) -> String =
	  (#Sent(attempts)) { "sent after " <> show(attempts) }
	& (#Refused(message)) { "refused: " <> message }
	& (#GivenUp()) { "given up" }

is_sent : (Outcome) -> Bool = (#Sent(..)) { #True() } & (_) { #False() }
```

Bad, because a new case of `Outcome` is silently "given up":

```i
#Sent = (attempts = Int)
#Refused = (message = String)
#GivenUp = ()
Outcome = #Sent | #Refused | #GivenUp

line : (Outcome) -> String =
	  (#Sent(attempts)) { "sent after " <> show(attempts) }
	& (#Refused(message)) { "refused: " <> message }
	& (_) { "given up" }
```

### Booleans and comparisons

Combine conditions with `&&` and `||`, and write `!=` rather than `not` around `==`, so that a condition reads as it is
meant. Do not compare with `#True()` or `#False()`. Order strings and other values that are not numbers with `compare`.
Group with `{ }`, because `( )` makes a set.

Good:

```i
is_valid = (name : String) -> Bool { name != "" && strings.length(name) <= 100 }

is_before = (first : String, second : String) -> Bool { compare(first, second) < 0 }

is_third = (n : Int) -> Bool { { n + 2 } % 3 == 0 }
```

Bad:

```i
is_valid = (name : String) -> Bool {
	@if(not(name == "") && { strings.length(name) > 100 } == #False(), #True(), #False())
}
```

### Options and results

Use a function of `options` or `results` for one step, and patterns where a branch does more. The arguments of a call
are evaluated before it, so `options.default_value` and `maps.get_or` take only a value that is cheap to make and has no
effect. For another one, use `options.default_with` or a match.

Good:

```i
main = () <- (process : #Process) {
	port = arrays.get(process.arguments(), 0)
		|> options.flat_map(strings.parse_int)
		|> options.default_value(8080)
	print(show(port))
}
```

Bad, because `saved_port` runs although there is a value:

```i
saved_port = () <- (files : #Files) -> String { files.read("port.txt") }

main = () {
	print(options.default_value(#Some("80"), saved_port()))
}
```

Good:

```i
saved_port = () <- (files : #Files) -> String { files.read("port.txt") }

main = () {
	print(options.default_with(#Some("80"), saved_port))
}
```

## Loops and text

### Loops of the standard library

Use a loop of `std`, such as `map`, `filter`, `find`, or `fold`, before a recursion of your own: its name says what the
code does. Write a recursion where the walk is not one pass over the elements, such as over a tree or two elements at a
step, or where it stops early with a result that it has built.

Good:

```i
evens = (numbers : Array[Int]) -> Array[Int] { arrays.filter(numbers, (n) { n % 2 == 0 }) }

// A recursion, because each step takes two words.
settings = (words : List[String], known : #Map[String, String]) -> #Map[String, String] {
	words
	|> (#Cons(name, #Cons(value, rest))) { settings(rest, maps.insert(known, name, value)) }
	 & (_) { known }
}
```

Bad:

```i
total = (prices : Array[Int], index : Int, sum : Int) -> Int {
	@if(index == arrays.length(prices), sum, total(prices, index + 1, sum + arrays.at(prices, index)))
}
```

### Tail calls

A recursion over input of unbounded length calls itself in tail position, with an accumulator. The
[specification](../SPEC.md#52--evaluation) guarantees that a chain of tail calls does not exhaust the stack; it promises
nothing for other calls. A recursion over a tree can call itself directly.

Good:

```i
until_blank = (lines : List[String], before : List[String]) -> List[String] {
	lines
	|> (#Cons(line, rest) ? line != "") { until_blank(rest, #Cons(line, before)) }
	 & (_) { lists.reverse(before) }
}
```

Bad:

```i
until_blank : (List[String]) -> List[String] =
	  (#Cons(line, rest) ? line != "") { #Cons(line, until_blank(rest)) }
	& (_) { #Nil() }
```

### Text

Join a few parts with `<>`, and a list of parts with `strings.join`. `show` writes a value as
[source](../SPEC.md#58--values-as-source), so a string appears in quotes: use it for values that are not text.

Good:

```i
#Item = (name = String, price = Int)

menu = (items : Array[#Item]) -> String {
	arrays.map(items, (item) { item.name <> ": " <> show(item.price) }) |> strings.join("\n")
}

main = () {
	name = "Ada"
	print("Hello, " <> name)
}
```

Bad, because it prints `Hello, "Ada"`:

```i
main = () {
	name = "Ada"
	print("Hello, " <> show(name))
}
```

### Growing and searching in loops

In a loop over input of unbounded size, do not grow an array or a string one element at a time, and do not search an
array. Each step copies or visits everything before it, so the time grows with the square of the size. Use `map`,
`filter`, `flat_map`, `choose`, `init`, `strings.join`, or a `#Set`. [Performance](best-practices.md#performance) shows
the costs.

Good:

```i
squares = (count : Int) -> Array[Int] { arrays.init(count, (index) { index * index }) }

intersection = (first : Array[Int], second : Array[Int]) -> Array[Int] {
	known = arrays.fold(second, sets.empty(), sets.add)
	arrays.filter(first, (n) { sets.contains(known, n) })
}
```

Bad:

```i
squares = (count : Int) -> Array[Int] {
	arrays.fold(arrays.range(0, count), arrays.of(), (values, index) { arrays.append(values, arrays.of(index * index)) })
}

intersection = (first : Array[Int], second : Array[Int]) -> Array[Int] {
	arrays.filter(first, (n) { arrays.contains(second, n) })
}
```

## Failures and panics

These decisions say more about [failures and panics](guide.md#failures-and-panics) in the guide.

### Absence, failure, or panic

Choose by who can do something about it:

| Situation | The function | Examples |
|---|---|---|
| There is nothing to give, and that is an answer | returns `Option` | `maps.get`, `strings.parse_int` |
| What data, a user, a file, or the network brought makes the task impossible | raises a failure | `files.read`, `json.parse` |
| The program is wrong: a broken contract, or a state that cannot be | panics | an index outside an array, a size of 0 |

The type then tells the reader who has to act. A value that stands for "nothing", such as `-1` or `""`, does not. A
parameter with a default is the exception: it may use a value that is never valid, such as an empty directory, to mean
that it is not given, so that a caller writes `directory = "x"` and not `#Some("x")`. A result, or a key of data, uses
`Option`.

Good:

```i
// #Member is a member of a library.
#Member = (name = String, loans = Int)

// #UnknownMember says that no member has the name.
#UnknownMember = (name = String)

// find returns the member with the name, if there is one. That nobody has it is an answer, not a failure.
find = (members : Array[#Member], name : String) -> Option[#Member] {
	arrays.find(members, (one) { one.name == name })
}

// member returns the member with the name, which came from a user.
member = (members : Array[#Member], name : String) -> #Member {
	find(members, name) |> (#Some(found)) { found } & (#None()) { raise(#UnknownMember(name = name)) }
}

// pages returns how many pages it takes to list 'count' members, 'size' on each.
pages = (count : Int, size : Int) -> Int {
	// A size below 1 is a mistake of the program.
	@if(size > 0, (), panic("library.pages: the size must be positive."))
	{ count + size - 1 } / size
}

main = () {
	members = arrays.of(#Member(name = "ada", loans = 2))
	print(show((find(members, "eve"), catch(() { member(members, "eve") }), pages(41, size = 20))))
}
```

Bad, because nothing makes the caller look for the -1:

```i
// #Member is a member of a library.
#Member = (name = String, loans = Int)

// loans returns how many books the member has, or -1 if nobody has the name.
loans = (members : Array[#Member], name : String) -> Int {
	arrays.find(members, (one) { one.name == name }) |> (#Some(member)) { member.loans } & (#None()) { -1 }
}

main = () {
	print(show(loans(arrays.of(#Member(name = "ada", loans = 2)), "eve")))
}
```

### Raise, do not return a Result

A function raises its failures. It returns a `Result`, or a union of its own, only where the outcome is data that the
caller keeps or combines, such as the problems that a check collects. With one way to fail, callers treat all functions
alike, and a caller that wants a `Result` calls `catch`. A foreign region returns its failures as a `Result`, and
the i function that wraps it raises them with `or_raise`.

Good:

```i
// #Overdue says that a loan is late, and by how many days.
#Overdue = (days = Int)

// renew returns the days that are left after a loan is renewed.
renew = (days_left : Int) -> Int { @if(days_left >= 0, days_left + 14, raise(#Overdue(days = -days_left))) }

main = () {
	// A caller that wants every outcome, not the first failure, keeps what 'catch' returns.
	outcomes = arrays.map(arrays.of(3, -2), (days_left) { catch(() { renew(days_left) }) })
	print(show(outcomes))
}
```

Bad:

```i
// #Overdue says that a loan is late, and by how many days.
#Overdue = (days = Int)

// renew makes every caller unpack a 'Result', also one that only wants the days.
renew = (days_left : Int) -> Result[Int, #Overdue] {
	@if(days_left >= 0, #Ok(days_left + 14), #Error(#Overdue(days = -days_left)))
}

main = () {
	print(show(renew(3)))
}
```

### Parsers

`parse` reads a text from outside the program. It returns an `Option` where "this is not one" says all there is to say,
and raises a failure that says what is wrong otherwise. `of` makes a value from a text that the program writes, and
panics where the text is wrong, because only the program can be at fault.

Good:

```i
// A #Celsius is a temperature in degrees.
#Celsius = (degrees = Int)

// parse returns the temperature that a text from outside writes, if it writes one.
parse = (text : String) -> Option[#Celsius] {
	strings.parse_int(text) |> options.map((degrees) { #Celsius(degrees = degrees) })
}

// of returns the temperature that a text of the program writes.
of = (text : String) -> #Celsius {
	parse(text)
	|> (#Some(temperature)) { temperature }
	 & (#None()) { panic("temperatures.of: '" <> text <> "' is not a temperature.") }
}

main = () {
	print(show((parse("warm"), of("21"))))
}
```

### Failure types

A failure is a nominal type, not a text, so that a caller matches it and reads its keys. The exception is `std/testing`,
whose failures are messages for a person.

- Name it for what happened, as [Failure names](#failure-names) says.
- Label every key, so that a pattern and `show` say what each value is.
- Carry what the caller can act on. Add a `message` only for text that only the source of the failure has, such as what
  a database says.
- Hold only data, so that callers and tests can compare failures.
- Give the failures that a module's operations raise together a name, `<Subject>Error`, such as `FileError`.

Good:

```i
// #UnknownBook says that no book has the id.
#UnknownBook = (id = Int)

// #Lent says that a book is with a member already.
#Lent = (id = Int, borrower = String)

// LoanError is what lending a book can raise.
LoanError = #UnknownBook | #Lent

// Ledger holds the borrower of each book, if it has one.
Ledger = #Map[Int, Option[String]]

// lend returns the ledger with the book lent to the member.
lend = (ledger : Ledger, id : Int, member : String) <- (_ : #Fail[LoanError]) -> Ledger {
	maps.get(ledger, id)
	|> (#None()) { raise(#UnknownBook(id = id)) }
	 & (#Some(#Some(borrower))) { raise(#Lent(id = id, borrower = borrower)) }
	 & (#Some(#None())) { maps.insert(ledger, id, #Some(member)) }
}

main = () {
	print(show(catch(() { lend(maps.empty(), 7, "ada") })))
}
```

Bad, because a caller can only compare texts, which change:

```i
// Ledger holds the borrower of each book, if it has one.
Ledger = #Map[Int, Option[String]]

// lend raises texts, so a caller can tell the failures apart only by comparing them.
lend = (ledger : Ledger, id : Int, member : String) -> Ledger {
	maps.get(ledger, id)
	|> (#None()) { raise("there is no book " <> show(id)) }
	 & (#Some(#Some(borrower))) { raise("lent to " <> borrower) }
	 & (#Some(#None())) { maps.insert(ledger, id, #Some(member)) }
}

main = () {
	print(show(catch(() { lend(maps.empty(), 7, "ada") })))
}
```

### Messages

A `message` key holds a sentence, with a capital and a period, and values from outside in single quotes, because a
program shows it to people as it is. The message of a panic is `module.function:` and a sentence, so that whoever reads
it knows where to look. It names the function that the caller called, also where a private helper or a part of the
module panics.

Good:

```i
// #Declined says why a payment was not taken, in the words of the payment service.
#Declined = (order = Int, message = String)

// settle ends an order with the answer of the payment service, which says why it refused, if it did.
settle = (order : Int, cents : Int, refusal : Option[String]) {
	@if(cents > 0, (), panic("payments.settle: an order must cost something."))
	refusal |> (#Some(reason)) { raise(#Declined(order = order, message = reason)) } & (#None()) { () }
}

main = () {
	print(show(catch(() { settle(order = 1, cents = 500, refusal = #Some("The card '1234' has expired.")) })))
}
```

### Raising

Raise with `raise`: a call of `fail.raise` in tail position leaves the raising line out of a test report. Name the
service, `fail : #Fail[E]`, only to raise past a nearer `#Fail`, such as the one that `catch` provides, or to keep it
for a function that runs later.

Good:

```i
// #InvalidAmount says that an amount is below zero.
#InvalidAmount = (amount = Int)

// deposit returns the balance after a deposit.
deposit = (balance : Int, amount : Int) -> Int {
	@if(amount >= 0, balance + amount, raise(#InvalidAmount(amount = amount)))
}

main = () {
	print(show(catch(() { deposit(10, -1) })))
}
```

Bad:

```i
// #InvalidAmount says that an amount is below zero.
#InvalidAmount = (amount = Int)

// deposit calls 'fail.raise' in tail position, so no report shows where the failure was raised.
deposit = (balance : Int, amount : Int) <- (fail : #Fail[#InvalidAmount]) -> Int {
	@if(amount >= 0, balance + amount, fail.raise(#InvalidAmount(amount = amount)))
}

main = () {
	print(show(catch(() { deposit(10, -1) })))
}
```

Good, because `raise` would go to the `catch`:

```i
// #Stopped says that the user ended the sum at a line.
#Stopped = (line = Int)

// #InvalidNumber says that a line holds no number.
#InvalidNumber = (text = String)

// parse returns the number that a text writes.
parse = (text : String) -> Int {
	strings.parse_int(text) |> (#Some(found)) { found } & (#None()) { raise(#InvalidNumber(text = text)) }
}

// total returns the sum of the lines. It leaves out a line that holds no number, and stops at 'quit'.
total = (lines : Array[String]) <- (fail : #Fail[#Stopped]) -> Int {
	arrays.fold(arrays.indexed(lines), 0, (sum, (index, line)) {
		// 'raise' would go to this 'catch', which is not meant to answer '#Stopped'.
		catch(() { @if(line == "quit", fail.raise(#Stopped(line = index + 1)), sum + parse(line)) })
		|> (#Ok(added)) { added }
		 & (#Error(#InvalidNumber(..))) { sum }
	})
}

main = () {
	print(show((catch(() { total(arrays.of("1", "x", "2")) }), catch(() { total(arrays.of("quit")) }))))
}
```

### Failures in doc comments

A doc comment says which failures a function raises and when, where the names of the failures do not say it, so that a
caller knows what to answer without reading the body. You can also list them with the branch, such as
`<- (_ : #Fail[LoanError])`, but you do not have to. Such a list adds to the failures of the body and does not limit
them [[SPEC 4.6](../SPEC.md#46--needs)], so write a complete list or none. A type that is written on the binding does
limit them [[SPEC 4.12](../SPEC.md#412--function-types-written-types-and-statements)].

Good:

```i
// #UnknownBook says that no book has the id.
#UnknownBook = (id = Int)

// #Withdrawn says that a book is not lent any more.
#Withdrawn = (id = Int)

// title returns the title of the book with the id. It raises '#Withdrawn' for a book that waits to be thrown away.
title = (books : #Map[Int, (title = String, is_withdrawn = Bool)], id : Int) -> String {
	maps.get(books, id)
	|> (#None()) { raise(#UnknownBook(id = id)) }
	 & (#Some(book)) { @if(book.is_withdrawn, raise(#Withdrawn(id = id)), book.title) }
}

main = () {
	print(show(catch(() { title(maps.empty(), 7) })))
}
```

### Handling failures

Answer the failures that you mean by their type, in branches after that of `#Ok`, and pass the rest on with `raise`. Do
not answer a union with `(#Error(_))`: a failure that is added later gets the same answer, and no one notices. Where
every case of a union gets one answer on purpose, name the union, as in `(#Error(_ : FileError))`, so that a failure
outside it is still a compile error. Where the question is about one case, as in a predicate, `_` for the others is
right. A function that is generic in its failures cannot name them, and uses `_`.

Good:

```i
// settings returns the text of the settings file, or an empty text if there is none.
settings = (path : String) <- (files : #Files) -> String {
	catch(() { files.read(path) })
	|> (#Ok(text)) { text }
	 & (#Error(files.#NotFound(..))) { "" }
	 & (#Error(other)) { raise(other) }
}

main = () {
	print(show(files.memory(arrays.of(), () { settings("app.conf") })))
}
```

Bad, because a file that may not be read looks like a file that is not there:

```i
// settings also returns an empty text for a file that may not be read.
settings = (path : String) <- (files : #Files) -> String {
	catch(() { files.read(path) }) |> (#Ok(text)) { text } & (#Error(_)) { "" }
}

main = () {
	print(show(files.memory(arrays.of(), () { settings("app.conf") })))
}
```

### Turning a failure into a panic

`or_panic` runs a function and panics with what it raises. Use it only where no caller can answer: at the edge of a
server, where the panic fails one request, or in a response that has started. A library passes its failures on, because
its caller may answer them. `sql.or_panic` does the same for the failures of a database only.

Good:

```i
// video answers with a file in parts.
video = (_ : #Request) <- (files : #Files) -> #Response {
	// The status is sent before the file is read, so nothing can answer a failure to read it.
	http.stream((write) { or_panic(() { files.read_chunks("video.mp4", write) }) }, media_type = "video/mp4")
}

main = () {
	print(show(files.memory(arrays.of(("video.mp4", "frames")), () {
		http.fixed(video, () { http.get("/video").status })
	}).value))
}
```

### Cleanup

Release what you acquire on every path: a failure, a cancellation, or a panic leaves a function in the middle, and what
it holds stays held. `scopes.ensure` releases what one function holds. `scopes.acquire`, in `scopes.run`, releases what
outlives the function that acquires it, and cancellation cannot come between acquiring and deferring.

Good:

```i
// #Locks takes and releases named locks.
#Locks = (
	take    = (String) -> (),
	release = (String) -> (),
)

// #Closed says that the shop is closed.
#Closed = ()

// locked runs 'body' while it holds the lock, which it releases however 'body' ends.
locked = [A, N](name : String, body : () <- (..N) -> A) <- (locks : #Locks) -> A {
	locks.take(name)
	scopes.ensure(body, () { locks.release(name) })
}

// printing runs 'body' with locks that only print what they do.
printing = [A, N](body : () <- (..N, #Locks) -> A) <- (console : #Console) -> A {
	body() <- (#Locks(
		take    = (name) { console.write("take " <> name <> "\n") },
		release = (name) { console.write("release " <> name <> "\n") },
	))
}

main = () {
	print(show(catch(() { printing(() { locked("shop", () { raise(#Closed()) }) }) })))
}
```

Bad:

```i
// #Locks takes and releases named locks.
#Locks = (
	take    = (String) -> (),
	release = (String) -> (),
)

// locked leaves the lock taken when 'body' raises.
locked = [A, N](name : String, body : () <- (..N) -> A) <- (locks : #Locks) -> A {
	locks.take(name)
	result = body()
	locks.release(name)
	result
}

main = () {
	locks = #Locks(take = (_) { () }, release = (_) { () })
	print(show(locked("shop", () { 1 }) <- (locks)))
}
```

### Functions that must not fail

A parameter whose function must not fail, such as a cleanup that nothing waits for, has `#Fail[Never]` in its type, as
that of `scopes.defer` does. The function that is given then answers its own failures. Do not write `#Fail[Never]`
anywhere else. Where inference puts it, it correctly says that a function answers every failure.

Good:

```i
// #Closed says that a connection is closed already.
#Closed = ()

// close closes a connection that is open.
close = (is_open : Bool) { @if(is_open, (), raise(#Closed())) }

main = () {
	scopes.run(() {
		// The scope waits for this cleanup after the block has ended, so nothing could answer its failure.
		scopes.defer(() {
			catch(() { close(is_open = #False()) })
			|> (#Ok(_)) { () }
			 & (#Error(#Closed())) { print("It was closed already.") }
		})
		print("working")
	})
}
```

## Needs and services

These decisions say more about [needs and parameters](guide.md#needs-and-parameters) in the guide.

### Service or parameter

Require a service for what reaches outside the program, or for what many layers of the program use and a test replaces:
a service passes through the functions on the way without being written. Take a parameter for data and for choices,
which the reader then sees at the call. A thing that a program can have two of, such as a cache, is a value and not a
service, because a function can require only one service of each constructor. A library takes its configuration as
parameters: only a program, and the `live` of a service, read arguments and the environment.

Good:

```i
// stamp puts the time before a line. The line is data, and the clock is outside the program.
stamp = (line : String) <- (clock : #Clock) -> String { show(clock.now()) <> " " <> line }

main = () {
	print(clock.virtual(0, () { stamp("started") }))
}
```

Bad, because the prefix is data:

```i
// #Prefix is a text to put before a line.
#Prefix = (text = String)

// stamp requires as a service what its caller could give as a parameter.
stamp = (line : String) <- (prefix : #Prefix) -> String { prefix.text <> " " <> line }

main = () {
	print(stamp("started") <- (#Prefix(text = "test:")))
}
```

### Module-level state

A queue and a topic hold state that changes. Do not keep one in a module-level definition: every caller and every
test shares it, and no signature shows who uses it. Make it in the function that needs it, and pass it as a parameter or
put it behind a service.

Good:

```i
// record adds a line to 'queue'.
record = (queue : queues.#Queue[String], line : String) { queue.offer(line) }

main = () {
	lines = queues.unbounded[String]()
	record(lines, "started")
	lines.close()
	print(show(queues.drain(lines)))
}
```

Bad, because every caller of `record` shares the queue, and nothing says so:

```i
lines = queues.unbounded[String]()

record = (line : String) { lines.offer(line) }

main = () {
	record("started")
	lines.close()
	print(show(queues.drain(lines)))
}
```

### Functions that take functions

A function that takes a function requires what that function requires: `(A) <- (..N) -> B`. Otherwise a caller cannot
pass one that prints, waits, or raises. A private function may require only what its callers pass. Name the failures
apart, as in `(..N, #Fail[E])`, only where the function handles them. A function that keeps what it receives, to call it
later, takes a function without needs, puts its needs into the type of what it returns, as `schedules.limited` does, or
requires them at the call and keeps them with `bound`, which takes a function of one parameter.

A function that provides `#Fail`, or another service with type arguments, around a call of what it receives either names
the failures, as in `(..N, #Fail[E])`, or keeps the function's services with `bound`: the service that it provides
cannot answer what it does not name [[SPEC 4.14](../SPEC.md#414--providing-services)].

Good:

```i
// twice runs 'action' two times. It needs what 'action' needs.
twice = [N](action : () <- (..N) -> ()) -> () {
	action()
	action()
}

// retry runs 'action', and once more if it raises. It names the failure 'E' because it handles it.
retry = [A, E, N](action : () <- (..N, #Fail[E]) -> A) -> A {
	catch(action) |> (#Ok(value)) { value } & (#Error(_)) { action() }
}

main = () {
	twice(() { print("hello") })
	print(retry(() { "done" }))
}
```

Bad:

```i
// twice takes only an action that needs nothing: none that prints, waits, or raises.
twice = (action : () -> ()) -> () {
	action()
	action()
}

main = () {
	twice(() { () })
}
```

### When to name a service

Name a service only to call its operations, or to keep it for a function that runs later, such as an operation. A call
receives the services of its caller [[SPEC 5.2](../SPEC.md#52--evaluation)], so a name that only provides the service
again adds nothing. Require with `_` what a function does not call itself. For the names, see [naming](#naming).

Good:

```i
// #Dice rolls a number from 1 to 6.
#Dice = (
	roll = () -> Int,
)

// live rolls with the generator of its caller.
live = () <- (numbers : #Random) -> #Dice {
	// 'roll' keeps the generator that 'live' received, and not that of whoever rolls.
	#Dice(roll = () { random.int(1, 7) <- (numbers) })
}

// twice rolls two times.
twice = () <- (dice : #Dice) { (dice.roll(), dice.roll()) }

main = () {
	print(show(random.seeded(1, () { twice() <- (live()) })))
}
```

Bad:

```i
// size returns the size of a file.
size = (path : String) <- (files : #Files) -> Int { files.stat(path).size }

// total names 'files' only to provide it to 'size', which receives it by itself.
total = (path : String) <- (files : #Files) -> Int { size(path) <- (files) }

main = () {
	print(show(files.memory(arrays.of(("a.txt", "abc")), () { total("a.txt") })))
}
```

### Modules with a service

A module with a service exports the same things under the same kinds of names, so that a reader and a test find them:

- the type with its constructor, with a comment on each operation;
- `live`, which makes the service of the real world, and takes what it needs for that. Where the service holds a
  resource, such as connections, `live` takes a `body` and releases the resource when the body ends;
- test doubles, named after what they do, such as `memory`, `fixed`, `capture`, `silent`, `virtual`, and `seeded`;
- functions that do more than one call of the service.

The function of a test double takes a `body`, runs it with the double, and returns its result, with what it recorded if
anything. A function that makes a service that holds a resource, such as `sqlite.open`, takes a `body` too.

Good:

```i
// #Directory knows where to reach people.
#Directory = (
	// email returns the address of the person with the name.
	email = (String) <- (#Fail[#UnknownPerson]) -> String,
)

// #UnknownPerson says that the directory has no address for the name.
#UnknownPerson = (name = String)

// #InvalidLine says that a line of the file is not a name and an address.
#InvalidLine = (line = String)

// live reads the directory from a file of lines such as 'ada,ada@example.org'. It needs files, so that no caller of
// 'email' does.
live = (path : String) <- (files : #Files) -> #Directory {
	known = arrays.fold(strings.lines(files.read(path)), maps.empty(), (people, line) {
		(name, address) = entry(line)
		maps.insert(people, name, address)
	})
	#Directory(email = (name) { lookup(known, name) })
}

// fixed runs 'body' with a directory of these people.
fixed = [A, N](known : #Map[String, String], body : () <- (..N, #Directory) -> A) -> A {
	body() <- (#Directory(email = (name) { lookup(known, name) }))
}

// entry returns the name and the address of a line.
entry = (line : String) -> (name = String, address = String) {
	parts = strings.split(line, ",")
	(arrays.get(parts, 0), arrays.get(parts, 1))
	|> ((#Some(name), #Some(address))) { (name = name, address = address) }
	 & (_) { raise(#InvalidLine(line = line)) }
}

// lookup returns the address of the person.
lookup = (known : #Map[String, String], name : String) -> String {
	maps.get(known, name) |> (#Some(address)) { address } & (#None()) { raise(#UnknownPerson(name = name)) }
}

// greet writes to a person of the directory.
greet = (name : String) <- (directory : #Directory) { print("Write to " <> directory.email(name)) }

main = () {
	fixed(maps.of(ada = "ada@example.org"), () { greet("ada") })
}
```

### Operations

An operation needs only `#Fail`, `#Scope`, and what the functions that it receives need (`..N`), as `email` above does.
Where two of its parameters have one type, name them, as in `send = (address : String, text : String) -> ()`: every
implementation then binds these names, and a caller can give the arguments by name.
Every caller needs what an operation needs, and every test double has to accept it. What only an implementation needs,
the function that makes the service requires, and its operations provide with `<-`, as in [When to name a
service](#when-to-name-a-service). Give a service few operations, since every double implements all of them. Write the
conveniences as functions of the module. Where the functions of a module are the usual way to use its service, as those
of `commands` and `sql` are, each operation that programs call has one. Elsewhere, write no function that only passes a
call on: it would be a second way to do the same, and would hide where the work is done.

Bad:

```i
(
	(FileError) = std/system/files,
)

// #Directory makes every caller of 'email' need files, also the one whose directory is not in a file.
#Directory = (
	email = (String) <- (#Files, #Fail[FileError]) -> String,
)

// live reads an address from a file of the name.
live = () -> #Directory {
	#Directory(email = (name) <- (files : #Files) { files.read(name) })
}

main = () {
	print(show(files.memory(arrays.of(("ada", "ada@example.org")), () { live().email("ada") })))
}
```

## Concurrency

### Structured tasks

Run tasks with `tasks.both`, `all`, `map`, `race`, and `timeout`, which end their tasks before they return. Over a
collection, use `tasks.map`, which runs at most `concurrency` tasks at a time, 16 unless you say otherwise; `tasks.all`
starts all at once. Let a function do its work before it returns, and let its caller decide whether to run it beside
other work.

Good:

```i
measure = (word : String) <- (clock : #Clock) -> Int {
	clock.sleep(10)
	strings.length(word)
}

main = () {
	words = arrays.of("one", "two", "three")
	print(show(tasks.map(words, measure, concurrency = 2)))
}
```

Bad, because every word gets a task at once, however many there are:

```i
measure = (word : String) <- (clock : #Clock) -> Int {
	clock.sleep(10)
	strings.length(word)
}

main = () {
	words = arrays.of("one", "two", "three")
	print(show(tasks.all(arrays.map(words, (word) { () <- (_ : #Clock) { measure(word) } }))))
}
```

Use `tasks.start` only for work that runs beside other work, inside a `scopes.run` that ends with that work. The scope
then cancels the task.

Good:

```i
report_progress = () <- (clock : #Clock) -> () {
	clock.sleep(1000)
	print("working")
	report_progress()
}

main = () <- (clock : #Clock) {
	scopes.run(() {
		_ = tasks.start(report_progress)
		clock.sleep(2500)
	})
}
```

### Updates of shared state

The function that you give to `states.modify` or to the `update` of a `#State` computes the next value and does nothing
that can wait, such as taking from a queue or calling a service that it holds: every other task that uses the state
waits while it runs. An offer to an unbounded queue never waits, and may be made there. The compiler rejects a function
that requires a service from its caller, but not one that waits.

Good:

```i
count_line = (lines : queues.#Queue[String]) <- (total : #State[Int]) -> () {
	options.each(lines.take(), (line) {
		_ = total.update((sum) { sum + strings.length(line) })
		()
	})
}
```

Bad, because `take` can wait while the state is held:

```i
count_line = (lines : queues.#Queue[String]) <- (total : #State[Int]) -> () {
	_ = total.update((sum) {
		lines.take() |> (#Some(line)) { sum + strings.length(line) } & (#None()) { sum }
	})
	()
}
```

### Releasing resources

Release what you acquire on every path, as [Cleanup](#cleanup) says. Cancellation does not end a cleanup; keep other
steps together with `scopes.uncancellable`, around those steps only.

## Macros and foreign regions

### Functions before macros

Write a macro only for what a function cannot do, such as work with the syntax of its arguments. To compute a value
while the program compiles, call an ordinary function with `@`. A function says in its type what it takes and gives,
while a macro takes syntax, and its mistakes appear where it is used. To delay work, take a function.

Good:

```i
print_if = [N](verbose : Bool, message : () <- (..N) -> String) -> () {
	@if(verbose, print(message()), ())
}
```

Bad:

```i
print_if = (verbose : #Syntax, message : #Syntax) { `{ @if(~verbose, print(~message), ()) } }
```

### Foreign regions

Write a foreign region to reach .NET, or to speed up a path that you have measured, and keep the rest in i. The compiler
cannot check what a region does, and a loop in it that never checks for cancellation cannot be stopped. Write C#, unless
the library is made for F#. Take an array that the region only reads as `ImmutableArray<T>`, and return a union, such as
`Option<T>`, rather than taking a function for each outcome. Take a function that can wait as a parameter, not in a field of a
struct: a delegate in a field returns no task, so it holds its thread while it waits.

Good:

```i
--- csharp pure
public static Option<string> Host(string address) =>
    System.Uri.TryCreate(address, System.UriKind.Absolute, out var uri) ? new Some<string>(uri.Host) : new None();
--- i
main = () { print(show(host("https://example.com/books"))) }
```

Mark a region `pure` only if its functions read and change nothing but their arguments and what their needs stand for.
Scheduling, such as which of several ready tasks goes on, and a diagnostic that reports a defect are not effects; the
clock, random numbers that a result depends on, files, and the environment are.
State an effect with a `[Need]` parameter, or leave the region impure and wrap it in a service with `live`.

Good:

```i
--- csharp
public static long Processors() => System.Environment.ProcessorCount;
--- i
#Machine = (processors = () -> Int)

live = () <- (foreign : #Foreign) -> #Machine {
	#Machine(processors = () { processors() <- (foreign) })
}

main = () <- (foreign : #Foreign) {
	machine = live() <- (foreign)
	print(show(machine.processors()))
}
```

Bad, because the region reads the computer and promises that it does not:

```i
--- csharp pure
public static long Processors() => System.Environment.ProcessorCount;
--- i
main = () { print(show(processors())) }
```

### Mistakes in macros

A macro, like any function that returns syntax, reports a mistake of its caller with `syntax.error`, which is a
diagnostic at the call. A panic is reported as a failure of the macro.

Good:

```i
// percent is a percentage that the program writes.
percent = (value : Int) -> #Syntax {
	@if(value >= 0 && value <= 100, syntax.number(value), syntax.error("A percentage is from 0 to 100."))
}

main = () {
	print(show(@percent(40)))
}
```

## Tests

These decisions say how to meet [useful test failures](guide.md#useful-test-failures) with `std/testing`. An assertion
raises a `String`. This is the exception to the rule that a failure is a nominal type. The examples are test modules. In
a project, each is a file `x_test.i`, and the code that it tests is in `x.i`. Here, both are in one block.

### Test modules

Put the tests of `x.i` into `x_test.i` beside it. Put tests that cover several modules, or the whole package, into a
test module that is named for what it checks. A reader then finds the tests of a module without a search.

Good:

```text
src/lending.i
src/lending_test.i     the tests of 'lending'
src/checkout_test.i    the tests of 'lending' and 'reminders' together
```

### Public interfaces

Test what a module exports. Do not export something from a module that others use only so that a test can reach it. To
test a part by itself, put it into a module of its own that exports it, and let the public module export only what is
meant for others. A test sees what every other module sees, so a test through the public interface still works after the
inside of the module changes. [DESIGN](../DESIGN.md) has the reason.

Good:

```text
src/notes.i                  exports 'section', which others call
src/notes/headings.i         exports 'heading', which 'notes' uses
src/notes/headings_test.i    the tests of 'heading'
```

### Test names

Name a test with a sentence in `snake_case` that states one behavior, not with a function or a topic. Name a test that
only measures for what it measures, such as `the_cost_of_sorting`. Export the tests in the order in which you define
them.

The name is what the report shows and what `--filter` selects. The report follows the order of the exports. The first
failure ends a test, so a test of one behavior says more.

Good:

```i
(
	an_empty_cart_is_free,
	three_items_get_a_discount,
)

total = (count : Int) -> Int { count * 10 - count / 3 * 5 }

an_empty_cart_is_free = () { testing.equal(total(0), 0) }

three_items_get_a_discount = () { testing.equal(total(3), 25) }
```

Bad:

```i
(
	total_test,
)

total = (count : Int) -> Int { count * 10 - count / 3 * 5 }

total_test = () {
	testing.equal(total(0), 0)
	testing.equal(total(3), 25)
}
```

### Assertions

Put the call under test into the assertion, with the actual value first: `testing.equal(actual, expected)`. Use `equal`
and `not_equal` to compare values, and `contains` for a part of a text. A failure then shows both values, and the line
that it reports shows the call.

Good:

```i
(
	the_total_is_the_sum_of_the_prices,
)

total = (prices : Array[Int]) -> Int { arrays.sum(prices) }

the_total_is_the_sum_of_the_prices = () {
	testing.equal(total(arrays.of(10, 19)), 29)
}
```

Bad, because the failure says neither what was computed nor what was expected:

```i
(
	total_works,
)

total = (prices : Array[Int]) -> Int { arrays.sum(prices) }

total_works = () {
	result = total(arrays.of(10, 19))
	testing.check(result == 29, "The total is wrong.")
}
```

Good, for a part of a text:

```i
(
	the_report_counts_the_overdue_books,
)

report = (overdue : Int) -> String { show(overdue) <> " books are overdue\n" }

the_report_counts_the_overdue_books = () {
	testing.contains(report(2), "2 books are overdue")
}
```

Bad, because a failure shows the text, but not the part that is missing:

```i
(
	the_report_counts_the_overdue_books,
)

report = (overdue : Int) -> String { show(overdue) <> " books are overdue\n" }

the_report_counts_the_overdue_books = () {
	testing.check(strings.contains(report(2), "2 books are overdue"), report(2))
}
```

### Predicates and messages

Do not compare the result of a predicate with `#True()` or `#False()`: a failure then says only that one is not the
other. Compare a value that says more, such as `testing.equal(maps.size(left), 0)` instead of `maps.is_empty(left)`.
Where there is no such value, use `check` with a message that shows the input. The same holds for an operation that
reports with a `Bool` what it did, such as one that adds a job only once: use `check`, and say what happened. A tuple of
one predicate over a few literal inputs is a [whole value](#whole-values).

Good:

```i
(
	what_is_removed_is_gone,
	an_address_needs_exactly_one_at_sign,
)

is_address = (text : String) -> Bool { arrays.length(strings.split(text, "@")) == 2 }

what_is_removed_is_gone = () {
	testing.equal(maps.size(maps.remove(maps.of(ada = 36), "ada")), 0)
}

an_address_needs_exactly_one_at_sign = () {
	testing.each(arrays.of("ada", "ada@example@org"), (text) {
		testing.check(not(is_address(text)), "'" <> text <> "' was accepted.")
	})
}
```

The message of `check` or `fail` says what went wrong, and shows the value where there is one. Do not state what
should be true: a reader sees the message only when it is not, so `"The text is compressed."` says the opposite of what
happened.

Good:

```i
(
	the_compressed_text_is_small,
)

the_compressed_text_is_small = () {
	size = bytes.length(encoding.to_gzip(strings.repeat("over and ", 1000)))
	testing.check(size < 200, "The compressed text has " <> show(size) <> " bytes, not fewer than 200.")
}
```

### Whole values

Compare a whole value, such as a record, an array, or a set, with one `equal`, not one key or element at a time. One
failure then shows every difference, and nothing is forgotten, while one `equal` for each key stops at the first
difference. A tuple can compare facts that belong together: parts of one result, or one function for a few literal
inputs on one line. Assert unrelated calls separately, so that a reader does not have to count positions. Compare only
what is promised: sort results whose order is not part of the contract, and do not compare messages of .NET or of the
operating system.

Good:

```i
(
	a_line_has_a_name_and_an_age,
)

parse = (line : String) -> (name = String, age = Int) {
	fields = strings.split(line, ",")
	(name = arrays.at(fields, 0), age = strings.parse_int(arrays.at(fields, 1)) |> options.default_value(0))
}

a_line_has_a_name_and_an_age = () {
	testing.equal(parse("Ada,36"), (name = "Ada", age = 36))
}
```

### Expected failures

Use `testing.raises` and compare the whole failure value. Do not use `catch` with `#Error(_)`, which accepts any
failure. Keep the body of `raises` to the one call that should fail: a failed assertion inside it is a failure too, and
`raises` returns it. An assertion that has to run inside, such as one within a transaction that then fails, is fine:
its failure does not equal the expected one, so the test fails.

Good:

```i
(
	no_more_than_the_balance_can_be_taken,
)

// #Insufficient says that the balance does not cover the amount.
#Insufficient = (balance = Int, amount = Int)

withdraw = (balance : Int, amount : Int) <- (_ : #Fail[#Insufficient]) -> Int {
	@if(amount > balance, raise(#Insufficient(balance = balance, amount = amount)), balance - amount)
}

no_more_than_the_balance_can_be_taken = () {
	testing.equal(testing.raises(() { withdraw(10, 20) }), #Insufficient(balance = 10, amount = 20))
}
```

To check only a part of a failure, match it, and in the branches of the other cases fail with what was expected and what
was raised. Do not replace another failure with a default value such as `""`, which hides it.

Good:

```i
(
	an_unknown_user_is_named,
)

// #UnknownUser says that no user has the name.
#UnknownUser = (name = String, known = Array[String])

// #InvalidName says that the name is empty.
#InvalidName = ()

age : (String) <- (#Fail[#UnknownUser | #InvalidName]) -> Int =
	  ("ada") { 36 }
	& ("") { raise(#InvalidName()) }
	& (name) { raise(#UnknownUser(name = name, known = arrays.of("ada"))) }

an_unknown_user_is_named = () {
	testing.raises(() { age("alan") })
	|> (#UnknownUser(name, ..)) { testing.equal(name, "alan") }
	 & (other : #InvalidName) { testing.fail("Expected '#UnknownUser', but got " <> show(other) <> ".") }
}
```

### Expected panics

Use `testing.panics` only for a panic that the module documents. Where your package writes the message, compare it: it
tells the intended panic from another defect, such as an index outside an array. A check that the message is not empty
proves nothing, because every panic passes it.

Good:

```i
(
	a_page_of_no_size_is_a_mistake,
)

pages = (items : Array[Int], size : Int) -> Array[Array[Int]] {
	@if(size > 0, arrays.chunks(items, size), panic("library.pages: the size must be positive."))
}

a_page_of_no_size_is_a_mistake = () {
	testing.equal(testing.panics(() { pages(arrays.of(1), 0) }), "library.pages: the size must be positive.")
}
```

### Assertions in tasks and callbacks

Assert in the task of the test. Do not assert inside `catch`, in a branch of `tasks.race`, or in a task that nothing
waits for. These drop a failure or make it a value, so the test can pass. Return the result from the task, and assert on
it. A test double or a server handler usually cannot raise the failure of an assertion, and where it can, the code under
test can catch it. Let it `panic` instead: a panic fails the test, and code under test cannot catch it. The exception is
a handler that `server.serve` runs: the server answers its panic with status 500, so assert on the answers.

Good:

```i
(
	each_list_has_its_total,
)

total = (prices : Array[Int]) -> Int { arrays.sum(prices) }

each_list_has_its_total = () {
	totals = tasks.map(arrays.of(arrays.of(1, 2), arrays.of(3)), total)
	testing.equal(totals, arrays.of(3, 3))
}
```

Bad, because both tests pass although the total is not 4:

```i
(
	a_total_in_the_background,
	a_total_that_is_caught,
)

total = (prices : Array[Int]) -> Int { arrays.sum(prices) }

a_total_in_the_background = () {
	_ = tasks.start(() { testing.equal(total(arrays.of(1, 2)), 4) })
	()
}

a_total_that_is_caught = () {
	_ = catch(() { testing.equal(total(arrays.of(1, 2)), 4) })
	()
}
```

### Table-driven tests

When several inputs run through the same steps, use `testing.each(rows, body)`. Do not call assertions in `arrays.each`
over such inputs: the first failure ends the test, and the report does not name the row. A loop that only repeats one
step, such as many requests to one server, may assert inside, since there is no row to name.

- The name of a step is its row, as `show` writes it. Where the values do not explain themselves, use a labeled set,
  such as `(compressed = #True())`. Do not make a row only a function or a Boolean, which gives a step no useful name.
- Rows do not depend on each other. The exception is a timeline, in which each row states its time, in ascending order.
- The body has no branches that check different rows in different ways. Split the table.
- A few assertions with literal inputs, one on each line, need no table, because the reported line shows the input.

Good:

```i
(
	percentages_are_rounded_down,
)

percent = (part : Int, whole : Int) -> Int { part * 100 / whole }

percentages_are_rounded_down = () {
	rows = arrays.of((part = 1, whole = 3, want = 33), (part = 2, whole = 3, want = 66))
	testing.each(rows, (row) { testing.equal(percent(row.part, row.whole), row.want) })
}
```

### Steps

Use `testing.step(name, body)` for the named parts of one scenario that share what the test made. Name a step with a
short lowercase phrase without a period. A step that fails does not stop the next one, and the report names it. Write
independent behaviors as separate tests: `--filter` selects tests, not steps.

Good:

```i
(
	a_queue_gives_what_it_was_given,
)

a_queue_gives_what_it_was_given = () {
	queue = queues.unbounded[String]()
	queue.offer("a")
	queue.offer("b")
	testing.step("in the order of the calls", () { testing.equal(queue.take(), #Some("a")) })
	testing.step("also after the end", () {
		queue.close()
		testing.equal(queues.drain(queue), arrays.of("b"))
	})
}
```

### Setup and helpers

Write setup as a function that takes the rest of the test as `body`: it makes what the test needs, calls `body`, and
releases what it made. Name it for the world that it makes, such as `stocked` or `with_server`. There are no hooks. Do
not make resources in module-level definitions, and let a failure of the setup end the test. Each test then shows what
it needs, and tests share nothing.

Good:

```i
(
	the_shelf_has_its_book,
)

// stocked runs 'body' with a database in memory that has one book.
stocked = [A, E, N](body : () <- (..N, #Sql, #Fail[E]) -> A) -> A {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table book (title text); insert into book values ('Emma')")
		body()
	})
}

the_shelf_has_its_book = () {
	stocked(() { testing.equal(sql.rows("select title from book"), arrays.of(arrays.of("Emma"))) })
}
```

Other helpers return values, and the test asserts, because the test knows which case it checks. A helper asserts only if
its message still shows the values; the report lists the line of its caller too. Do not write an assertion library.

Good:

```i
(
	a_third_is_about_333_thousandths,
)

// near fails the test if the numbers differ by more than 0.001.
near = (actual : Float, expected : Float) {
	testing.check(math.abs(actual - expected) <= 0.001, show(actual) <> " is not near " <> show(expected) <> ".")
}

a_third_is_about_333_thousandths = () { near(1.0 / 3.0, 0.333) }
```

### Test doubles

Test with the real thing where it can run in a test, such as `sqlite.memory`, `files.memory`, `rpc.local`, and
`http.fixed`, because it behaves as in the program. Where it cannot, give the test a value of the service type, and name
it for what it does, such as `recording` or `refusing`, not `mock`. Check what came out, not which calls were made. A
double panics on a call that it does not expect, because code under test can catch a failure but not a panic. Do not add
a service only for a test.

Good:

```i
(
	a_new_member_is_welcomed,
	a_member_without_an_address_gets_no_mail,
)

// #Mailer sends a mail to an address.
#Mailer = (send = (address : String, text : String) -> ())

welcome = (name : String, address : String) <- (mailer : #Mailer) -> () {
	@if(address == "", (), mailer.send(address, "Welcome, " <> name <> "."))
}

a_new_member_is_welcomed = () {
	sent = queues.unbounded[(String, String)]()
	recording = #Mailer(send = (address, text) { sent.offer((address, text)) })
	welcome("Ada", "ada@example.org") <- (recording)
	sent.close()
	testing.equal(queues.drain(sent), arrays.of(("ada@example.org", "Welcome, Ada.")))
}

a_member_without_an_address_gets_no_mail = () {
	refusing = #Mailer(send = (address, _text) { panic("signup_test.refusing: a mail was sent to '" <> address <> "'.") })
	welcome("Ada", "") <- (refusing)
}
```

### Time, files, and networks

A test that depends on the speed of the computer, or on what other tests share, fails at random.

- Rely on the world of the test: its clock is virtual and starts with the year 2000, its random numbers are the same in
  every run, and it has no files.
- Do not wait in real time for something to happen. Wait for a queue or a task.
- Use `testing.real` only for what needs the real world, and name the real services in its body.
- Skip a test whose server or program is missing, with a reason that names it.
- On the real clock, set limits far above what is needed.
- Tests run at the same time, so give each test its own files and tables, and let a server listen on port 0.
- Read test data from a file while the module compiles, with `@`, or with `testing.real`.

Good:

```i
(
	a_session_ends_after_a_day,
)

is_expired = (since : Int) <- (clock : #Clock) -> Bool { clock.now() - since >= 86400000 }

a_session_ends_after_a_day = () <- (clock : #Clock) {
	started = clock.now()
	testing.check(not(is_expired(started)), "A new session has expired.")
	clock.sleep(time.days(1).milliseconds)
	testing.check(is_expired(started), "A session has not expired after a day.")
}
```

Good:

```i
(
	std/system/commands,
)

(
	git_answers_when_it_is_installed,
)

git_answers_when_it_is_installed = () {
	testing.real(() <- (_ : commands.#Commands) {
		catch(() { commands.run(commands.command("git", "--version")) })
		|> (#Ok(finished)) { testing.equal(finished.status, 0) }
		 & (#Error(commands.#NotStarted(..))) { testing.skip("The program 'git' is not installed.") }
	})
}
```
