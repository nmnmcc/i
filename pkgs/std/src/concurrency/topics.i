// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Topics: how a task tells something to all who want to know. A queue hands each value to one task, and a topic to
// everyone who is subscribed when it is published, so that nobody hears of what was published before.
//
//     added = topics.unbounded[#Note]()
//
//     topics.each(added, (note) { print(note.title) }) // one task, or many
//     added.publish(note)                              // another
//
// Each subscriber has a queue of its own, and those who are subscribed receive the values in the same order. The name
// of the function that makes a topic says, as for a queue, what happens when a subscriber is slower than the
// publishers.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Queue) = std/concurrency/queues,
	(#Scope, defer, ensure) = std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if) = std/core,
	(#None, #Some) = std/options,
)

(
	#Topic(..),
	bounded,
	unbounded,
	sliding,
	dropping,
	each,
)

// A #Topic passes each value that is published to all who are subscribed then.
#Topic = [A](
	// Passes a value to all who are subscribed. Publishing after 'close' stops the program.
	publish = (A) -> (),
	// Returns a queue of what is published from now on, which is closed and empty when the scope has ended.
	subscribe = () <- (#Scope) -> #Queue[A],
	// Says that nothing more will be published: it closes the queues of the subscribers, and those who subscribe later
	// receive one that is closed.
	close = () -> (),
)

// bounded returns a topic whose 'publish' waits while a subscriber is 'capacity' values behind. A 'capacity' below 1
// stops the program when a task subscribes.
bounded = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.bounded[A](capacity) }) }

// unbounded returns a topic that keeps everything for a subscriber that is slow: 'publish' never waits for one.
unbounded = [A]() -> #Topic[A] { topic(queues.unbounded[A]) }

// sliding returns a topic that keeps the last 'capacity' values for a subscriber that is slow, and forgets the older
// ones. A 'capacity' below 1 stops the program when a task subscribes.
sliding = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.sliding[A](capacity) }) }

// dropping returns a topic that keeps the first 'capacity' values for a subscriber that is slow, which misses the later
// ones. A 'capacity' below 1 stops the program when a task subscribes.
dropping = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.dropping[A](capacity) }) }

// each subscribes, and calls 'action' with each value until the topic is closed.
each = [A, N](topic : #Topic[A], action : (A) <- (..N) -> ()) -> () {
	bound_action = bound(action)
	scopes.run(() { queues.each(topic.subscribe(), bound_action) })
}

// What only one task can do at a time takes the only value of a queue, and puts it back. When the queue is closed,
// nobody can do it any more.
token = () -> #Queue[()] {
	queue = queues.unbounded[()]()
	queue.offer(())
	queue
}

// Runs 'body' with the token. The result is whether there was one.
hold = (token : #Queue[()], body : () -> ()) -> Bool {
	token.take()
	|> (#Some(_)) {
		ensure(body, () { token.offer(()) })
		#True()
	}
	 & (#None()) { #False() }
}

// What has arrived for a subscriber, and the token of who passes it something.
Subscriber = [A](arrived = #Queue[A], token = #Queue[()])

// The subscribers, by numbers that grow, and whether the topic is closed.
Registry = [A](subscribers = #Map[Int, Subscriber[A]], next = Int, closed = Bool)

topic = [A](make : () -> #Queue[A]) -> #Topic[A] {
	empty : Registry[A] = (subscribers = maps.empty(), next = 1, closed = #False())
	// Only one task publishes at a time, so that all subscribers see the same order.
	turn = token()
	states.cell(empty, (read, _, change) -> #Topic[A] {
		#Topic(
			publish = (value : A) {
				published = hold(turn, () {
					arrays.each(maps.values(read().subscribers), (subscriber) {
						// One that has left meanwhile has no token.
						_ = hold(subscriber.token, () { subscriber.arrived.offer(value) })
						()
					})
				})
				@if(published, (), panic("topics.publish: a value was published to a closed topic."))
			},
			subscribe = () <- (_ : #Scope) -> #Queue[A] {
				subscriber = (arrived = make(), token = token())
				after = change((registry) {
					joined = maps.insert(registry.subscribers, registry.next, subscriber)
					(..registry, subscribers = joined, next = registry.next + 1)
				})
				@if(after.closed, subscriber.arrived.close(), ())
				defer(() {
					_ = change((registry) { (..registry, subscribers = maps.remove(registry.subscribers, after.next - 1)) })
					// A task that has the token can wait for room in the queue, so the queue is emptied until it is
					// closed.
					_ = tasks.both(
						() {
							_ = subscriber.token.take()
							subscriber.token.close()
							subscriber.arrived.close()
						},
						() { queues.each(subscriber.arrived, (_ : A) { () }) },
					)
					()
				})
				subscriber.arrived
			},
			close = () {
				turn.take()
				|> (#Some(_)) {
					after = change((registry) { (..registry, closed = #True()) })
					arrays.each(maps.values(after.subscribers), (subscriber) { subscriber.arrived.close() })
					turn.close()
				}
				 & (#None()) { () }
			},
		)
	})
}
