// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every protocol of 'std/rpc' does, as a test. The protocols of the toolchain pass it, and one that you write can
// use it as well. The argument calls its second argument with an '#Remote' whose calls the handlers answer:
//
//     a_protocol_carries_every_call = () {
//         protocols.verify((handlers, body) {
//             http.fixed(api.router(handlers), () { body(api.client("http://test")) })
//         })
//     }
//
// 'verify_callers' is the same for what a protocol carries about who calls. The calls of the '#Remote' send the token
// that the argument is given, such as with 'http.authorized'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(bound, show) = std/core,
	(Bytes) = std/data/bytes,
	(Json) = std/data/json,
	std/data/schema,
	std/failures,
	(#None, #Some, Option) = std/options,
	(#Caller, #Remote) = std/rpc,
	std/testing,
)

(
	verify,
	verify_callers,
)

// Handlers that need nothing.
Handlers = Array[rpc.#Handler[()]]

Provide = ((Handlers, (#Remote) -> ())) -> ()

// Runs 'body' with what calls the handlers, and with the services and the failures of the step.
calling = [N](provide : Provide, handlers : Handlers, body : () <- (..N, #Remote) -> ()) -> () {
	provide((handlers, bound((remote : #Remote) { body() <- (remote) })))
}

verify = [N](with : (Handlers, (#Remote) -> ()) <- (..N) -> ()) -> () {
	provide = bound((given : (Handlers, (#Remote) -> ())) { with(given.0, given.1) })
	testing.step("every kind of value comes through", () { every_kind_of_value_comes_through(provide) })
	testing.step("an input is any value", () { an_input_is_any_value(provide) })
	testing.step("an error arrives as it was raised", () { an_error_arrives_as_it_was_raised(provide) })
	testing.step("a server says what it does not accept", () { a_server_says_what_it_does_not_accept(provide) })
	testing.step("an answer has to fit", () { an_answer_has_to_fit(provide) })
	testing.step("a procedure can be missing", () { a_procedure_can_be_missing(provide) })
	testing.step("calls do not wait for each other", () { calls_do_not_wait_for_each_other(provide) })
	testing.step("items arrive in order", () { items_arrive_in_order(provide) })
	testing.step("an item arrives at once", () { an_item_arrives_at_once(provide) })
	testing.step("a subscription ends with an error", () { a_subscription_ends_with_an_error(provide) })
	testing.step("a subscriber can leave", () { a_subscriber_can_leave(provide) })
}

// ---- Values ----

#Circle = (radius = Float)
#Square = (side = Float)

Figure = #Circle | #Square

Kinds = (
	word    = String,
	number  = Int,
	ratio   = Float,
	flag    = Bool,
	data    = Bytes,
	size    = "small" | "large",
	limit   = Option[Int],
	numbers = Array[Int],
	pair    = (String, Int),
	counts  = #Map[String, Int],
	figures = Array[Figure],
	inner   = Option[(words = Array[String], other = Json)],
)

figure = @schema.of[Figure]()

kinds = @schema.of[Kinds]()

every_kind_of_value_comes_through = (provide : Provide) -> () {
	echo = rpc.query("echo", kinds, kinds)
	calling(provide, arrays.of(rpc.handle(echo, (given) { given })), () {
		testing.property(kinds, (given) { testing.equal(rpc.call(echo, given), given) })
	})
}

an_input_is_any_value = (provide : Provide) -> () {
	total = rpc.query("total", schema.array(schema.int), schema.int)
	area = rpc.query("area", figure, schema.float)
	next = rpc.query("next", schema.optional(schema.int), schema.optional(schema.int))
	nothing = rpc.mutation("do_nothing", schema.nothing, schema.nothing)
	handlers = arrays.of(
		rpc.handle(total, (numbers) { arrays.sum(numbers) }),
		rpc.handle(area, (#Circle(radius)) { 3.0 * radius * radius } & (#Square(side)) { side * side }),
		rpc.handle(next, (#Some(number)) { #Some(number + 1) } & (#None()) { #None() }),
		rpc.handle(nothing, (_) { () }),
	)
	calling(provide, handlers, () {
		testing.equal(rpc.call(total, arrays.of(1, 2, 3)), 6)
		testing.equal(rpc.call(total, arrays.of()), 0)
		testing.equal(rpc.call(area, #Square(side = 3.0)), 9.0)
		testing.equal(rpc.call(next, #Some(1)), #Some(2))
		testing.equal(rpc.call(next, #None()), #None())
		testing.equal(rpc.call(nothing, ()), ())
	})
}

// ---- Errors ----

#NoSuchBook = (id = Int)
#Lent = (id = Int, to = String)
#Closed = ()

an_error_arrives_as_it_was_raised = (provide : Provide) -> () {
	refused = @schema.of[#NoSuchBook | #Lent | #Closed]()
	statuses = arrays.of(("NoSuchBook", 404), ("Lent", 409))
	lend = rpc.mutation("lend", schema.int, schema.string, rpc.errors(refused, statuses))
	enter = rpc.query("enter", schema.nothing, schema.string, rpc.errors(@schema.of[#Closed](), status = 503))
	handlers = arrays.of(
		rpc.handle(
			lend,
			  (1) { "lent" }
			& (2) { failures.raise(#Lent(id = 2, to = "Ada\nLovelace é")) }
			& (3) { failures.raise(#Closed()) }
			& (id) { failures.raise(#NoSuchBook(id = id)) },
		),
		rpc.handle(enter, (_) { failures.raise(#Closed()) }),
	)
	calling(provide, handlers, () {
		raised = (id : Int) { testing.raises(() { rpc.call(lend, id) }) }
		testing.equal(rpc.call(lend, 1), "lent")
		testing.equal(raised(2), #Lent(id = 2, to = "Ada\nLovelace é"))
		testing.equal(raised(3), #Closed())
		testing.equal(raised(9), #NoSuchBook(id = 9))
		testing.equal(testing.raises(() { rpc.call(enter, ()) }), #Closed())
		testing.equal(rpc.call(lend, 1), "lent")
	})
}

// A client can know an older description than the server.
a_server_says_what_it_does_not_accept = (provide : Provide) -> () {
	named = @schema.of((name = schema.string |> schema.min_length(1), tags = schema.array(schema.string |> schema.max_length(2))))
	add = rpc.mutation("add", named, schema.string)
	added = rpc.mutation("add", @schema.of[(name = String, tags = Array[String])](), schema.string)
	items = rpc.subscription("items", named, schema.string)
	followed = rpc.subscription("items", @schema.of[(name = String, tags = Array[String])](), schema.string)
	handlers = arrays.of(rpc.handle(add, (given) { given.name }), rpc.publish(items, (given, send) { send(given.name) }))
	issues = arrays.of(
		schema.#Issue(path = "$.name", message = "Expected at least 1 character."),
		schema.#Issue(path = "$.tags[1]", message = "Expected at most 2 characters."),
	)
	wrong = (name = "", tags = arrays.of("a", "abc"))
	calling(provide, handlers, () {
		testing.equal(rpc.call(added, (name = "a", tags = arrays.of())), "a")
		testing.equal(testing.raises(() { rpc.call(added, wrong) }), schema.#Invalid(issues = issues))
		testing.equal(testing.raises(() { rpc.subscribe(followed, wrong, (_) { () }) }), schema.#Invalid(issues = issues))
	})
}

an_answer_has_to_fit = (provide : Provide) -> () {
	count = rpc.query("count", schema.nothing, schema.int)
	expected = rpc.query("count", schema.nothing, schema.int |> schema.maximum(3))
	calling(provide, arrays.of(rpc.handle(count, (_) { 7 })), () {
		testing.raises(() { rpc.call(expected, ()) })
		|> (rpc.#Unexpected(message, ..)) { testing.equal(message, "$: Expected at most 3.") }
		 & (other) { testing.fail(show(other)) }
	})
}

a_procedure_can_be_missing = (provide : Provide) -> () {
	here = rpc.query("here", schema.nothing, schema.string)
	there = rpc.query("there", schema.nothing, schema.string)
	calling(provide, arrays.of(rpc.handle(here, (_) { "here" })), () {
		testing.raises(() { rpc.call(there, ()) })
		|> (rpc.#Unexpected(status, ..)) { testing.equal(status, 404) }
		 & (other) { testing.fail(show(other)) }
	})
}

// ---- Time ----

calls_do_not_wait_for_each_other = (provide : Provide) -> () {
	// Each of two calls gives the other what it waits for.
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	meet = rpc.query("meet", schema.int, schema.optional(schema.int))
	double = rpc.query("double", schema.int, schema.int)
	handlers = arrays.of(
		rpc.handle(
			meet,
			  (1) {
				first.offer(1)
				second.take()
			  }
			& (number) {
				second.offer(number)
				first.take()
			},
		),
		rpc.handle(double, (number) { number * 2 }),
	)
	calling(provide, handlers, () {
		testing.equal(tasks.both(() { rpc.call(meet, 1) }, () { rpc.call(meet, 2) }), (#Some(2), #Some(1)))
		numbers = arrays.range(0, 200)
		found = tasks.map(numbers, (number) { rpc.call(double, number) }, 50)
		testing.equal(found, arrays.map(numbers, (number) { number * 2 }))
	})
}

items_arrive_in_order = (provide : Provide) -> () {
	count = rpc.subscription("count", schema.int, @schema.of[(number = Int)]())
	handlers = arrays.of(rpc.publish(count, (until, send) {
		arrays.each(arrays.range(0, until), (number) { send((number = number)) })
	}))
	calling(provide, handlers, () {
		all = (until : Int) {
			seen = queues.unbounded[Int]()
			rpc.subscribe(count, until, (item) { seen.offer(item.number) })
			seen.close()
			testing.equal(queues.drain(seen), arrays.range(0, until))
		}
		all(0)
		all(1)
		_ = tasks.both(() { all(300) }, () { all(500) })
		()
	})
}

an_item_arrives_at_once = (provide : Provide) -> () {
	// The handler sends the second item only after the first one has arrived.
	arrived = queues.unbounded[String]()
	greetings = rpc.subscription("greetings", schema.nothing, schema.string)
	handlers = arrays.of(rpc.publish(greetings, (_, send) {
		send("hello")
		arrived.take() |> (#Some(word)) { send(word <> " has arrived") } & (#None()) { () }
	}))
	calling(provide, handlers, () {
		seen = queues.unbounded[String]()
		rpc.subscribe(greetings, (), (word) {
			arrived.offer(word)
			seen.offer(word)
		})
		seen.close()
		testing.equal(queues.drain(seen), arrays.of("hello", "hello has arrived"))
	})
}

a_subscription_ends_with_an_error = (provide : Provide) -> () {
	closing = rpc.subscription("closing", schema.int, schema.int, rpc.errors(@schema.of[#Closed | #NoSuchBook](), status = 410))
	handlers = arrays.of(rpc.publish(closing, (until, send) {
		arrays.each(arrays.range(0, until), send)
		failures.raise(#NoSuchBook(id = until))
	}))
	calling(provide, handlers, () {
		after = (until : Int) {
			seen = queues.unbounded[Int]()
			testing.equal(testing.raises(() { rpc.subscribe(closing, until, seen.offer) }), #NoSuchBook(id = until))
			seen.close()
			testing.equal(queues.drain(seen), arrays.range(0, until))
		}
		after(0)
		after(3)
	})
}

#Enough = (last = Int)

a_subscriber_can_leave = (provide : Provide) -> () {
	left = queues.unbounded[String]()
	forever = rpc.subscription("forever", schema.nothing, schema.int)
	handlers = arrays.of(rpc.publish(forever, (_, send) {
		count = (number : Int) -> () {
			send(number)
			count(number + 1)
		}
		scopes.ensure(() { count(0) }, () { left.offer("cleaned up") })
	}))
	calling(provide, handlers, () {
		stopped = testing.raises(() {
			rpc.subscribe(forever, (), (3) { failures.raise(#Enough(last = 3)) } & (_) { () })
		})
		testing.equal(stopped, #Enough(last = 3))
		testing.equal(left.take(), #Some("cleaned up"))
	})
}

// ---- Callers ----

#Unknown = ()

verify_callers = [N](with : (Array[rpc.#Handler[(#Caller)]], String, (#Remote) -> ()) <- (..N) -> ()) -> () {
	provide = bound((given : (Array[rpc.#Handler[(#Caller)]], String, (#Remote) -> ())) { with(given.0, given.1, given.2) })
	unknown = rpc.errors(@schema.of[#Unknown](), status = 401)
	authenticate = () -> String {
		rpc.token()
		|> (#Some("sesame")) { "Ada" }
		 & (_) { failures.raise(#Unknown()) }
	}
	whoami = rpc.query("whoami", schema.nothing, schema.string, unknown, authenticated = #True())
	names = rpc.subscription("names", schema.int, schema.string, unknown, authenticated = #True())
	hello = rpc.query("hello", schema.nothing, schema.string)
	handlers = arrays.of(
		rpc.handle_authenticated(whoami, authenticate, (_, name) { name }),
		rpc.publish_authenticated(names, authenticate, (count, name, send) {
			arrays.each(arrays.range(0, count), (_) { send(name) })
		}),
		rpc.handle(hello, (_) { "hello" }),
	)
	as = (token : String, body : (#Remote) -> ()) { provide((handlers, token, body)) }
	heard = () <- (_ : #Remote) -> Array[String] {
		seen = queues.unbounded[String]()
		rpc.subscribe(names, 2, seen.offer)
		seen.close()
		queues.drain(seen)
	}
	testing.step("a caller is known by the token", () {
		as("sesame", bound((remote : #Remote) {
			testing.equal(rpc.call(whoami, ()) <- (remote), "Ada")
			testing.equal(heard() <- (remote), arrays.of("Ada", "Ada"))
		}))
	})
	testing.step("another caller is refused", () {
		as("guess", bound((remote : #Remote) {
			testing.equal(testing.raises(() { rpc.call(whoami, ()) }) <- (remote), #Unknown())
			testing.equal(testing.raises(() { heard() }) <- (remote), #Unknown())
			testing.equal(rpc.call(hello, ()) <- (remote), "hello")
		}))
	})
}
