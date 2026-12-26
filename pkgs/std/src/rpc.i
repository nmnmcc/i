// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Procedures that a program offers to others, described once, whatever protocol carries the calls. A procedure is data:
// its name, and the schemas of what it takes, what it answers, and what can go wrong.
//
//     book = @schema.of(#Book(id = schema.int, title = schema.string))
//     missing = rpc.errors(@schema.of(#NoSuchBook(id = schema.int)), status = 404)
//
//     find_book = rpc.query("find_book", @schema.of((id = schema.int)), book, missing)
//     add_book = rpc.mutation("add_book", @schema.of((title = schema.string)), book)
//     new_books = rpc.subscription("new_books", schema.nothing, book)
//
// The side that answers makes a list of handlers, which it gives to a protocol, such as 'api.router':
//
//     handlers = arrays.of(
//         rpc.handle(find_book, (given) { load(given.id) }),
//         rpc.handle(add_book, (given) { save(given.title) }),
//         rpc.publish(new_books, (_, send) { queues.each(added, send) }),
//     )
//
// The side that calls needs the service '#Remote', which a protocol provides as well, such as 'api.client'. In a test,
// 'local' provides it without a protocol. What the handler raises is what the call raises:
//
//     rpc.call(find_book, (id = 7))                             // a '#Book', or '#NoSuchBook' is raised
//     rpc.subscribe(new_books, (), (book) { print(book.title) })
//
// Who calls, and what else a request says, is not a part of a procedure. A handler that has to know it needs a service,
// which the program provides around the handler of the protocol.

(
	std/arrays,
	(bound, if, show) = std/core,
	(catch, raise) = std/failures,
	(Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	data = std/schema,
	(cell) = std/states,
)

(
	#Procedure(..),
	Kind,
	query,
	mutation,
	subscription,
	#Errors(..),
	errors,
	no_errors,
	#About(..),
	#Handler(..),
	#Failed(..),
	handle,
	publish,
	by_name,
	#Remote(..),
	RpcError,
	#Unreachable(..),
	#Unexpected(..),
	call,
	subscribe,
	local,
)

// ---- Descriptions ----

// A query changes nothing, so that asking twice is as good as asking once. A mutation can change something. A
// subscription answers with items as they come, until it ends.
Kind = "query" | "mutation" | "subscription"

// What every procedure has, whatever the types of its data: what a protocol and a document need. 'errors' has the shape
// of the errors with each status.
#About = (
	name    = String,
	kind    = Kind,
	summary = String,
	input   = data.Shape,
	output  = data.Shape,
	errors  = Array[(Int, data.Shape)],
)

// What can go wrong: how errors are written, and the status of each by the name of its case. A case that is not listed
// has 'status'. The numbers are those of HTTP, and every protocol has its own way to send them.
#Errors = [E](schema = Option[data.#Schema[E]], statuses = Array[(String, Int)], status = Int)

// A procedure that takes an 'I' and answers with an 'O', or with an error 'E'. 'K' is its kind.
#Procedure = [I, O, E, K](
	kind   = K,
	about  = #About,
	input  = data.#Schema[I],
	output = data.#Schema[O],
	errors = #Errors[E],
)

// The errors that a schema describes, with the status of each case by its name. Unless you say otherwise, a status is
// 422: the request was understood, and refused. An error of a nominal type is always written as a case, with the member
// '$type', so that a procedure can get further errors without changing how this one is written.
errors = [E](
	described : data.#Schema[E],
	statuses  : Array[(String, Int)] = arrays.of(),
	status    : Int = 422,
) -> #Errors[E] {
	#Errors(schema = #Some(data.as_case(described)), statuses = statuses, status = status)
}

// No errors, which is what a procedure has unless it names some.
no_errors = [E]() -> #Errors[E] { #Errors[E](schema = #None(), statuses = arrays.of(), status = 422) }

query = [I, O, E](
	name    : String,
	input   : data.#Schema[I],
	output  : data.#Schema[O],
	errors  : #Errors[E] = no_errors[E](),
	summary : String = "",
) -> #Procedure[I, O, E, "query"] {
	#Procedure(
		kind   = "query",
		about  = about("query", name, input, output, errors, summary),
		input  = input,
		output = output,
		errors = errors,
	)
}

mutation = [I, O, E](
	name    : String,
	input   : data.#Schema[I],
	output  : data.#Schema[O],
	errors  : #Errors[E] = no_errors[E](),
	summary : String = "",
) -> #Procedure[I, O, E, "mutation"] {
	#Procedure(
		kind   = "mutation",
		about  = about("mutation", name, input, output, errors, summary),
		input  = input,
		output = output,
		errors = errors,
	)
}

// 'output' is the schema of one item.
subscription = [I, O, E](
	name    : String,
	input   : data.#Schema[I],
	output  : data.#Schema[O],
	errors  : #Errors[E] = no_errors[E](),
	summary : String = "",
) -> #Procedure[I, O, E, "subscription"] {
	#Procedure(
		kind   = "subscription",
		about  = about("subscription", name, input, output, errors, summary),
		input  = input,
		output = output,
		errors = errors,
	)
}

about = [I, O, E](
	kind    : Kind,
	name    : String,
	input   : data.#Schema[I],
	output  : data.#Schema[O],
	errors  : #Errors[E],
	summary : String,
) -> #About {
	#About(
		name    = name,
		kind    = kind,
		summary = summary,
		input   = input.shape,
		output  = output.shape,
		errors  = by_status(errors),
	)
}

// The shape of the errors with each status, in the order of the statuses.
by_status = [E](errors : #Errors[E]) -> Array[(Int, data.Shape)] {
	errors.schema
	|> (#None()) { arrays.of() }
	 & (#Some(described)) {
		data.plain(described.shape)
		|> (data.#Union(cases)) {
			status = (entry : (String, data.Shape)) -> Int { status_of(errors, entry.0) }
			codes = arrays.distinct(arrays.sort(arrays.map(cases, status)))
			// Errors that share a status keep what else their schema says of them, such as their name.
			@if(
				arrays.length(codes) == 1,
				arrays.of((arrays.at(codes, 0), described.shape)),
				arrays.map(codes, (code : Int) -> (Int, data.Shape) {
					(code, data.#Union(arrays.filter(cases, (entry : (String, data.Shape)) -> Bool { status(entry) == code })))
				}),
			)
		}
		 & (_) { arrays.of((status_of(errors, data.shape_name(described.shape)), described.shape)) }
	 }
}

status_of = [E](errors : #Errors[E], name : String) -> Int {
	arrays.find(errors.statuses, (pair : (String, Int)) -> Bool { pair.0 == name })
	|> (#Some(pair)) { pair.1 }
	 & (#None()) { errors.status }
}

// The name of the case that was written: its '$type' member, its name, or the name of the data.
case_name = (written : Json, shape : data.Shape) -> String {
	written
	|> (name : String) { name }
	 & (fields : #Map[String, Json]) {
		maps.get(fields, "$type") |> (#Some(name : String)) { name } & (_) { data.shape_name(shape) }
	 }
	 & (_) { data.shape_name(shape) }
}

// ---- The side that answers ----

// An error of a procedure as a protocol sends it: how it is written, its status, and a text for a person.
#Failed = (error = Json, status = Int, message = String)

// What answers a procedure, for a protocol. 'accept' reads the input, and raises what is wrong with it. The function
// that it returns does the work, with the services 'N', and passes every answer to its argument: a query and a mutation
// have exactly one, and a subscription any number.
#Handler = [N](
	about  = #About,
	accept = (Json) <- (#Fail[data.#Invalid]) -> { ((Json) -> ()) <- (..N, #Fail[#Failed]) -> () },
)

// Answers a query or a mutation with what 'serve' returns or raises.
handle = [I, O, E, N](
	procedure : #Procedure[I, O, E, "query" | "mutation"],
	serve     : (I) <- (..N, #Fail[E]) -> O,
) -> #Handler[(..N)] {
	#Handler(
		about = procedure.about,
		accept = (given : Json) {
			input = data.decode(procedure.input, given)
			(answer : (Json) -> ()) {
				output = failing(procedure.errors, () { serve(input) })
				answer(data.encode(procedure.output, output))
			}
		},
	)
}

// Answers a subscription with each item that 'serve' passes to its second argument, until it returns or raises. A
// subscriber that leaves cancels it.
publish = [I, O, E, N](
	procedure : #Procedure[I, O, E, "subscription"],
	serve     : (I, (O) -> ()) <- (..N, #Fail[E]) -> (),
) -> #Handler[(..N)] {
	#Handler(
		about = procedure.about,
		accept = (given : Json) {
			input = data.decode(procedure.input, given)
			(answer : (Json) -> ()) {
				failing(procedure.errors, () { serve(input, (item : O) { answer(data.encode(procedure.output, item)) }) })
			}
		},
	)
}

// The result of 'body', whose errors are raised as they are sent.
failing = [A, E, N](errors : #Errors[E], body : () <- (..N, #Fail[E]) -> A) <- (fail : #Fail[#Failed]) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(error)) {
		errors.schema
		|> (#None()) { panic("rpc: a procedure without errors raised " <> show(error) <> ".") }
		 & (#Some(described)) {
			written = data.encode(described, error)
			status = status_of(errors, case_name(written, described.shape))
			fail.raise(#Failed(error = written, status = status, message = show(error)))
		 }
	 }
}

// The handlers by the names of their procedures. Two with one name stop the program.
by_name = [N](handlers : Array[#Handler[(..N)]]) -> #Map[String, #Handler[(..N)]] {
	arrays.fold(handlers, maps.empty(), (found : #Map[String, #Handler[(..N)]], handler : #Handler[(..N)]) {
		name = handler.about.name
		@if(
			maps.contains_key(found, name),
			panic("rpc: there are two handlers for '" <> name <> "'."),
			maps.insert(found, name, handler),
		)
	})
}

// ---- The side that calls ----

// No answer came, such as when the network failed.
#Unreachable = (message = String)

// An answer that the description of the procedure does not have, such as that of a server that is overloaded, that does
// not know the procedure, or that wants to know who calls. 'status' is what the protocol says: that of HTTP, or the code
// of JSON-RPC.
#Unexpected = (status = Int, message = String)

// What can go wrong with any call. '#Invalid' says what is wrong with the input, where the server has another
// description of the procedure than the client.
RpcError = #Unreachable | #Unexpected | data.#Invalid

// What sends calls to where the handlers are. 'ask' passes every answer to its last argument, and returns after the last
// one.
#Remote = (ask = (#About, Json, (Json) -> ()) <- (#Fail[#Failed | RpcError]) -> ())

// Calls a query or a mutation. An error of the procedure is raised as its handler raised it.
call = [I, O, E](procedure : #Procedure[I, O, E, "query" | "mutation"], input : I) -> O {
	cell(#None(), (read : () -> Option[O], write : (Option[O]) -> (), _ : ((Option[O]) -> Option[O]) -> Option[O]) {
		ask(procedure, input, (output : O) { write(#Some(output)) })
		read()
		|> (#Some(output)) { output }
		 & (#None()) { raise(#Unexpected(status = 200, message = "The answer is empty.")) }
	})
}

// Calls 'consume' with each item of a subscription, and returns when it ends. A failure that 'consume' raises, or the
// cancellation of the task, ends it earlier.
subscribe = [I, O, E, N](
	procedure : #Procedure[I, O, E, "subscription"],
	input     : I,
	consume   : (O) <- (..N) -> (),
) -> () {
	ask(procedure, input, consume)
}

ask = [I, O, E, N](
	procedure : #Procedure[I, O, E, Kind],
	input     : I,
	consume   : (O) <- (..N) -> (),
) <- (remote : #Remote, fail : #Fail[E | RpcError]) -> () {
	take = bound((item : Json) {
		data.validate(procedure.output, item)
		|> (#Ok(output)) { consume(output) }
		 & (#Error(issues)) { fail.raise(#Unexpected(status = 200, message = data.report(issues))) }
	})
	catch(() { remote.ask(procedure.about, data.encode(procedure.input, input), take) })
	|> (#Ok(_)) { () }
	 & (#Error(failed : #Failed)) { fail.raise(understood(procedure.errors, failed)) }
	 & (#Error(other : RpcError)) { fail.raise(other) }
}

// The error that a protocol received. The status decides as well, because an error without members can be read from any
// object.
understood = [E](errors : #Errors[E], failed : #Failed) -> E | #Unexpected {
	unexpected = #Unexpected(status = failed.status, message = failed.message)
	errors.schema
	|> (#None()) { unexpected }
	 & (#Some(described)) {
		data.validate(described, failed.error)
		|> (#Ok(error)) {
			name = case_name(data.encode(described, error), described.shape)
			@if(status_of(errors, name) == failed.status, error, unexpected)
		}
		 & (#Error(_)) { unexpected }
	 }
}

// What calls these handlers in the same program, such as in a test. The data becomes JSON on the way, as with a protocol.
local = [N](handlers : Array[#Handler[(..N)]]) -> #Remote {
	known = by_name(handlers)
	// The services of the handlers come from here, and their failures go to the caller.
	run = bound((work : () <- (..N, #Fail[#Failed]) -> ()) -> Result[(), #Failed] { catch(work) })
	#Remote(ask = (about : #About, input : Json, take : (Json) -> ()) {
		maps.get(known, about.name)
		|> (#None()) { raise(#Unexpected(status = 404, message = "Nothing handles '" <> about.name <> "'.")) }
		 & (#Some(handler)) {
			accepted = handler.accept(input)
			run(() { accepted(take) }) |> (#Ok(_)) { () } & (#Error(failed)) { raise(failed) }
		 }
	})
}
