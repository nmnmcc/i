// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Procedures that a program offers to others, described once, whatever protocol carries the calls. A procedure is data:
// its name, and the schemas of what it takes, what it answers, and what can go wrong.
//
//     book = @schemas.of(#Book(id = schemas.int, title = schemas.string))
//     missing = rpc.errors(@schemas.of(#NoSuchBook(id = schemas.int)), status = 404)
//
//     find_book = rpc.query("find_book", @schemas.of((id = schemas.int)), book, missing)
//     add_book = rpc.mutation("add_book", @schemas.of((title = schemas.string)), book)
//     new_books = rpc.subscription("new_books", schemas.nothing, book)
//
// The side that answers makes a list of handlers, which it gives to a protocol, such as 'api.handler':
//
//     handlers = arrays.of(
//         rpc.handle(find_book, (input) { load(input.id) }),
//         rpc.handle(add_book, (input) { save(input.title) }),
//         rpc.publish(new_books, (_, send) { queues.each(added, send) }),
//     )
//
// The side that calls needs the service '#Remote', which a protocol provides as well, such as 'api.client'. In a test,
// 'local' provides it without a protocol. What the handler raises is what the call raises:
//
//     rpc.call(find_book, (id = 7))                             // a '#Book', or '#NoSuchBook' is raised
//     rpc.subscribe(new_books, (), (book) { print(book.title) })
//
// A procedure can say that it needs an authenticated caller. What answers it then has to authenticate the caller first,
// from what the request says besides its input, which every protocol gives to the handlers as the service '#Caller':
//
//     add_book = rpc.mutation("add_book", title, book, refused, authenticated = #True())
//
//     member = () <- (_ : #Caller, _ : #Fail[#Unauthorized]) -> #Member { find(rpc.token()) }
//     rpc.handle_authenticated(add_book, member, (input, caller) { save(input.title, caller) })

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(bound, if, show) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
)

(
	Kind,
	#About(..),
	#Errors(..),
	#Procedure(..),
	#Failed(..),
	#Handler(..),
	#Caller(..),
	#Unreachable(..),
	#Unexpected(..),
	RpcError,
	#Remote(..),
	errors,
	no_errors,
	query,
	mutation,
	subscription,
	handle,
	handle_authenticated,
	publish,
	publish_authenticated,
	by_name,
	header,
	token,
	call,
	subscribe,
	local,
)

// ---- Descriptions ----

// Kind says what a procedure does. A query changes nothing, so that asking twice is as good as asking once. A mutation
// can change something. A subscription answers with items as they come, until it ends.
Kind = "query" | "mutation" | "subscription"

// An #About is what every procedure has, whatever the types of its data: what a protocol and a document need. 'errors'
// has the shape of the errors with each status.
#About = (
	name          = String,
	kind          = Kind,
	summary       = String,
	input         = schemas.Shape,
	output        = schemas.Shape,
	errors        = Array[(Int, schemas.Shape)],
	authenticated = Bool,
)

// #Errors is what can go wrong: how errors are written, and the status of each by the name of its case. A case that is
// not listed has 'status'. The numbers are those of HTTP, and every protocol has its own way to send them.
#Errors = [E](schema = Option[schemas.#Schema[E]], statuses = Array[(String, Int)], status = Int)

// A #Procedure takes an 'I' and answers with an 'O', or with an error 'E'. 'K' is its kind.
#Procedure = [I, O, E, K](
	kind   = K,
	about  = #About,
	input  = schemas.#Schema[I],
	output = schemas.#Schema[O],
	errors = #Errors[E],
)

// errors returns the errors that 'described' describes, with the status of each case by its name. Unless you say
// otherwise, a status is 422: the request was understood, and refused. An error of a nominal type is always written as
// a case, with the member '$type', so that a procedure can get further errors without changing how this one is written.
errors = [E](
	described : schemas.#Schema[E],
	statuses  : Array[(String, Int)] = arrays.of(),
	status    : Int = 422,
) -> #Errors[E] {
	#Errors(schema = #Some(schemas.as_case(described)), statuses = statuses, status = status)
}

// no_errors returns no errors, which is what a procedure has unless it names some.
no_errors = [E]() -> #Errors[E] { #Errors[E](schema = #None(), statuses = arrays.of(), status = 422) }

// query returns the description of a procedure that changes nothing, which every protocol knows by 'name'. 'summary' is
// a text for documents. The handler of an 'authenticated' procedure finds out who calls.
query = [I, O, E](
	name          : String,
	input         : schemas.#Schema[I],
	output        : schemas.#Schema[O],
	errors        : #Errors[E] = no_errors[E](),
	summary       : String = "",
	authenticated : Bool = #False(),
) -> #Procedure[I, O, E, "query"] {
	#Procedure(
		kind   = "query",
		about  = about("query", name, input, output, errors, summary, authenticated),
		input  = input,
		output = output,
		errors = errors,
	)
}

// mutation returns the description of a procedure that can change something. Its parameters are those of 'query'.
mutation = [I, O, E](
	name          : String,
	input         : schemas.#Schema[I],
	output        : schemas.#Schema[O],
	errors        : #Errors[E] = no_errors[E](),
	summary       : String = "",
	authenticated : Bool = #False(),
) -> #Procedure[I, O, E, "mutation"] {
	#Procedure(
		kind   = "mutation",
		about  = about("mutation", name, input, output, errors, summary, authenticated),
		input  = input,
		output = output,
		errors = errors,
	)
}

// subscription returns the description of a procedure that answers with items as they come, until it ends. 'output' is
// the schema of one item, and the other parameters are those of 'query'.
subscription = [I, O, E](
	name          : String,
	input         : schemas.#Schema[I],
	output        : schemas.#Schema[O],
	errors        : #Errors[E] = no_errors[E](),
	summary       : String = "",
	authenticated : Bool = #False(),
) -> #Procedure[I, O, E, "subscription"] {
	#Procedure(
		kind   = "subscription",
		about  = about("subscription", name, input, output, errors, summary, authenticated),
		input  = input,
		output = output,
		errors = errors,
	)
}

about = [I, O, E](
	kind          : Kind,
	name          : String,
	input         : schemas.#Schema[I],
	output        : schemas.#Schema[O],
	errors        : #Errors[E],
	summary       : String,
	authenticated : Bool,
) -> #About {
	#About(
		name          = name,
		kind          = kind,
		summary       = summary,
		input         = input.shape,
		output        = output.shape,
		errors        = by_status(errors),
		authenticated = authenticated,
	)
}

// by_status returns the shape of the errors with each status, in the order of the statuses.
by_status = [E](errors : #Errors[E]) -> Array[(Int, schemas.Shape)] {
	errors.schema
	|> (#None()) { arrays.of() }
	 & (#Some(described)) {
		schemas.plain(described.shape)
		|> (schemas.#Union(cases)) {
			status = (entry : (String, schemas.Shape)) -> Int { status_of(errors, #Some(entry.0)) }
			codes = arrays.distinct(arrays.sort(arrays.map(cases, status)))
			// Errors that share a status keep what else their schema says of them, such as their name.
			@if(
				arrays.length(codes) == 1,
				arrays.of((arrays.at(codes, 0), described.shape)),
				arrays.map(codes, (code : Int) -> (Int, schemas.Shape) {
					(code, schemas.#Union(arrays.filter(cases, (entry : (String, schemas.Shape)) -> Bool { status(entry) == code })))
				}),
			)
		}
		 & (_) { arrays.of((status_of(errors, schemas.shape_name(described.shape)), described.shape)) }
	 }
}

// status_of returns the status of the case with the name. Without one, it is that of the errors.
status_of = [E](errors : #Errors[E], name : Option[String]) -> Int {
	arrays.find(errors.statuses, ((error_case, _)) { #Some(error_case) == name })
	|> (#Some((_, status))) { status }
	 & (#None()) { errors.status }
}

// case_name returns the name of the case that was written: its '$type' member, its name, or the name of the data.
case_name = (written : Json, shape : schemas.Shape) -> Option[String] {
	written
	|> (name : String) { #Some(name) }
	 & (fields : #Map[String, Json]) {
		maps.get(fields, "$type") |> (#Some(name : String)) { #Some(name) } & (_) { schemas.shape_name(shape) }
	 }
	 & (_) { schemas.shape_name(shape) }
}

// ---- The side that answers ----

// A #Failed is an error of a procedure as a protocol sends it: how it is written, its status, and a text for a person.
#Failed = (error = Json, status = Int, message = String)

// A #Handler answers a procedure, for a protocol. 'accept' reads the input, and raises what is wrong with it. The
// function that it returns does the work, with the services 'N', and passes every answer to its argument: a query and a
// mutation have exactly one, and a subscription any number.
#Handler = [N](
	about  = #About,
	accept = (Json) <- (#Fail[schemas.#Invalid]) -> { ((Json) -> ()) <- (..N, #Fail[#Failed]) -> () },
)

// handle returns what answers a query or a mutation with what 'serve' returns or raises. It panics for a procedure that
// is 'authenticated', which 'handle_authenticated' answers.
handle = [I, O, E, N](
	procedure : #Procedure[I, O, E, "query" | "mutation"],
	serve     : (I) <- (..N, #Fail[E]) -> O,
) -> #Handler[(..N)] {
	expect_authenticated(procedure.about, authenticates = #False(), way = "handle")
	answering(procedure, serve)
}

// handle_authenticated returns what answers a query or a mutation that is 'authenticated'. 'authenticate' finds out who
// calls, usually from the service '#Caller', and raises an error of the procedure where it may not; 'serve' then
// receives its result with the input. It panics for a procedure that is not 'authenticated'.
handle_authenticated = [I, O, E, A, N](
	procedure    : #Procedure[I, O, E, "query" | "mutation"],
	authenticate : () <- (..N, #Fail[E]) -> A,
	serve        : (I, A) <- (..N, #Fail[E]) -> O,
) -> #Handler[(..N)] {
	expect_authenticated(procedure.about, authenticates = #True(), way = "handle")
	answering(procedure, (input : I) -> O {
		caller = authenticate()
		serve(input, caller)
	})
}

// publish returns what answers a subscription with each item that 'serve' passes to its second argument, until it
// returns or raises. A subscriber that leaves cancels it. It panics for a procedure that is 'authenticated', which
// 'publish_authenticated' answers.
publish = [I, O, E, N](
	procedure : #Procedure[I, O, E, "subscription"],
	serve     : (I, (O) -> ()) <- (..N, #Fail[E]) -> (),
) -> #Handler[(..N)] {
	expect_authenticated(procedure.about, authenticates = #False(), way = "publish")
	publishing(procedure, serve)
}

// publish_authenticated returns what answers a subscription that is 'authenticated', as 'publish' does, once
// 'authenticate' has found out who calls, as in 'handle_authenticated'. It panics for a procedure that is not
// 'authenticated'.
publish_authenticated = [I, O, E, A, N](
	procedure    : #Procedure[I, O, E, "subscription"],
	authenticate : () <- (..N, #Fail[E]) -> A,
	serve        : (I, A, (O) -> ()) <- (..N, #Fail[E]) -> (),
) -> #Handler[(..N)] {
	expect_authenticated(procedure.about, authenticates = #True(), way = "publish")
	publishing(procedure, (input : I, send : (O) -> ()) {
		caller = authenticate()
		serve(input, caller, send)
	})
}

// expect_authenticated panics where a handler and its description differ in who calls. A handler that does not
// authenticate who calls an 'authenticated' procedure would answer everybody, and one that authenticates who calls
// another one would refuse callers that the description does not ask anything of.
expect_authenticated = (about : #About, authenticates : Bool, way : "handle" | "publish") -> () {
	(about.authenticated, authenticates)
	|> ((#True(), #False())) {
		panic("rpc." <> way <> ": '" <> about.name <> "' is authenticated, so it is answered with '" <> way <> "_authenticated'.")
	}
	 & ((#False(), #True())) {
		panic("rpc." <> way <> "_authenticated: '" <> about.name <> "' is not authenticated, so say 'authenticated = #True()' in its description.")
	 }
	 & (_) { () }
}

answering = [I, O, E, K, N](procedure : #Procedure[I, O, E, K], serve : (I) <- (..N, #Fail[E]) -> O) -> #Handler[(..N)] {
	#Handler(
		about = procedure.about,
		accept = (value : Json) {
			input = schemas.decode(procedure.input, value)
			(answer : (Json) -> ()) {
				output = failing(procedure.errors, "rpc.handle", procedure.about.name, () { serve(input) })
				answer(schemas.encode(procedure.output, output))
			}
		},
	)
}

publishing = [I, O, E, K, N](
	procedure : #Procedure[I, O, E, K],
	serve     : (I, (O) -> ()) <- (..N, #Fail[E]) -> (),
) -> #Handler[(..N)] {
	#Handler(
		about = procedure.about,
		accept = (value : Json) {
			input = schemas.decode(procedure.input, value)
			(answer : (Json) -> ()) {
				failing(procedure.errors, "rpc.publish", procedure.about.name, () { serve(input, (item : O) { answer(schemas.encode(procedure.output, item)) }) })
			}
		},
	)
}

// failing returns the result of 'body', and raises its errors as they are sent. 'function' is what answers the
// procedure.
failing = [A, E, N](
	errors   : #Errors[E],
	function : String,
	name     : String,
	body     : () <- (..N, #Fail[E]) -> A,
) <- (_ : #Fail[#Failed]) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(error)) {
		errors.schema
		|> (#None()) { panic(function <> ": '" <> name <> "' has no errors, but its handler raised " <> show(error) <> ".") }
		 & (#Some(described)) {
			written = schemas.encode(described, error)
			status = status_of(errors, case_name(written, described.shape))
			raise(#Failed(error = written, status = status, message = show(error)))
		 }
	 }
}

// by_name returns the handlers by the names of their procedures. It panics if two of them have one name.
by_name = [N](handlers : Array[#Handler[(..N)]]) -> #Map[String, #Handler[(..N)]] {
	arrays.fold(handlers, maps.empty(), (known : #Map[String, #Handler[(..N)]], handler : #Handler[(..N)]) {
		name = handler.about.name
		@if(
			maps.contains_key(known, name),
			panic("rpc.by_name: there are two handlers for '" <> name <> "'."),
			maps.insert(known, name, handler),
		)
	})
}

// ---- Who calls ----

// A #Caller is what the request of a call says besides its input. The protocols over HTTP provide it from the headers
// of the request; where there are none, as on standard input or the command line, the program provides it.
#Caller = (headers = Array[(String, String)])

// header returns the value of a header of the call, such as one that a proxy adds. The name does not distinguish upper
// and lower case.
header = (name : String) <- (caller : #Caller) -> Option[String] {
	lower = strings.to_lower(name)
	arrays.find(caller.headers, ((key, _)) { strings.to_lower(key) == lower })
	|> options.map(((_, value)) { value })
}

// token returns the token with which the caller shows who they are, sent as 'Authorization: Bearer <token>'.
token = () -> Option[String] {
	header("Authorization")
	|> (#Some(value) ? strings.to_lower(strings.take(value, 7)) == "bearer ") { #Some(strings.trim(strings.skip(value, 7))) }
	 & (_) { #None() }
}

// ---- The side that calls ----

// #Unreachable says that no answer came, such as when the network failed.
#Unreachable = (message = String)

// #Unexpected says that an answer is one that the description of the procedure does not have, such as that of a server
// that is overloaded, that does not know the procedure, or that wants to know who calls. 'status' is what the protocol
// says: that of HTTP, or the code of JSON-RPC.
#Unexpected = (status = Int, message = String)

// RpcError is what can go wrong with any call. '#Invalid' says what is wrong with the input, where the server has
// another description of the procedure than the client.
RpcError = #Unreachable | #Unexpected | schemas.#Invalid

// A #Remote sends calls to where the handlers are.
#Remote = (
	// ask passes every answer of a call to its last argument, and returns after the last one.
	ask = (#About, Json, (Json) -> ()) <- (#Fail[#Failed | RpcError]) -> (),
)

// call returns the answer of a query or a mutation. An error of the procedure is raised as its handler raised it.
call = [I, O, E](procedure : #Procedure[I, O, E, "query" | "mutation"], input : I) -> O {
	states.cell(#None(), (read : () -> Option[O], write : (Option[O]) -> (), _ : ((Option[O]) -> Option[O]) -> Option[O]) {
		ask(procedure, input, (output : O) { write(#Some(output)) })
		read()
		|> (#Some(output)) { output }
		 & (#None()) { raise(#Unexpected(status = 200, message = "The answer is empty.")) }
	})
}

// subscribe calls 'action' with each item of a subscription, and returns when it ends. A failure that 'action' raises,
// or the cancellation of the task, ends it earlier.
subscribe = [I, O, E, N](
	procedure : #Procedure[I, O, E, "subscription"],
	input     : I,
	action    : (O) <- (..N) -> (),
) -> () {
	ask(procedure, input, action)
}

ask = [I, O, E, N](
	procedure : #Procedure[I, O, E, Kind],
	input     : I,
	action    : (O) <- (..N) -> (),
) <- (remote : #Remote, _ : #Fail[E | RpcError]) -> () {
	received = bound((item : Json) {
		schemas.validate(procedure.output, item)
		|> (#Ok(output)) { action(output) }
		 & (#Error(issues)) { raise(#Unexpected(status = 200, message = schemas.report(issues))) }
	})
	catch(() { remote.ask(procedure.about, schemas.encode(procedure.input, input), received) })
	|> (#Ok(_)) { () }
	 & (#Error(failed : #Failed)) { raise(understood(procedure.errors, failed)) }
	 & (#Error(other : RpcError)) { raise(other) }
}

// understood returns the error that a protocol received. The status decides as well, because an error without members
// can be read from any object.
understood = [E](errors : #Errors[E], failed : #Failed) -> E | #Unexpected {
	unexpected = #Unexpected(status = failed.status, message = failed.message)
	errors.schema
	|> (#None()) { unexpected }
	 & (#Some(described)) {
		schemas.validate(described, failed.error)
		|> (#Ok(error)) {
			name = case_name(schemas.encode(described, error), described.shape)
			@if(status_of(errors, name) == failed.status, error, unexpected)
		}
		 & (#Error(_)) { unexpected }
	 }
}

// local returns what calls these handlers in the same program, such as in a test. The data becomes JSON on the way, as
// with a protocol.
local = [N](handlers : Array[#Handler[(..N)]]) -> #Remote {
	known = by_name(handlers)
	// The services of the handlers come from here, and their failures go to the caller.
	run = bound((work : () <- (..N, #Fail[#Failed]) -> ()) -> Result[(), #Failed] { catch(work) })
	#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
		maps.get(known, about.name)
		|> (#None()) { raise(#Unexpected(status = 404, message = "Nothing handles '" <> about.name <> "'.")) }
		 & (#Some(handler)) {
			work = handler.accept(input)
			run(() { work(action) }) |> (#Ok(_)) { () } & (#Error(failed)) { raise(failed) }
		 }
	})
}
