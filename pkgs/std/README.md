# std: the standard library

The library of i is an ordinary package. It is written in i, and where it needs .NET it has `--- csharp` regions, which
are the same regions that any program can write. It has no access that a program lacks, so it is also the largest
example of how to write an i library. It is a project like any other: `i check pkgs/std` checks it.

The toolchain carries it, and every package depends on it, so a program needs no `i.toml` entry and, for most names,
no import. It pays only for what it uses: the modules that nothing imports are not read, the functions that nothing
mentions are not checked, and their regions are not compiled. The [roadmap](../../ROADMAP.md) says what is planned.

## Effects

A function that reads a file, the time, or a random number says so in its type, because it **needs** a service:

```
greet = (name : String) { print("Hello, " <> name <> "!") } // (String) <- (#Console) -> ()
```

The compiler infers what a function needs from the functions that it calls. A function that uses a service itself names
it, and then calls the functions that the service has:

```
count_lines = (path : String) <- (files : #Files) { arrays.length(strings.lines(files.read(path))) }
```

`main` can need the services of the real world, which [`host`](src/host.i) provides. Any other caller can provide
something else:

```
counts_the_lines = () {
	kept = files.memory(arrays.of(("a.txt", "one\ntwo")), () { count_lines("a.txt") }) // no file is touched
	testing.equal(kept.value, 2)
}
```

A call of `@` runs while the program compiles, and `host` provides for it as well: files that it can only read. So a page
or a query is a file of its own and still a part of the program, which is compiled again when the file has changed:

```
contents = (path : String) <- (files : #Files) { files.read(path) }
page = @contents("page.html") // from the directory of the package
```

There is nothing new to learn here. A service is a set whose members are functions, and a need is what a function lacks
(Section 4 of the [specification](../../SPEC.md)). The module of a service has its type, such as `#Files`; `live`, the
service of the real world; what stands in for it in a test; and the functions that do more than to pass a call on, such
as `clock.elapsed` and `random.shuffle`. The ideas of effect systems, such as those of
[Effect](https://github.com/Effect-TS/effect), are those of the language:

| Idea | In i |
|---|---|
| What a program requires | needs |
| Typed errors | `#Fail[E]`, where `E` is a union of nominal types |
| Handling one error and passing on the rest | match on `#Error(...)`, and `raise` what is left |
| A layer that provides a service | a function that takes a function, such as `clock.virtual` |
| A wrapper around a service | a function that needs a service and provides it, such as `log.prefixed` |
| Releasing a resource | `ensure(body, cleanup)`, or `scopes.acquire` in a function that needs `#Scope` |
| A fiber, and its supervision | `tasks.start`, in a scope |
| Giving up on a failure that nothing can answer | `or_panic(body)` |
| A test double | another value of the service type |

A service of your own is made in the same way. If it uses other services, a function that names them makes it:

```
#Mail = (send = (String, String) -> ())

welcome = (member : String) <- (mail : #Mail) { mail.send(member, "Welcome!") }

// Mail that is written to the log instead of being sent.
logged = () <- (log : #Log) -> #Mail {
	#Mail(send = (to : String, text : String) { log.info("mail", to = to, text = text) })
}

main = () { welcome("ada@example.com") <- (logged()) } // info: mail text="Welcome!" to="ada@example.com"
```

| Service | Real world | Without it |
|---|---|---|
| `#Console` | standard input, output, and error | `console.capture`, `console.silent` |
| `#Files` | the file system | `files.memory` |
| `#Clock` | the time, and waiting | `clock.virtual` |
| `#Random` | numbers that differ in every run | `random.seeded` |
| `#Process` | arguments, environment variables, exit status | `process.fixed` |
| `#Commands` | other programs of the computer | `commands.fixed` |
| `#Log` | messages on standard error | `log.capture`, `log.silent` |
| `#Telemetry` | spans and measurements, for whatever listens | `telemetry.capture`, `telemetry.silent` |
| `#Http` | requests over the network, from `http.live` | `http.fixed` |
| `#Network` | permission to reach other computers, for `http.live` and `server` | |
| `#Foreign` | permission to call any foreign function, which only `main` receives | |

## Messages, spans, and measurements

`#Log` takes messages for people, with fields: `log.info("returned", book = 3)`. `#Telemetry` takes what machines read:
spans, which say how long a part of the work took and what it was a part of, and measurements. A span runs a function;
the labels after it are attributes, and a failure or a panic in it marks it as failed:

```
lend = (book : Int) <- (telemetry : #Telemetry) {
	telemetry.span("lend", () { give(book) }, book = book)
	telemetry.count("books.lent", 1)
}
```

`telemetry.record` adds a value to a histogram, such as a duration, `telemetry.gauge` sets a value that goes up and
down, and `telemetry.annotate` adds attributes to the span that runs. The spans of `std/http` and `std/http/server` come
from .NET itself, which also sends the header `traceparent` of W3C, so that the spans of a request are parts of one trace
in both programs. Nothing is recorded unless something listens, such as `dotnet-counters` or the package
[`otel`](../otel), which sends everything to a collector of OpenTelemetry. In a test, `telemetry.capture` keeps what a
function records:

```
recorded = telemetry.capture(() { lend(3) })
testing.equal(recorded.measurements, arrays.of(("books.lent", 1)))
```

## Files and other programs

`#Files` reads and writes files whole, in parts, or line by line, copies, renames, and removes them, tells what a path
holds, and makes temporary directories that last as long as a scope. `files.watch` gives a queue of the changes of a
file or a directory. `files.memory` does all of it in memory.

```
notes = () <- (files : #Files, _ : #Scope) {
	files.write("notes.txt", "one\ntwo\n")
	files.read_lines("notes.txt", print)
	directory = files.temporary_directory() // removed with what it contains when the scope ends
	queues.each(files.watch(directory), (change) { print(show(change)) }) // until cancelled
}
```

`#Commands` runs other programs, with their arguments as they are, without a shell. Its functions are those of
[`commands`](src/system/commands.i): `output` returns what a program writes, `run` also its status and what it wrote to standard
error, and `start` lets a program talk to one while it runs. A program ends with the task that waits for it or the scope
that started it, with the programs that it has started.

```
version = commands.output(commands.command("git", "--version"))
scopes.run(() {
	sorter = commands.start(commands.command("sort"))
	sorter.write("b\na\n")
	sorter.close()
	print(show(sorter.read_line())) // #Some("a")
})
```

## Data

A program describes its data once, as a **schema**. Reading JSON, checking it, writing it, and its JSON Schema
follow from the description.

```
#User = (name = String, born = Int, nickname = Option[String])

user = @schemas.of[#User](name = schemas.string |> schemas.min_length(1), born = schemas.int |> schemas.minimum(1800))

main = () {
	ada = schemas.parse(user, "{\"name\": \"Ada\", \"born\": 1815}") // a '#User'
	print(schemas.stringify(user, ada))                              // {"born":1815,"name":"Ada"}
}
```

A value that the schema does not accept raises `#Invalid` with every issue and its place, such as
`$.born: Expected an integer, but found a string.`; `schemas.validate` returns them as a `Result` instead.

`@schemas.of[T]()` writes the schema that follows from a type, and the keys that need more than their type says get a
schema of their own, as `name` does here. It is a macro, which reads the definition of the type and writes calls of
ordinary functions, such as `schemas.record` and `schemas.member`. An instant of `std/system/time` is a text of ISO 8601
and a duration a number of milliseconds, as their schemas `time.schema` and `time.duration_schema` write them, and a
decimal of `std/data/decimals` is a text, which keeps every digit, as `decimals.schema` writes it. `@schemas.of(...)` takes
the schema of each key instead:

| `@schemas.of(...)` | Value of the program | JSON |
|---|---|---|
| `(name = s, ...)` | `(name = T, ...)` | an object |
| `(s, t)` | `(S, T)` | an array |
| `#User(name = s, ...)` | `#User` | an object |
| `#Meter(s)` | `#Meter` | what `s` writes |
| `#Circle(radius = s), #Square(side = t)` | `#Circle \| #Square` | an object with `"$type": "Circle"` |

If the members have other names in JSON, `schemas.renamed` says which: `|> schemas.renamed(schemas.to_camel_case)`
reads and writes `created_at` as `createdAt`. A schema that the macro cannot write, such as one with another
representation in JSON or one for `String | Int`, is made with `schemas.transform` or as a value of `#Schema`.
`schemas.keyword` adds a keyword to the JSON Schema that i has no function for. The shape of the data is a value too
(`schemas.#Object`, `schemas.#Union`, and so on), so that a program or a library can derive other things from it.

`protobuf` is one of these: the same schema also describes a message of Protocol Buffers, which has numbers in place of
names and so takes fewer bytes.

```
message = protobuf.message(user)
data = protobuf.encode(message, ada)          // 8 bytes, where the JSON has 26
print(protobuf.document(message.definitions)) // the '.proto' file for other programs
```

## Concurrent work

Tasks are functions that run at the same time. One that waits holds no thread, so a program can have as many as its
memory holds. Values cannot change, so tasks share them freely, and they share the services of their caller.

```
pages = tasks.map(addresses, fetch, concurrency = 8)          // at most 8 at a time, results in order
(user, orders) = tasks.both(() { load_user(id) }, () { load_orders(id) })
found = tasks.timeout(time.seconds(2), () { search(query) }) // '#None' if it did not end in time
```

No task outlives the function that started it: when one fails, the others are cancelled, and the failure reaches the
caller with its type. If several fail at the same moment, the first does, as with `errgroup` of Go. A cancelled task
stops where it waits or, if it computes, where it next calls itself, and its cleanups run.

A **scope** is how a function leaves something running, or open, for its caller. That it does so is a part of its type,
because it needs `#Scope`:

```
connect = (address : String) <- (_ : #Scope, _ : #Network) -> Connection {
	connection = scopes.acquire(() { open(address) }, close)
	_ = tasks.start(() { keep_alive(connection) })
	connection
}

scopes.run(() {
	connection = connect("db.example")
	query(connection, "select 1")
}) // cancels 'keep_alive' and waits for it, and then closes the connection
```

`tasks.start` returns a `#Task`: `join` waits for its result or raises its failure, `await` says how it has ended, and
`cancel` ends it. A panic cannot go unnoticed: in any task, also in one that nothing waits for, it stops the program after
the cleanups have run.

| To | Use |
|---|---|
| run things at the same time | `tasks.all`, `tasks.map`, `tasks.both`, `tasks.replicate` |
| run something in the background | `tasks.start` in `scopes.run` |
| take the first result, or the first end, or give up | `tasks.race`, `tasks.race_first`, `tasks.timeout` |
| finish a step that was begun, although the task is cancelled | `scopes.uncancellable` |
| hand values from producers to consumers, at their pace | `queues.bounded`, `queues.each` |
| keep only the latest values, or the first ones, for whoever is slow | `queues.sliding`, `queues.dropping` |
| wait for whichever of several queues comes first | `queues.select` |
| tell something to everyone who wants to know | `topics.unbounded`, `topics.each` |
| share a number or a collection between tasks | `states.run`, and `update` |
| try again, or do something again | `schedules.retry`, `schedules.repeat` |
| compute a value once and keep it for a while | `caches.run` |
| read settings from the environment | `config.load`, with a schema |

A cache computes the value of a key once and keeps it, up to `capacity` of them, dropping the one used longest ago, and
each for `lifetime`, if that is given. Calls for a key whose value is being computed wait for it, and a failure reaches
them and is not kept. The computation has what `caches.run` has, not what a caller has, so it is not part of a
transaction that a caller is in:

```
caches.run((id : Int) { load_book(id) }, (books) { books.get(7) }, lifetime = #Some(time.minutes(5)))
```

The choices of `queues.select` are ordinary functions, and the first that offers or takes a value goes on, while the
others are cancelled and have offered and taken nothing:

```
queues.select(arrays.of(
	() { jobs.take() |> (#Some(job)) { work(job) } & (#None()) { () } },
	() { stop.take() |> (_) { print("stopping") } },
	() {
		time.sleep(time.seconds(1))
		print("nothing to do")
	},
))
```

Each choice is a task, so choosing between two queues takes 2 to 5 µs. A program that hands over millions of values each
second gives them all to one queue instead.

A queue hands each value to one task. A topic hands it to all who are subscribed when it is published, each of whom has a
queue of its own:

```
added = topics.unbounded[#Note]()

topics.each(added, (note) { print(note.title) }) // one task, or many
added.publish(note)                              // another
```

`topics.bounded` lets the publisher wait for the slowest subscriber, and `topics.sliding` and `topics.dropping` let a slow
one miss values, as the queues of these names do. A value takes about 1 µs for each subscriber.

`clock.virtual` tests all of this without waiting. Its time stands still while a task can go on, and jumps to the next
one that sleeps when none can, so hours pass at once and tasks always wake in the same order. If none sleeps either, the
tasks wait for each other, and the program stops with a panic instead of never ending:

```
clock.virtual(0, () {
	found = tasks.timeout(time.hours(1), () { time.sleep(time.hours(2)) })
	print(show(found) <> " at " <> show(time.now())) // #None() at #Instant(milliseconds = 3600000)
})
```

A schedule is a function from the number of delays so far to the next one, so schedules combine as functions do:
`schedules.exponential(delay) |> schedules.capped(longest) |> schedules.limited(5) |> schedules.jittered`. Waiting goes
through `#Clock`, so a test of a schedule takes no time with `clock.virtual`. [`examples/dispatch`](../../examples/dispatch)
uses all of this.

## HTTP

A handler is a function from a request to a response, so middleware is a function from a handler to a handler.

```
hello = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }

main = () {
	server.listen(hello, 8080) // until Ctrl+C
}
```

A server stops when its function has returned, or when the program is to end. It then accepts nothing more and answers
what it has received, as Go does: a handler has `grace`, 20 seconds unless `server.listen` says otherwise, to end. A
stream of events and a WebSocket are cancelled at once, because they never end by themselves.

The server is Kestrel of ASP.NET Core, which comes with the .NET SDK and is included in a native executable. A program
that does not use `server` does not depend on it. A request that the handler cannot answer, because the program stops
while it computes the answer, is answered with 500 and reported; the server goes on. A server that cannot listen, such
as on a port that is taken, raises `#ListenFailed`. With a certificate and its key in PEM, the server speaks HTTPS:

```
main = () <- (files : #Files) {
	server.listen(hello, 443, "0.0.0.0", files.read("fullchain.pem"), files.read("privkey.pem"))
}
```

One port speaks HTTP/1.1 and HTTP/2, and a handler does not see which. A client uses HTTP/2 if a server with HTTPS offers
it; without HTTPS nothing is offered, so an address that begins with `h2c://` says that the server is known to speak it.

Each request that is being answered is a task, and `concurrency`, 1024 unless `server.listen` says otherwise, bounds
how many handlers compute at the same time, and further requests wait. Streams and WebSockets, which stay open, no longer
count once they have begun, so that they never keep other requests waiting. When nothing was sent on one for 15 seconds,
or as long as `quiet` says, a comment between two events or a ping over the WebSocket keeps proxies from closing it.
`connections`, 8192 by default, bounds what is open at all, below what .NET lets a program hold on macOS.

A client sends requests with the services that `http.live` gives it, and a test gives it `http.fixed`, which answers
with a handler and no network:

```
http.live(() { print(http.get("https://example.com/").status) })
http.fixed(hello, () { print(http.get("http://test/world").body) }) // Hello, /world
```

`http.live` also takes the certificate of a private authority to trust, as `authority`.

The value of a header is text, which both sides send as UTF-8. A name that is not a token, or a value with a line break,
is never sent, so that data can never add a header of its own: the request fails as `#InvalidRequest`, one of the cases
of `http.HttpError`, and a server answers with the status 500 in place of such a response.

A body is a text, bytes, or parts, and `http.body_text` and `http.body_bytes` give the whole of it. A handler answers
with bytes through `http.bytes(data, media_type = "image/png")`, and `files.read_bytes` reads them. Where there are several
types to answer with, `http.preferred(request, kinds)` is the one that the header `Accept` asks for.

`http.cookie(request, name)` reads a cookie, and `http.with_cookie` sets one. A cookie is, unless you say otherwise, sent
only over HTTPS, hidden from the scripts of pages, and not sent with requests of other sites (`SameSite=Lax`);
`http.without_cookie` makes a browser forget it. The client keeps no cookies, so what it receives for one request is
never sent with another. `http.form_value` reads a field of a form that a browser sends.

`sessions` remembers a browser between its requests, such as who has signed in. The data stays on the server, the
browser holds only the random name of its session, and the handler reads and changes it with the service `#Session`:

```
greeting = (request : #Request) <- (session : #Session[String]) -> #Response {
	http.query(request, "name")
	|> (#Some(name)) {
		session.start(name) // signing in begins a new session
		http.text("Welcome, " <> name)
	 }
	 & (#None()) { http.text("You are " <> options.default_value(session.get(), "a stranger")) }
}

main = () {
	sessions.memory(() { server.listen(sessions.handler(greeting, schemas.string), 8080) })
}
```

A session ends 24 hours after it has begun, unless `lifetime` says otherwise, and `session.end` ends it at once. The
store keeps only a digest of each name. `sessions.memory` keeps sessions for one server while it runs; `database.store`
of `std/http/sessions/database` keeps them in SQLite, PostgreSQL, MySQL, or MariaDB, for several servers and across restarts.
The [guestbook](../../examples/guestbook) shows it.

Pages of other sites may call a handler only as far as it allows them (CORS), which `http.cors` does, also for the
requests with which a browser asks first:

```
open_to = (handler : http.Handler[()]) -> http.Handler[()] {
	http.cors(handler, arrays.of("https://app.example.com"), allows_credentials = #True())
}
```

```
signed_in = (request : #Request) -> #Response {
	http.cookie(request, "visitor")
	|> (#Some(name)) { http.text("Welcome back, " <> name) }
	 & (#None()) { http.with_cookie(http.text("Welcome"), "visitor", "Ada", max_age = #Some(time.days(30))) }
}
```

### Bodies in parts

A stream is a function that passes each part to its argument and returns after the last one, so there is nothing new to
learn: a loop writes it, `ensure` releases what it holds, and a client that leaves cancels it.

```
// Server-sent events, each sent at once.
http.events((send) {
	send("started")
	send(http.event("42", name = "progress"))
})

// A download and an upload of any size, in constant memory.
http.stream((write) { or_panic(() { files.read_chunks("video.mp4", write) }) }, "video/mp4")
or_panic(() { files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) }) })
```

A server reads the body of a request when the handler asks for it. `http.body_text` and `http.body_bytes` take all of
it, up to `body_size` bytes of `server.listen`, 30 MB unless it says otherwise; `http.each_chunk`, `http.each_line`, and
`http.each_event` take it as it comes, however long it is. A client sends a body in parts with `http.parts`, and reads
a response as it arrives with the function `receive` of the service:

```
follow = (url : String) <- (client : #Http) {
	client.receive(http.request("GET", url), (response) {
		http.each_event(response, (event) { print(event.data) })
	})
}

upload = (url : String, path : String) <- (files : #Files) {
	http.post(url, http.parts((write) { files.read_chunks(path, write) }))
}
```

What comes after a body, such as whether all of it could be made, is a trailer: the function that writes the parts returns
the trailers, as an array like that of the headers, and `chunks` of an `http.#Stream` returns them to the client. .NET
sends them only with HTTP/2, so a client of HTTP/1.1 is disconnected in place of getting a response that seems complete.

On an M5 Pro, 1 GiB goes up to a server that writes it to a file in 0.9 seconds, and comes down again from the file in
1.1 seconds, with client and server in one process that peaks at 105 MB of memory.

### WebSockets

Over a WebSocket both sides send messages, texts or bytes, at any time. A handler looks at the request, and answers with
a WebSocket or with a response that refuses it. A client connects, and the connection closes when its function returns.

```
chat = (request : #Request) -> #Response {
	http.header(request, "Authorization")
	|> (#Some(name)) { http.websocket((socket) { http.each_message(socket, socket.send) }) }
	 & (#None()) { http.text("Who are you?", status = 401) }
}

http.live(() {
	http.connect("http://localhost:8080", (socket) {
		socket.send("hello")
		socket.receive() |> (message : Option[http.Message]) { print(show(message)) }
	}, arrays.of(("Authorization", "Ada")))
})
```

`receive` is `#None` when the connection has closed, so a loop over the messages ends by itself, and there is nothing
else to learn about doing two things at once: `tasks.race_first` runs the loop that receives beside one that sends what
other tasks put in a queue, and stops the second when the client leaves. A function that only sends asks
`socket.is_open()`. `socket.close(4000, "moved")` says why it closes the connection, and `socket.closed()` is what the
other side said. A client that lists what it can speak in the header `Sec-WebSocket-Protocol` is answered with the one
that the handler chooses, as in `http.websocket(serve, protocol = "chat.v2")`. `http.fixed` runs both sides in memory, so a test needs no network. A browser lets any page connect with the cookies of
the server, so a server that trusts them checks the header `Origin`.

## Procedures

`rpc` describes what a program offers to others, whatever protocol carries the calls. A procedure is data: its name, and
the schemas of what it takes, what it answers, and what can go wrong. A query changes nothing, a mutation can, and a
subscription answers with items as they come.

```
book = @schemas.of[#Book]()
numbered = @schemas.of[(id = Int)]()
missing = rpc.errors(@schemas.of[#NoSuchBook](), status = 404)

find_book = rpc.query("find_book", numbered, book, missing)
add_book = rpc.mutation("add_book", @schemas.of[(title = String)](), book)
new_books = rpc.subscription("new_books", schemas.nothing, book)
```

An error of a nominal type is written with the member `$type`, or as its name if it has no members, as one case of several,
so that a procedure that gets another error does not change how its clients read this one.

One side makes a list of handlers. An answer or an error that the description does not have is a compile error, and so
is a subscription that is handled like a query:

```
handlers = () {
	arrays.of(
		rpc.handle(find_book, (input) { load(input.id) }), // can raise '#NoSuchBook'
		rpc.handle(add_book, (input) { save(input.title) }),
		rpc.publish(new_books, (_, send) { topics.each(added, send) }),
	)
}
```

The other side calls, with the service `#Remote`. What a handler raises is what the call raises:

```
visit = () {
	print(rpc.call(find_book, (id = 7)).title)
	rpc.subscribe(new_books, (), (book) { print(book.title) })
}
```

A call can also fail with an `RpcError`: `rpc.#Unreachable`, `schemas.#Invalid` with the issues if the server does not
accept the input, and `rpc.#Unexpected` for every other answer, with a status whose numbers are those of HTTP in all
protocols. `rpc.local(handlers())` is an `#Remote` within one program, which is what a test needs:
`visit() <- (rpc.local(handlers()))`.

A procedure can say that it needs an authenticated caller. What answers it then has to find out who calls first, from
the token of the request or anything else that says so, and raises an error of the procedure otherwise. Its result
arrives with the input:

```
refused = rpc.errors(@schemas.of[#Unauthorized](), status = 401)
publish_book = rpc.mutation("publish_book", numbered, book, refused, authenticated = #True())

editor = () <- (_ : #Caller, _ : #Fail[#Unauthorized]) -> String {
	rpc.token()
	|> (#Some(token) ? token == secret) { "the editor" }
	 & (_) { failures.raise(#Unauthorized()) }
}

rpc.handle_authenticated(publish_book, editor, (input, name) { publish(input.id, name) })
```

The protocols over HTTP give the handlers the headers of the request as the service `#Caller`, from which `rpc.token()`
reads `Authorization: Bearer`; over a WebSocket of GraphQL, the members of the message with which a browser begins count
as headers. On standard input, on the command line, and with `rpc.local`, the program provides `#Caller`. A client sends
its token with `http.authorized`, and the OpenAPI document says which operations need one. What else a request says
is for the function around the server to read, as [`examples/bookmarks`](../../examples/bookmarks) does for its log.

A token that says who the caller is for a while, without the server keeping anything, is what [`jose`](../jose) makes.

### HTTP

`api` gives procedures a method and a path. From the endpoints follow a server, a client, and an OpenAPI document:

```
endpoints = arrays.of(
	api.get("/books/{id}", find_book),
	api.post("/books", add_book, status = 201),
)

server.listen(api.handler(handlers(), endpoints), 8080)

visit() <- (api.client("http://localhost:8080", endpoints))
```

A name in braces is a part of the path, and `{?page,tag}` at the end are parameters of the query. The other members of
the input are in the query for `get` and `delete`, and otherwise in the body. A procedure without an endpoint is called
with `POST` at its name, `/new_books`, so a program that only calls itself needs no endpoints at all. A subscription is
a stream of server-sent events, which a browser reads with `EventSource`; an event with the name `end` or `failure` is
the last one, so that a lost connection is never taken for the end.

Of the endpoints that fit a request, the most specific one answers, whatever their order: `/books/new` before
`/books/{id}`. The program stops when it makes a handler in which two endpoints fit and neither is more specific, in
which nothing handles an endpoint, or whose path names what the input does not have. `api.described` is a handler that
also answers `GET /openapi.json` with the document. A handler with 20 endpoints takes 4 µs for a request, with reading
the input and writing the answer.

### JSON-RPC

`json_rpc` carries the same handlers as JSON-RPC 2.0, over whatever takes texts in both directions:

```
server.listen(json_rpc.handler(handlers()), 8080)              // a request for each call or batch
(request) { json_rpc.websocket(handlers()) }                   // a connection for many calls
json_rpc.stdio(handlers())                                     // a line of standard input for each message

visit() <- (json_rpc.client("http://localhost:8080"))
http.connect(url, (socket) { json_rpc.connect(json_rpc.over(socket), visit) })
```

The name of a procedure is the method. An input with members is the parameters by name, and a caller can also give them by
position; any other input is the only parameter. An error of the procedure has its status as the code and itself as the
data, and an input that does not fit has the code -32602 with the issues. `json_rpc.connect` also takes handlers, because
on a connection both sides can call. Calls run at the same time, so one that builds on another waits for its answer.

With `json_rpc.stdio`, what a handler prints goes to standard error, so that it cannot be taken for a message.
`json_rpc.described` adds the method `rpc.discover`, which answers with an OpenRPC document.

JSON-RPC has no subscriptions, but it keeps the methods that begin with `rpc.` for extensions. Each item is the
notification `rpc.item` with the `id` of the call and the `item`, and the answer to the call says that it has ended.
The notification `rpc.cancel` with an `id` ends a call that its caller no longer wants. To other programs, everything
else is plain JSON-RPC: StreamJsonRpc, the library of .NET, calls such a server and answers such a client.

### GraphQL

With GraphQL a client says which parts of an answer it needs, and gets several answers with one request:

```
author_of = graphql.link(book, "author", schemas.nothing, author, (books, _) {
	authors = load(arrays.map(books, (book) { book.author_id }))
	arrays.map(books, (book) { options.or_panic(maps.get(authors, book.author_id)) })
})

server.listen(graphql.handler(handlers(), arrays.of(author_of)), 8080)

visit() <- (graphql.client("http://localhost:8080"))                         // a request for each call
graphql.connect("http://localhost:8080", visit)                              // a WebSocket for all calls
```

A query is a field of `Query`, and in the same way a mutation and a subscription. The types follow from the schemas, and
`graphql.document(handlers(), links)` writes them down for other tools. Names are those of GraphQL: `find_book` is
`findBook`. The members of an input are the arguments of the field, and any other input is its argument `value`.

| Schema | Type |
|---|---|
| `schemas.int` | `Long`, with 64 bits, or `Int` if its bounds fit in 32 |
| a nominal type, or data with `schemas.named` | a type with that name; data without a name has that of its place |
| a union | a `union`, and an `input` with `@oneOf` where it is given |
| a union of cases without members, and `schemas.one_of` for words | an `enum` |
| a tuple | a type with the fields `_0`, `_1`, and so on |
| `schemas.dictionary` and `schemas.anything` | `JSON` |

What `schemas.optional` and `schemas.default` describe can be left out. Nothing else can be null, except the field of a
procedure that names errors: it is null when one of them is raised, and the entry in `errors` has the name of the error,
its status, and the error itself. What a client asks for and gives is checked before anything is done.

A link adds a member to a type, which is loaded when a client asks for it. It receives all values of one place of the
answer at once and answers for each, so a hundred books with their authors take two questions to a database, not a
hundred and one. Links next to each other, and the queries of one request, are answered at the same time; mutations run
one after the other.

A client asks for all that the answer of a procedure can have. A type that contains itself is asked for `levels` deep.
To call a server that has nothing to do with i, describe what you need, and write the document that asks for it:

```
viewer = rpc.query("viewer", schemas.nothing, @schemas.of[(viewer = (login = String))]())
documents = arrays.of(graphql.operation(viewer, "{ viewer { login } }"))

found = rpc.call(viewer, ()) <- (graphql.client(url, documents))
print(found.viewer.login)
```

Because a client decides how much it asks for, a server has limits: `levels` of fields within each other, `fields` of a
document, and the `batch` of values for which a link loads its member at once. How long a request takes is still up to
the procedures, so give the public only those that you would let it call that often.

The language is that of the edition of September 2025. Of 200,000 random documents, most of them nearly right, the
server judged and answered all but 47 as graphql-js 17.1 does. In 44 of these the specification asks for what the server
does, and in 3 the document gives `false` for a case without members, which has no meaning here. Requests arrive as the
draft of [GraphQL over HTTP](https://github.com/graphql/graphql-over-http) says, with `POST`, or with `GET` for queries.

A subscription is a stream of server-sent events, or runs over a WebSocket with the protocol `graphql-transport-ws`. The
packages `graphql-sse` and `graphql-ws` speak these in a browser. A browser cannot send headers when it opens a
WebSocket, and handlers do not see the payload with which such a client begins, so a client that signs in with a header
uses events. `@defer`, `@stream`, and federation are not there.

A small query takes 23 µs in the server without the network, and 79 µs if its document has not come before, because the
server remembers documents. One of 100 records with 5 members each takes 0.5 ms, as with JSON-RPC, and 0.7 ms with a link.

### gRPC

`grpc` makes the handlers a service whose messages are Protocol Buffers, for programs in other languages and for many
small calls:

```
library = grpc.service("library.v1.Library", handlers())
server.listen(grpc.handler(library, grpc.reflection(library)), 8080)

visit() <- (grpc.client("http://localhost:8080", "library.v1.Library"))
```

The procedure `find_book` is the method `FindBook`, and a subscription answers with a stream. `grpc.document(library)` is
the `.proto` file from which others make their clients, and `grpc.reflection` tells it to tools that ask the server:

```console
$ grpcurl -plaintext -d '{"id": 7}' localhost:8080 library.v1.Library/FindBook
```

| Schema | Type |
|---|---|
| `schemas.int` | `int64`, or `int32` if its bounds fit in 32 bits |
| a nominal type, or data with `schemas.named` | a message with that name; data without a name is defined where it is used |
| a union | a message with a `oneof` |
| a union of cases without members, and `schemas.one_of` for words | an `enum` |
| `schemas.array`, `schemas.dictionary`, and `schemas.optional` | `repeated`, `map`, and `optional` |
| a tuple | a message with the fields `item_1`, `item_2`, and so on |
| `time.schema` | `google.protobuf.Timestamp` |
| `schemas.anything` | a `string` with JSON |

The number of a field is its place, so add a new member at the end, and leave the old ones where they are. Where that is
too little, keep the `.proto` file and give it to both sides. Then its numbers count, whatever the order in the schema, and a
procedure that does not fit stops the program when it starts. A service that somebody else has written is described in the
same way, with only those members that the program wants to know:

```
definitions = protobuf.parse(files.read("library.proto"))
grpc.service("library.v1.Library", handlers(), definitions)
grpc.client("https://library.example", "library.v1.Library", definitions)
```

An error of a procedure ends the call with the code for its status, such as `NOT_FOUND` for 404, and is itself a message in
the details, so that a client of i raises what the handler raised. An input that does not fit is `INVALID_ARGUMENT` with a
`google.rpc.BadRequest`, which names each member. A call that takes longer than its caller allows is cancelled, and so is
one that its caller leaves.

The handler is one of HTTP like the others. `grpc.is_call(request)` says whether a request is for it, so that a server can
have one port for everything. It also answers gRPC-Web, for browsers, which cannot read trailers. Messages are compressed
with gzip when the caller compresses its own, which the client does with `compresses = #True()`, and `limit` is the most
bytes of one, 4 MiB unless you say otherwise.

The [conformance suite](https://github.com/connectrpc/conformance) 1.0.9 of Connect calls with one message and with one
or many answers over gRPC and gRPC-Web, both versions of HTTP, HTTPS, and gzip: the server passes all of these 868 cases,
and the client all 470 of gRPC. Both work with Grpc.Net 2 of .NET in both directions. Methods that take a stream of
messages are not there, because no procedure has more than one input. The reader of `.proto` files agrees with `protoc`
36.2 about each of the 7,512 files of [googleapis](https://github.com/googleapis/googleapis) that it was given. Groups, an
old way to write a message within another, and the extensions of `proto2` are not there.

A call of a small procedure takes 10 µs in the server without the network, between `api` with 7 µs and JSON-RPC with
16 µs. Over the loopback, with 64 calls at a time, a server of i answers 50,000 calls each second of a client of
Grpc.Net, and a server of ASP.NET Core 150,000.

### Model Context Protocol

`mcp` offers the same handlers to programs with a language model, over HTTP or standard input and output:

```
features = arrays.of(
	mcp.resource("books://{id}", find_book), // what a program can read, at an address
	mcp.prompt(review_book),                 // how a conversation begins, which a person chooses
)

library = () { mcp.server("library", "1.0.0", handlers(), features, instructions = "Ask for one book at a time.") }

server.listen(mcp.handler(library()), 8080)
mcp.stdio(library())
```

Every procedure that is not a feature is a tool, with its summary as the description and its input as the schema.
`mcp.tool` gives it a title and other hints, such as `destructive`. A tool answers with a text if its output is one, with
pictures and other contents if the schema is `mcp.content` or an array of it, and otherwise with data. An error of the
procedure, and an input that does not fit, are answers as well, so that the model can read them and do better.

A handler that needs `#Client` can use the program that calls it. `mcp.progress(3.0, 10.0)` tells how far it is, and
`mcp.ask` asks a person:

```
seat = mcp.form("seat", "Where would you like to sit?", @schemas.of[(row = Int, window = Bool)]())

rpc.handle(book_flight, (flight) {
	mcp.ask(seat)
	|> (mcp.#Accepted(wish)) { reserve(flight, wish.row, wish.window) }
	 & (_ : mcp.#Declined | mcp.#Cancelled) { "Nothing was booked." }
})
```

No request waits for the person. The question is the answer to the first request, and the client sends the request again
with what the person said, so the handler runs again from its beginning, and `mcp.ask` returns: ask before you change
anything. The answers to earlier questions travel with the client, signed. Give the copies of a server that share
their clients the same `secret`.

`mcp.handler` refuses the pages of other sites, except for `origins`, because a page in a browser could otherwise use a
server on the same computer. It does not know who calls: as with any handler of HTTP, the function around it decides
that.

The other side is `std/rpc/mcp/client`. It lists and calls whatever a server has, and with the descriptions it is an
`#Remote`:

```
connection = client.connect("http://localhost:8080", "visitor", "1.0.0")
arrays.each(client.tools(connection), (tool) { print(tool.name) })
visit() <- (client.remote(connection, features))
```

This is the revision 2026-07-28 of the protocol. A server passes all scenarios that the
[conformance suite](https://github.com/modelcontextprotocol/conformance) 0.2.0 requires for it, and it works with the
official C# SDK 2.5.0 in both directions. Clients of the three revisions before can use tools, resources, prompts, and
completions, but such a client cannot be asked and does not hear of changes. The client of `std` speaks only the present
revision. Sampling, roots, and logging, which the revision advises against, have no functions of their own;
`mcp.question` reaches the first two. The extension for tasks, and signing in with OAuth, are not there. A call of a small
tool takes 31 µs in the server without the network, one of the same procedure 15 µs as JSON-RPC and 6 µs with `api`.

[`examples/notes`](../../examples/notes) offers one service over HTTP, all three ways of JSON-RPC, both ways of GraphQL,
gRPC, and the Model Context Protocol.

### Command line

`cli` makes the command line of a program from handlers: the input of a procedure is the arguments of a command, and its
schema makes the parser, the help, the messages about what is wrong, and the completions of bash, zsh, and fish.

```
serve = rpc.mutation("serve", @schemas.of((
	root = cli.positional(schemas.string) |> schemas.describe("The directory to serve."),
	port = schemas.default(schemas.int, 8080) |> schemas.describe("The port to listen on."),
	open = schemas.bool |> cli.short("o") |> schemas.describe("Open a browser."),
)), schemas.nothing, summary = "Serves a directory.")

start = (input : (root = String, port = Int, open = Bool)) <- (console : #Console) -> () {
	console.write("serving " <> input.root <> " on " <> show(input.port) <> "\n")
}

main = () -> Int { cli.run(rpc.handle(serve, start)) }
```

```console
$ site --help
Serves a directory.

Usage: serve [options] <root>

Arguments:
  <root>  The directory to serve. (required)

Options:
      --port <int>  The port to listen on. (default: 8080)
  -o, --open        Open a browser.
  -h, --help        Shows this help.
$ site public --port=80
serving public on 80
$ source <(site --completions bash)
```

`cli.commands(name, summary, handlers)` makes a program with a command for each procedure, and a name with `.` is a
command in a group, as `remote.add` is `remote add`. The program prints what the procedure answers as JSON, and a string
as it is; an error of the procedure ends it with status 1, and wrong arguments with status 2. A member `dry_run` is the
option `--dry-run`; a `bool` is a flag, and `--no-dry-run` sets it to false; a sequence takes its option once for each
element; a member of a record inside adds its name, as in `--database-url`; `cli.positional` gives a member by its
place, and `cli.short` a name of one letter; and `--` ends the options.

### Another protocol

A protocol is a function from handlers to a server, and one that makes an `#Remote`. `rpc.#Handler` and `rpc.#About`
have what they need, and nothing in `api` is out of the reach of a program. `protocols.verify` checks in a test that a
protocol carries every kind of value, every error, and every item, that calls do not wait for each other, and that a
subscriber who leaves ends the work.

## Database

`sql` runs statements, `orm` builds them from tables with typed columns, and a driver connects them to a database. The
driver of SQLite, `sqlite`, is a part of the library, because SQLite comes with the system. Those of
[PostgreSQL](../postgresql) and of [MySQL and MariaDB](../mysql) are packages. A database is open for the time of a
function, and a statement takes its values as parameters, so that data is never read as SQL:

```
sqlite.open("library.db", () {
	sql.migrate(("books", "create table book (id integer primary key, title text not null, year integer not null)"))
	added = sql.execute("insert into book (title, year) values (?, ?)", "Emma", 1815)
	titles = sql.all(schemas.string, "select title from book where year < ?", 1900) // an 'Array[String]'
	print(show((added.id, titles)))
})
```

`sql.each` passes the rows on as they come, for a result that does not fit in memory. `sqlite.memory` is a database that
lives as long as its function, which is all that a test needs. SQLite lets one writer at a time change a database, so
the writers of a program take turns in the order in which they come, while readers go on.

`sql.migrate` runs the steps that have not run on the database yet, in one transaction, while other programs that start
at the same time wait. Each step has a name, and the database keeps a digest of its SQL, so a step that was edited after
it ran, or that is missing, is an error and not a surprise.

A transaction makes changes that happen together or not at all:

```
move = (from : Int, to : Int) <- (db : #Sql) {
	db.transaction(() {
		_ = sql.execute("update account set total = total - 1 where id = ?", from)
		sql.execute("update account set total = total + 1 where id = ?", to).changed
	})
}
```

It belongs to the task that runs it, so every statement of the function is a part of it, also in functions that it calls
and in tasks that it starts. A transaction inside another one is a part of that, and tasks that run such parts at the
same time do not disturb each other.

An instant is a value like the others, and each database receives it in the way in which it compares times.

A failure is `SqlError`: `#Busy`, `#Violation` with the kind of the constraint, `#Unreachable`, `#Mismatch` of a row
with its schema, or `#Rejected`. `sql.or_panic` stops with those and passes every other failure on, for a place such as
a handler of a server.

### Tables and queries

`orm` defines a table once, with the schemas that describe data everywhere else, and gives each column a type:

```
books = @orm.table("book", (title = schemas.string, author = schemas.int, year = schemas.int), key = "id")

_ = orm.insert(books.all, (title = "Emma", author = 1, year = 1815))
old = orm.from(books.all)
	|> orm.where(orm.lt(books.year, 1900))
	|> orm.order_by(orm.asc(books.title))
	|> orm.all // Array[(id = Int, title = String, author = Int, year = Int)]
```

A table with a `key` has the database number its rows. The number of a removed row is never given to another, so a
program can keep it, such as to recognize a repeat.

`orm.eq(books.year, "1815")` does not compile. A query is a value, built by functions, so a part of it can be kept in a
variable or made by a function, and it is used where a value or a table is:

```
wrote = orm.from(books.all) |> orm.select(orm.only(books.author))
orm.from(authors.all) |> orm.where(orm.among(authors.id, wrote))

busy = @orm.subquery(
	"busy",
	orm.from(books.all) |> orm.group_by(books.author),
	(author = books.author, books = orm.count_all(), latest = orm.max(books.year)),
)
orm.from(authors.all)
|> orm.join(busy.all, orm.same(busy.author, authors.id))
|> orm.where(orm.gt(busy.books, 5))
|> orm.select(@orm.fields((name = authors.name, latest = busy.latest)))
```

| To | Use |
|---|---|
| compare | `eq`, `ne`, `lt`, `le`, `gt`, `ge`, `like`, `among`; `same` for two columns; `exists` |
| combine conditions | `all_of`, `any_of`, `negate` |
| take more tables | `join`, `left_join`, `union`, `union_all`, `intersect`, `except`, `with_many` |
| compute | `count_all`, `count_of`, `sum`, `sum_float`, `average`, `min`, `max`, `otherwise`, with `group_by` and `having` |
| choose what to read | `select` with `only`, `pair`, `optional`, or `@orm.fields`; `distinct` |
| read | `all`, `first`, `count`, `each` |
| change | `insert`, `insert_all`, `insert_new`, `upsert`, `update`, `delete`, and those that return rows, such as `insert_returning` |
| share work between programs | `locked` |

`orm.expression` is what the functions cannot say, in SQL, with the type of its result:
`orm.expression(schemas.int, "length(?)", books.title.sql)`. A table that is joined with itself gets a second name, as in
`people.aliased("boss")`. `orm.statement` shows the SQL of a query.

`orm.create` creates a table from its definition. For a database that has data, `orm.check` stops a program whose
definitions differ from the database, and `orm.migration` writes the SQL that adds what the database lacks, columns and
the constraints that you give it, to become the next step. The step does not fail on the rows that are there: what
would, such as a column that is never NULL and has no default, is a comment that says what to do. It never guesses that
a column has a new name.

[`examples/library`](../../examples/library) is a service with a database, and [`examples/club`](../../examples/club) is a
program for four databases.

A driver is a `sql.#Driver`: how to connect, and a value that says how the database writes what differs from the others.
Sessions, transactions, migrations, and queries are written once, above it. `drivers.verify` checks one in a test, with
the statements that all of them have to answer in the same way.

## Jobs

`std/jobs` keeps work in a database until it is done, so that it happens even if the program stops. A queue has a name
and the schema of the data of its jobs:

```
mails = jobs.queue("mail", @schemas.of[(to = String, text = String)]())

sign_up = (name : String) <- (db : #Sql) {
	db.transaction(() {
		_ = orm.insert(members.all, (name = name))
		_ = jobs.add(mails, (to = name, text = "Welcome!"))
		()
	})
}

main = () {
	sqlite.open("club.db", () {
		jobs.prepare()
		// The mails are sent beside the server.
		_ = tasks.both(() { jobs.work(mails, deliver, workers = 4) }, () { server.listen(handler, 8080) })
		()
	})
}
```

`add` is a part of the transaction in which it is called, so the mail is sent only if the member is saved: no other
broker can promise that. With a `key`, no job is added while one with that key waits, is being done, or has failed, and
with a `delay`, a job is not due before then. Workers of any number of programs share a queue. `jobs.work` does the jobs until it is cancelled;
`jobs.drain` does those that are due and returns, which is what a test wants.

A job is done at least once. A worker holds it for a lease, which it renews while it works; if the worker disappears, the
job is due again when the lease is over. A handler whose effects are not to happen twice tells the attempts apart by
`#Attempt`, whose number of the job is the same each time:

```
deliver = (mail : (to = String, text = String)) <- (mailer : #Mailer, attempt : jobs.#Attempt) {
	mailer.send(mail.to, mail.text, id = "mail-" <> show(attempt.job))
}
```

A job that fails is tried again later, by a `retry` schedule that waits longer each time, and after the tenth attempt it
is kept as failed, where `jobs.failures` lists it and `jobs.retry_failed` puts it back. `again` says which failures are
worth another attempt, as in `schedules.retry`. When the workers are cancelled, a job that is being done is due again at
once, and the attempt does not count.

`jobs.every` adds a job at the times of a [cron](#modules) schedule, such as every night at 6, once however many programs
run it. Its name tells the schedules of a queue apart, and the function that it takes makes the data of the job from the
time at which it is due; times that pass while no program runs are made up for once, with the latest of them:

```
reports = jobs.queue("reports", @schemas.of[(day = String)]())

nightly = () {
	jobs.every(reports, "daily", cron.of("0 6 * * *"), (due) { (day = time.format(due, "yyyy-MM-dd")) }, zone = "Europe/Berlin")
}
```

A job that takes several steps asks for `#Steps`. `steps.run` runs a function unless it has run to its end in this job
before, `steps.keep` also keeps its result, and `steps.sleep` waits, for days if need be: the job is put back, so no
worker waits, and it goes on after a restart. A job that is tried again therefore goes on where it stopped:

```
onboard = (member : (name = String)) <- (steps : jobs.#Steps) {
	steps.run("welcome", () { send_welcome(member) })
	steps.sleep("a week", time.days(7))
	steps.run("tips", () { send_tips(member) })
}
```

The names tell the steps apart, so each step of a job has its own, and the code between the steps runs on every attempt. A
program can stop after a step and before its result is kept, so a step happens at least once; one that only changes the
database happens exactly once if it runs in a transaction, as in `db.transaction(() { steps.run("charge", pay) })`.

## Modules

The modules lie in directories by what they are, and a module that has parts, such as `sql`, has them in the
directory of its name. The names that the prelude gives need no import, wherever a module lies.

### The language and the program

The values of every program, and what runs and tests it.

| Module | Contents | Use without an import |
|---|---|---|
| [`core`](src/core.i) | `@if`, `not`, `show`, `compare`, `hash`, `to_float`, `to_int` | every name |
| [`options`](src/options.i) | values that may be absent | `Option`, `#Some`, `#None`, `options.map` |
| [`results`](src/results.i) | outcomes that succeed or fail | `Result`, `#Ok`, `#Error`, `results.collect` |
| [`failures`](src/failures.i) | `raise`, `catch`, and `or_panic` | all |
| [`syntax`](src/syntax.i) | syntax for macros and languages, and what a type consists of | `syntax.labeled`, `syntax.form_of` |
| [`languages`](src/languages.i) | the languages of regions that the compiler of the toolchain reads | `--- csharp`, `--- fsharp` |
| [`host`](src/host.i) | what runs `main`, and the calls of `@` that need services | |
| [`testing`](src/testing.i) | tests, and what they say about values | `testing.equal`, `testing.step` |

### `collections/`

Containers of values.

| Module | Contents | Use without an import |
|---|---|---|
| [`arrays`](src/collections/arrays.i) | arrays: make, transform, search, sort, group | `arrays.of`, `arrays.map` |
| [`lists`](src/collections/lists.i) | linked lists | `List`, `#Cons`, `#Nil`, `lists.fold` |
| [`maps`](src/collections/maps.i) | immutable ordered maps | `#Map`, `maps.insert` |
| [`sets`](src/collections/sets.i) | immutable ordered sets | `#Set`, `sets.union` |

### `data/`

Values and their formats.

| Module | Contents | Use without an import |
|---|---|---|
| [`strings`](src/data/strings.i) | text and number parsing | `strings.split` |
| [`bytes`](src/data/bytes.i) | immutable sequences of bytes | `Bytes`, `bytes.slice` |
| [`decimals`](src/data/decimals.i) | exact decimal numbers, for money | `decimals.of`, `decimals.add` |
| [`math`](src/data/math.i) | numbers and bits | `math.sqrt` |
| [`json`](src/data/json.i) | JSON as ordinary values of i | `Json`, `json.parse` |
| [`schemas`](src/data/schemas.i) | data described once: decoding, validation, encoding, JSON Schema | `#Schema`, `@schemas.of` |
| [`protobuf`](src/data/protobuf.i) | data as messages of Protocol Buffers, and `.proto` files | `protobuf.message`, `protobuf.encode` |
| [`samples`](src/data/samples.i) | values that a schema accepts, for examples and tests | `samples.of` |
| [`regex`](src/data/regex.i) | regular expressions | `regex.find` |
| [`encoding`](src/data/encoding.i) | Base64, hexadecimal, percent-encoding, HTML, UTF-8, gzip | `encoding.to_base64` |
| [`hashes`](src/data/hashes.i) | digests, with and without a key, and hashes of passwords | `hashes.sha256`, `hashes.hash_password` |
| [`html`](src/data/html.i) | HTML in a region, as a `String` | `--- html page` |

### `system/`

The services of the world around the program.

| Module | Contents | Use without an import |
|---|---|---|
| [`console`](src/system/console.i) | standard input, output, and error | `print`, `#Console` |
| [`files`](src/system/files.i) | files of text and bytes, directories, and their changes | `#Files`, `files.memory` |
| [`paths`](src/system/paths.i) | paths of files, as text | `paths.join` |
| [`process`](src/system/process.i) | arguments, environment variables, exit status | `#Process`, `process.fixed` |
| [`commands`](src/system/commands.i) | other programs of the computer | `commands.output`, `#Commands`, `commands.fixed` |
| [`clock`](src/system/clock.i) | the time, and waiting | `#Clock`, `clock.elapsed` |
| [`time`](src/system/time.i) | instants, durations, the calendar, and time zones | `time.parse`, `time.schema` |
| [`cron`](src/system/cron.i) | times that repeat, as the expressions of cron, also run in the program | `cron.of`, `cron.run` |
| [`random`](src/system/random.i) | random numbers, also for secrets | `#Random`, `random.int`, `random.bytes` |
| [`log`](src/system/log.i) | messages about what a program does, with fields | `#Log`, `log.prefixed`, `log.annotated`, `log.to` |
| [`telemetry`](src/system/telemetry.i) | spans and measurements | `#Telemetry`, `telemetry.capture` |
| [`config`](src/system/config.i) | settings from environment variables, described by schemas | `config.load` |

### `concurrency/`

Tasks, and what they share.

| Module | Contents | Use without an import |
|---|---|---|
| [`scopes`](src/concurrency/scopes.i) | how long resources and tasks live | `ensure`, `#Scope`, `scopes.run`, `scopes.acquire` |
| [`tasks`](src/concurrency/tasks.i) | functions that run at the same time, with cancellation | `tasks.map` |
| [`queues`](src/concurrency/queues.i) | bounded queues between tasks, and a choice between several | `queues.bounded`, `queues.select` |
| [`topics`](src/concurrency/topics.i) | values that reach everyone who is subscribed | `topics.unbounded`, `topics.each` |
| [`pools`](src/concurrency/pools.i) | things that are costly to make, such as connections, shared by tasks | `pools.run` |
| [`caches`](src/concurrency/caches.i) | values that are computed once and kept for a time and up to a number | `caches.run` |
| [`states`](src/concurrency/states.i) | mutable state as a service | `#State`, `states.run` |
| [`schedules`](src/concurrency/schedules.i) | when to try or to do something again | `schedules.retry` |
| [`coroutines`](src/concurrency/coroutines.i) | pausing functions, generators | `start`, `Step`, `#Done`, `#Wait` |

### HTTP

`std/http` has requests and responses; its parts are in `http/`.

| Module | Contents | Use without an import |
|---|---|---|
| [`http`](src/http.i) | requests, responses, and the client | `http.get`, `#Request`, `#Http` |
| [`server`](src/http/server.i) | an HTTP server | `server.listen` |
| [`sessions`](src/http/sessions.i) | what a server remembers of a browser, kept in memory or a database | `sessions.handler`, `sessions.memory` |

### Procedures

`std/rpc` describes a procedure; the protocols that call it are in `rpc/`.

| Module | Contents | Use without an import |
|---|---|---|
| [`rpc`](src/rpc.i) | procedures described once, for every protocol | `rpc.query`, `rpc.handle`, `rpc.call` |
| [`api`](src/rpc/api.i) | procedures over HTTP: server, client, OpenAPI | `api.get`, `api.handler`, `api.client` |
| [`json_rpc`](src/rpc/json_rpc.i) | procedures as JSON-RPC: HTTP, WebSockets, standard input and output | `json_rpc.handler`, `json_rpc.stdio` |
| [`graphql`](src/rpc/graphql.i) | procedures as GraphQL: types, links, HTTP, events, and WebSockets | `graphql.handler`, `graphql.link`, `graphql.client` |
| [`grpc`](src/rpc/grpc.i) | procedures as gRPC: a service, its `.proto` file, reflection, and the client | `grpc.service`, `grpc.handler`, `grpc.client` |
| [`cli`](src/rpc/cli.i) | procedures as the command line of a program, with help and completions | `cli.run`, `cli.commands` |
| [`mcp`](src/rpc/mcp.i) | procedures as tools, resources, and prompts for language models | `mcp.server`, `mcp.stdio`, `mcp.ask` |
| [`mcp/client`](src/rpc/mcp/client.i) | the other side of the Model Context Protocol | `client.connect`, `client.tools` |
| [`protocols`](src/rpc/protocols.i) | what a protocol has to do, as steps of a test | `protocols.verify` |

### Databases

`std/sql` runs statements; what builds on it is in `sql/`.

| Module | Contents | Use without an import |
|---|---|---|
| [`sql`](src/sql.i) | databases: statements, rows, transactions, migrations, and what a driver provides | `sql.all`, `#Sql`, `SqlError` |
| [`orm`](src/sql/orm.i) | tables with typed columns, and queries over them | `@orm.table`, `orm.from` |
| [`sqlite`](src/sql/sqlite.i) | the driver of SQLite | `sqlite.open`, `sqlite.memory` |
| [`drivers`](src/sql/drivers.i) | what the driver of a database has to do, as steps of a test | `drivers.verify` |

### Work that outlives a program

What a database keeps until it is done.

| Module | Contents | Use without an import |
|---|---|---|
| [`jobs`](src/jobs.i) | work that a database keeps until it is done | `jobs.queue`, `jobs.add`, `jobs.work` |

[`prelude.i`](src/prelude.i) is the list of what every module imports without writing it. A module that defines or
imports a name hides the one of the library (Section 3.14 of the [specification](../../SPEC.md)).

## Testing

A function that a module exports whose name ends with `_test` is a test, and
[`i test`](../../src/I.Cli/README.md#tests) runs it. A test that returns has passed. A failure that it raises, such as
that of an assertion, or a panic ends it, and the others go on.

```
overdue_books = () {
	stocked(() {
		_ = lending.lend(1, 1, 14)
		testing.each(arrays.of((day = 14, overdue = 0), (day = 15, overdue = 1)), (row) {
			time.sleep(time.between(time.now(), time.add(start, time.days(row.day))))
			testing.equal(arrays.length(lending.overdue()), row.overdue)
		})
	})
}
```

There are no hooks that run before or after tests, and no groups to declare. A function such as `stocked` makes what a
test needs, calls the rest of the test, and releases it.

| Function | Meaning |
|---|---|
| `equal(actual, expected)`, `not_equal` | compares by `==` |
| `check(condition, message)`, `fail(message)` | states a condition, or fails |
| `raises(body)` | the failure that `body` raises, as a value to compare |
| `panics(body)` | the message with which `body` panics, for a mistake that has to be noticed |
| `step(name, body)` | a part with a name of its own; if it fails, the test has failed, and the next part still runs |
| `each(rows, body)` | a step for each row of a table |
| `property(schema, body)` | tries `body` with 100 values that the schema accepts, and reports the simplest that fails |
| `snapshot(text, name)` | compares a text with the file of this name in the directory `snapshots` of the project |
| `benchmark(name, body)` | a step that `i test --bench` measures, and that other runs call once |
| `skip(message)` | ends a test that cannot run here |
| `real(body)` | runs a part with the services of the real world |

A table has the cases that somebody thought of. `property` tries those that nobody did: it makes values that a
[schema](src/data/schemas.i) accepts, among them the greatest integer, an empty text, and an emoji, and looks for one that
fails. This property says that text is the same after it is split and joined:

```
nothing_is_lost = () {
	testing.property(schemas.string, (text) {
		testing.equal(strings.join(strings.words(text), " "), text)
	})
}
```

It is wrong, and the test shows the simplest text for which it is:

```console
failed shop/words_test/nothing_is_lost (0.031s)
    Expected " ", but got "".
    at src/words_test.i(14,16)
    at src/words_test.i(13,17)
    It wrote:
        With " "
```

The schema can be one that the program has already, and no generator has to be written: [`samples`](src/data/samples.i)
follows its shape, its bounds, and its patterns. Every value comes from a sequence of random choices, and a failure is
made simpler by leaving choices out and making them less, as in [Hypothesis](https://hypothesis.works), so what comes
out is a value that the schema accepts as well. The values are the same in every run; `i test --seed 7` tries others.

A test that has passed runs again only when its code has changed, or a file of the project or an environment variable
that it has read with `real`: `i test` [keeps the result](../../src/I.Cli/README.md#results-that-are-kept).

`i test --coverage` lists the statements that [no test has reached](../../src/I.Cli/README.md#coverage).

A document or generated code is easier to review than to write. `snapshot` compares such a text with a file of the
project and shows the lines that differ. `i test --update` writes the files, so a change of the text becomes a change
that the version control shows.

A benchmark is a step of a test, so what it needs is made before it, and it cannot stop working unnoticed: every run of
the tests calls it once. `i test --bench` measures it. These are some of the [benchmarks](src/benchmarks_test.i) of this
package, on an M5 Pro:

```console
$ i test --bench --filter maps_of_numbers
std/benchmarks_test/maps_of_numbers/from_array 1,000: 993 µs (991 µs to 1.00 ms), 2149056 bytes
std/benchmarks_test/maps_of_numbers/get of 1,000: 290 ns (289 ns to 294 ns), 496 bytes
std/benchmarks_test/maps_of_numbers/insert into 1,000: 1.30 µs (1.29 µs to 1.48 µs), 2632 bytes
4 passed (5.286s)
```

The first number is the median of ten rounds of about 0.1 s each, after .NET has had time to optimize the code. The
least and the most follow, and then what one call allocates. If the least and the most are far apart, something else
used the computer, and the median says little.

Each test has a world of its own: a virtual clock that starts with the year 2000 and passes only while all tasks of the
test wait, so that waiting for a day takes no time; random numbers that are the same in every run; files in memory, of
which there are none; and a console and a log that are shown if the test fails. A test that needs anything else, such as
a database, provides it, and one that does not is an error of the compiler. If all tasks of a test wait for each other,
it fails at once and says so.

## Conventions

- **The subject comes first and the function last**, so that `|>` reads in order:
  `xs |> arrays.filter((x) { x > 0 }) |> arrays.map((x) { x * x })`.
- **The same word means the same thing** in every module: `map`, `filter`, `fold`, `find`, `contains`, `from_array`,
  `to_array`, `is_empty`.
- **A module is the plural of its type**, so it does not take the name that a variable wants: `maps`, not `map`. A
  module of a service is named after what it reaches: `console`, `clock`, `log`.
- **Reaching the world is a need.** [`host`](src/host.i) gives `main` the services of the real world, and `#Network`
  is the permission that `http.live` and `server` need. The module of a service has its type, functions that do more
  than one operation, `live`, which makes the service of the real world from `#Foreign`, and one for tests, which needs
  nothing.
- **A failure has a type**, a union of nominal types, so that a caller can handle each case: `files.FileError` is
  `#NotFound | #Denied | #IoFailed`.
- **Absence is an `Option`**, a failure that a program can handle is a `#Fail` service, and a mistake of the program
  stops it. `arrays.get` returns an `Option`; `arrays.at` stops the program.
- **A function that only matches its argument is its branches**, without a parameter and a match around them:
  `not = (#True()) { #False() } & (#False()) { #True() }`.
- **Every public function has a comment** that says what it does.

## Writing a module

A module reaches .NET through a region at its top, before the i definitions that use it. The modules of `std` have no prelude, so
they import the language:

```
(
	(csharp) = std/languages,
)

(length, is_empty)

--- csharp pure
using System.Collections.Immutable;

public static long Length<A>(ImmutableArray<A> items) => items.Length;

--- i
is_empty = [A](items : Array[A]) -> Bool { length(items) == 0 }
```

An `ImmutableArray<A>` is the array of i itself, so `length` takes as long for a million elements as for one. A region that
wants an array to change takes an `A[]`, which is a copy of its own. A function that makes an array returns it without a copy
with `ImmutableCollectionsMarshal.AsImmutableArray`, and must not change it afterwards.

The word `pure` promises that the type of each function says all that it does. Without it, the functions need `#Foreign`,
the permission that `live` of a service takes. A function of a pure region that does reach something says so itself, with
a parameter such as `[Need] Network network` or `[Need] Foreign foreign`.

A region is compiled once and then cached (see [`I.Languages`](../../src/I.Languages/README.md)). A region that does not
call i functions, as here, costs nothing to type-check.

A region sees the types that are defined above it or imported, so a function that can find nothing returns an `Option`, one
that can fail a `Result`, and one with several results a tuple:

```
(
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(index_of)

--- csharp pure
using System;

public static Option<long> IndexOf(string text, string part)
{
    var index = text.IndexOf(part, StringComparison.Ordinal);
    return index < 0 ? new None() : new Some<long>(index);
}
```

`results.or_raise` turns a `Result` into a failure of the service `#Fail`. A function that waits returns a `ValueTask`, and
so do the delegates that it receives; a delegate in a field of a struct cannot, and holds a thread while it waits. So a region
gets such functions as parameters, or in a tuple or a union of its own, as the bodies of `std/http` do.
