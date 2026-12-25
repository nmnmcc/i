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

(
	std/arrays,
	(bound, show) = std/core,
	std/failures,
	(#None, #Some) = std/options,
	std/queues,
	(#Remote) = std/rpc,
	std/schema,
	std/scopes,
	std/tasks,
	std/testing,
)

(
	verify,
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

figure = @schema.of(#Circle(radius = schema.float), #Square(side = schema.float))

kinds = @schema.of((
	word    = schema.string,
	number  = schema.int,
	ratio   = schema.float,
	flag    = schema.bool,
	data    = schema.bytes,
	size    = schema.one_of("small", "large"),
	limit   = schema.optional(schema.int),
	numbers = schema.array(schema.int),
	pair    = @schema.of((schema.string, schema.int)),
	counts  = schema.dictionary(schema.int),
	figures = schema.array(figure),
	inner   = schema.optional(@schema.of((words = schema.array(schema.string), other = schema.anything))),
))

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
	refused = @schema.of(#NoSuchBook(id = schema.int), #Lent(id = schema.int, to = schema.string), #Closed())
	statuses = arrays.of(("NoSuchBook", 404), ("Lent", 409))
	lend = rpc.mutation("lend", schema.int, schema.string, rpc.errors(refused, statuses))
	enter = rpc.query("enter", schema.nothing, schema.string, rpc.errors(@schema.of(#Closed()), status = 503))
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
	added = rpc.mutation("add", @schema.of((name = schema.string, tags = schema.array(schema.string))), schema.string)
	items = rpc.subscription("items", named, schema.string)
	followed = rpc.subscription("items", @schema.of((name = schema.string, tags = schema.array(schema.string))), schema.string)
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
	count = rpc.subscription("count", schema.int, @schema.of((number = schema.int)))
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
	closing = rpc.subscription("closing", schema.int, schema.int, rpc.errors(@schema.of(#Closed(), #NoSuchBook(id = schema.int)), status = 410))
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
