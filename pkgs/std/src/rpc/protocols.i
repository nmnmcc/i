// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every protocol of 'std/rpc' does, as a test. The protocols of the toolchain pass it, and one that you write can
// use it as well. The argument calls its second argument with an '#Remote' whose calls the handlers answer:
//
//     a_protocol_carries_every_call = () {
//         protocols.verify((handlers, body) {
//             http.fixed(api.handler(handlers), () { body(api.client("http://test")) })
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
	std/data/schemas,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Remote) = std/rpc,
	std/testing,
)

(
	verify,
	verify_callers,
)

// Handlers are handlers that need nothing.
Handlers = Array[rpc.#Handler[()]]

Provide = ((Handlers, (#Remote) -> ())) -> ()

// calling runs 'body' with what calls the handlers, and with the services and the failures of the step.
calling = [N](provide : Provide, handlers : Handlers, body : () <- (..N, #Remote) -> ()) -> () {
	provide((handlers, bound((remote : #Remote) { body() <- (remote) })))
}

// verify checks, with steps of a test, that a protocol carries every call. 'serve' calls its second argument with an
// '#Remote' whose calls the handlers answer.
verify = [N](serve : (Handlers, (#Remote) -> ()) <- (..N) -> ()) -> () {
	provide = bound(((handlers : Handlers, body : (#Remote) -> ())) { serve(handlers, body) })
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

figure = @schemas.of[Figure]()

kinds = @schemas.of[Kinds]()

every_kind_of_value_comes_through = (provide : Provide) -> () {
	echo = rpc.query("echo", kinds, kinds)
	calling(provide, arrays.of(rpc.handle(echo, (input) { input })), () {
		testing.property(kinds, (value) { testing.equal(rpc.call(echo, value), value) })
	})
}

an_input_is_any_value = (provide : Provide) -> () {
	total = rpc.query("total", schemas.array(schemas.int), schemas.int)
	area = rpc.query("area", figure, schemas.float)
	next = rpc.query("next", schemas.optional(schemas.int), schemas.optional(schemas.int))
	nothing = rpc.mutation("do_nothing", schemas.nothing, schemas.nothing)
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
	refused = @schemas.of[#NoSuchBook | #Lent | #Closed]()
	statuses = arrays.of(("NoSuchBook", 404), ("Lent", 409))
	lend = rpc.mutation("lend", schemas.int, schemas.string, rpc.errors(refused, statuses))
	enter = rpc.query("enter", schemas.nothing, schemas.string, rpc.errors(@schemas.of[#Closed](), status = 503))
	handlers = arrays.of(
		rpc.handle(
			lend,
			  (1) { "lent" }
			& (2) { raise(#Lent(id = 2, to = "Ada\nLovelace é")) }
			& (3) { raise(#Closed()) }
			& (id) { raise(#NoSuchBook(id = id)) },
		),
		rpc.handle(enter, (_) { raise(#Closed()) }),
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

a_server_says_what_it_does_not_accept = (provide : Provide) -> () {
	// A client can know an older description than the server.
	named = @schemas.of((name = schemas.string |> schemas.min_length(1), tags = schemas.array(schemas.string |> schemas.max_length(2))))
	add = rpc.mutation("add", named, schemas.string)
	added = rpc.mutation("add", @schemas.of[(name = String, tags = Array[String])](), schemas.string)
	items = rpc.subscription("items", named, schemas.string)
	followed = rpc.subscription("items", @schemas.of[(name = String, tags = Array[String])](), schemas.string)
	handlers = arrays.of(rpc.handle(add, (input) { input.name }), rpc.publish(items, (input, send) { send(input.name) }))
	issues = arrays.of(
		schemas.#Issue(path = "$.name", message = "Expected at least 1 character."),
		schemas.#Issue(path = "$.tags[1]", message = "Expected at most 2 characters."),
	)
	wrong = (name = "", tags = arrays.of("a", "abc"))
	calling(provide, handlers, () {
		testing.equal(rpc.call(added, (name = "a", tags = arrays.of())), "a")
		testing.equal(testing.raises(() { rpc.call(added, wrong) }), schemas.#Invalid(issues = issues))
		testing.equal(testing.raises(() { rpc.subscribe(followed, wrong, (_) { () }) }), schemas.#Invalid(issues = issues))
	})
}

an_answer_has_to_fit = (provide : Provide) -> () {
	count = rpc.query("count", schemas.nothing, schemas.int)
	expected = rpc.query("count", schemas.nothing, schemas.int |> schemas.maximum(3))
	calling(provide, arrays.of(rpc.handle(count, (_) { 7 })), () {
		testing.raises(() { rpc.call(expected, ()) })
		|> (rpc.#Unexpected(message, ..)) { testing.equal(message, "$: Expected at most 3.") }
		 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
	})
}

a_procedure_can_be_missing = (provide : Provide) -> () {
	here = rpc.query("here", schemas.nothing, schemas.string)
	there = rpc.query("there", schemas.nothing, schemas.string)
	calling(provide, arrays.of(rpc.handle(here, (_) { "here" })), () {
		testing.raises(() { rpc.call(there, ()) })
		|> (rpc.#Unexpected(status, ..)) { testing.equal(status, 404) }
		 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
	})
}

// ---- Time ----

calls_do_not_wait_for_each_other = (provide : Provide) -> () {
	// Each of two calls gives the other what it waits for.
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	meet = rpc.query("meet", schemas.int, schemas.optional(schemas.int))
	double = rpc.query("double", schemas.int, schemas.int)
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
		doubled = tasks.map(numbers, (number) { rpc.call(double, number) }, concurrency = 50)
		testing.equal(doubled, arrays.map(numbers, (number) { number * 2 }))
	})
}

items_arrive_in_order = (provide : Provide) -> () {
	count = rpc.subscription("count", schemas.int, @schemas.of[(number = Int)]())
	handlers = arrays.of(rpc.publish(count, (until, send) {
		arrays.each(arrays.range(0, until), (number) { send((number = number)) })
	}))
	calling(provide, handlers, () {
		counts_up_to = (until : Int) {
			seen = queues.unbounded[Int]()
			rpc.subscribe(count, until, (item) { seen.offer(item.number) })
			seen.close()
			testing.equal(queues.drain(seen), arrays.range(0, until))
		}
		counts_up_to(0)
		counts_up_to(1)
		_ = tasks.both(() { counts_up_to(300) }, () { counts_up_to(500) })
		()
	})
}

an_item_arrives_at_once = (provide : Provide) -> () {
	// The handler sends the second item only after the first one has arrived.
	arrived = queues.unbounded[String]()
	greetings = rpc.subscription("greetings", schemas.nothing, schemas.string)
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
	closing = rpc.subscription("closing", schemas.int, schemas.int, rpc.errors(@schemas.of[#Closed | #NoSuchBook](), status = 410))
	handlers = arrays.of(rpc.publish(closing, (until, send) {
		arrays.each(arrays.range(0, until), send)
		raise(#NoSuchBook(id = until))
	}))
	calling(provide, handlers, () {
		ends_after = (until : Int) {
			seen = queues.unbounded[Int]()
			testing.equal(testing.raises(() { rpc.subscribe(closing, until, seen.offer) }), #NoSuchBook(id = until))
			seen.close()
			testing.equal(queues.drain(seen), arrays.range(0, until))
		}
		ends_after(0)
		ends_after(3)
	})
}

#Enough = (last = Int)

a_subscriber_can_leave = (provide : Provide) -> () {
	cleanups = queues.unbounded[String]()
	forever = rpc.subscription("forever", schemas.nothing, schemas.int)
	handlers = arrays.of(rpc.publish(forever, (_, send) {
		count = (number : Int) -> () {
			send(number)
			count(number + 1)
		}
		scopes.ensure(() { count(0) }, () { cleanups.offer("cleaned up") })
	}))
	calling(provide, handlers, () {
		stopped = testing.raises(() {
			rpc.subscribe(forever, (), (3) { raise(#Enough(last = 3)) } & (_) { () })
		})
		testing.equal(stopped, #Enough(last = 3))
		testing.equal(cleanups.take(), #Some("cleaned up"))
	})
}

// ---- Callers ----

#Unknown = ()

// verify_callers checks, with steps of a test, what a protocol carries about who calls. 'serve' also gets the token
// that the calls of the '#Remote' send.
verify_callers = [N](serve : (Array[rpc.#Handler[(rpc.#Caller)]], String, (#Remote) -> ()) <- (..N) -> ()) -> () {
	provide = bound(((handlers : Array[rpc.#Handler[(rpc.#Caller)]], token : String, body : (#Remote) -> ())) {
		serve(handlers, token, body)
	})
	unknown = rpc.errors(@schemas.of[#Unknown](), status = 401)
	authenticate = () -> String {
		rpc.token()
		|> (#Some("sesame")) { "Ada" }
		 & (_) { raise(#Unknown()) }
	}
	whoami = rpc.query("whoami", schemas.nothing, schemas.string, unknown, authenticated = #True())
	names = rpc.subscription("names", schemas.int, schemas.string, unknown, authenticated = #True())
	hello = rpc.query("hello", schemas.nothing, schemas.string)
	handlers = arrays.of(
		rpc.handle_authenticated(whoami, authenticate, (_, name) { name }),
		rpc.publish_authenticated(names, authenticate, (count, name, send) {
			arrays.each(arrays.range(0, count), (_) { send(name) })
		}),
		rpc.handle(hello, (_) { "hello" }),
	)
	with_token = (token : String, body : (#Remote) -> ()) { provide((handlers, token, body)) }
	received_names = () <- (_ : #Remote) -> Array[String] {
		seen = queues.unbounded[String]()
		rpc.subscribe(names, 2, seen.offer)
		seen.close()
		queues.drain(seen)
	}
	testing.step("a caller is known by the token", () {
		with_token("sesame", bound((remote : #Remote) {
			testing.equal(rpc.call(whoami, ()) <- (remote), "Ada")
			testing.equal(received_names() <- (remote), arrays.of("Ada", "Ada"))
		}))
	})
	testing.step("another caller is refused", () {
		with_token("guess", bound((remote : #Remote) {
			testing.equal(testing.raises(() { rpc.call(whoami, ()) }) <- (remote), #Unknown())
			testing.equal(testing.raises(() { received_names() }) <- (remote), #Unknown())
			testing.equal(rpc.call(hello, ()) <- (remote), "hello")
		}))
	})
}
