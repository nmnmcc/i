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
// Each subscriber has a queue of its own, and those who are subscribed receive the values in the same order. The name of
// the function that makes a topic says, as for a queue, what happens when a subscriber is slower than the publishers.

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

// 'publish' passes a value to all who are subscribed. 'subscribe' returns a queue of what is published from then on,
// which is closed and empty when the scope has ended. 'close' says that nothing more will be published: it closes the queues of the subscribers, and
// those who subscribe later receive one that is closed. Publishing after it stops the program.
#Topic = [A](
	publish   = (A) -> (),
	subscribe = () <- (#Scope) -> #Queue[A],
	close     = () -> (),
)

// A topic whose 'publish' waits while a subscriber is 'capacity' values behind.
bounded = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.bounded[A](capacity) }) }

// A topic that keeps everything for a subscriber that is slow. 'publish' never waits for one.
unbounded = [A]() -> #Topic[A] { topic(queues.unbounded[A]) }

// A topic that keeps the last 'capacity' values for a subscriber that is slow, and forgets the older ones.
sliding = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.sliding[A](capacity) }) }

// A topic that keeps the first 'capacity' values for a subscriber that is slow, which misses the later ones.
dropping = [A](capacity : Int) -> #Topic[A] { topic(() -> #Queue[A] { queues.dropping[A](capacity) }) }

// Subscribes, and calls 'action' with each value until the topic is closed.
each = [A, N](topic : #Topic[A], action : (A) <- (..N) -> ()) -> () {
	act = bound(action)
	scopes.run(() { queues.each(topic.subscribe(), act) })
}

// What only one task can do at a time takes the only value of a queue, and puts it back. When the queue is closed, nobody
// can do it any more.
token = () -> #Queue[()] {
	made = queues.unbounded[()]()
	made.offer(())
	made
}

// Runs 'body' with the token. The result is whether there was one.
holding = (token : #Queue[()], body : () -> ()) -> Bool {
	token.take()
	|> (#Some(_)) {
		ensure(body, () { token.offer(()) })
		#True()
	}
	 & (#None()) { #False() }
}

// What has arrived for a subscriber, and the token of who passes it something.
Subscriber = [A](arrived = #Queue[A], token = #Queue[()])

// Who is subscribed, by numbers that grow.
Present = [A](subscribers = #Map[Int, Subscriber[A]], next = Int, closed = Bool)

topic = [A](make : () -> #Queue[A]) -> #Topic[A] {
	start : Present[A] = (subscribers = maps.empty(), next = 1, closed = #False())
	// Only one task publishes at a time, so that all subscribers see the same order.
	turn = token()
	states.cell(start, (
		state  : () -> Present[A],
		_      : (Present[A]) -> (),
		change : ((Present[A]) -> Present[A]) -> Present[A],
	) -> #Topic[A] {
		#Topic(
			publish = (value : A) {
				published = holding(turn, () {
					arrays.each(maps.values(state().subscribers), (each : Subscriber[A]) {
						// One that has left meanwhile has no token.
						_ = holding(each.token, () { each.arrived.offer(value) })
						()
					})
				})
				@if(published, (), panic("A value was published to a topic that is closed."))
			},
			subscribe = () <- (_ : #Scope) -> #Queue[A] {
				own = (arrived = make(), token = token())
				after = change((now : Present[A]) -> Present[A] {
					(subscribers = maps.insert(now.subscribers, now.next, own), next = now.next + 1, closed = now.closed)
				})
				@if(after.closed, own.arrived.close(), ())
				defer(() {
					_ = change((now : Present[A]) -> Present[A] {
						(subscribers = maps.remove(now.subscribers, after.next - 1), next = now.next, closed = now.closed)
					})
					// A task that has the token can wait for room in the queue, so the queue is emptied until it is closed.
					_ = tasks.both(
						() {
							_ = own.token.take()
							own.token.close()
							own.arrived.close()
						},
						() { queues.each(own.arrived, (_ : A) { () }) },
					)
					()
				})
				own.arrived
			},
			close = () {
				turn.take()
				|> (#Some(_)) {
					after = change((now : Present[A]) -> Present[A] {
						(subscribers = now.subscribers, next = now.next, closed = #True())
					})
					arrays.each(maps.values(after.subscribers), (each : Subscriber[A]) { each.arrived.close() })
					turn.close()
				}
				 & (#None()) { () }
			},
		)
	})
}
