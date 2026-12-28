// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	std/concurrency/topics,
	(#None, #Some) = std/options,
	(#Clock) = std/system/clock,
	std/testing,
)

(
	everyone_receives_what_is_published_from_then_on,
	all_receive_the_values_in_the_same_order,
	who_leaves_receives_nothing_more,
	a_publisher_waits_for_the_slowest_subscriber,
	a_publisher_does_not_wait_for_one_who_leaves,
	a_slow_subscriber_can_miss_values,
	each_ends_when_the_topic_is_closed,
	a_closed_topic_takes_nothing,
)

everyone_receives_what_is_published_from_then_on = () {
	topic = topics.unbounded[Int]()
	topic.publish(1)
	scopes.run(() {
		first = topic.subscribe()
		topic.publish(2)
		second = topic.subscribe()
		topic.publish(3)
		topic.close()
		testing.equal((queues.drain(first), queues.drain(second)), (arrays.of(2, 3), arrays.of(3)))
	})
}

all_receive_the_values_in_the_same_order = () {
	alike = (topic : topics.#Topic[Int]) {
		scopes.run(() {
			subscribers = arrays.init(4, (_) { topic.subscribe() })
			(_, received) = tasks.both(
				() {
					_ = tasks.map(arrays.range(0, 8), (publisher) {
						arrays.each(arrays.range(0, 100), (value) { topic.publish(publisher * 100 + value) })
					})
					topic.close()
				},
				() { tasks.map(subscribers, queues.drain[Int]) },
			)
			testing.equal(arrays.length(arrays.at(received, 0)), 800)
			testing.equal(received, arrays.repeat(arrays.at(received, 0), 4))
		})
	}
	alike(topics.unbounded[Int]())
	alike(topics.bounded[Int](3))
}

who_leaves_receives_nothing_more = () {
	gone = (topic : topics.#Topic[Int]) {
		queue = scopes.run(() {
			queue = topic.subscribe()
			topic.publish(1)
			queue
		})
		topic.publish(2)
		testing.equal(queues.drain(queue), arrays.of())
	}
	gone(topics.unbounded[Int]())
	gone(topics.bounded[Int](1))
}

a_publisher_waits_for_the_slowest_subscriber = () {
	clock.virtual(0, () <- (clock : #Clock) {
		topic = topics.bounded[Int](2)
		scopes.run(() {
			slow = topic.subscribe()
			fast = topic.subscribe()
			_ = tasks.start(() { queues.each(fast, (_) { () }) })
			_ = tasks.start(() {
				clock.sleep(1000)
				queues.each(slow, (_) { () })
			})
			topic.publish(1)
			topic.publish(2)
			testing.equal(clock.now(), 0)
			topic.publish(3)
			testing.equal(clock.now(), 1000)
			topic.close()
		})
	})
}

a_publisher_does_not_wait_for_one_who_leaves = () {
	clock.virtual(0, () <- (clock : #Clock) {
		topic = topics.bounded[Int](1)
		(_, published) = tasks.both(
			() {
				scopes.run(() {
					_ = topic.subscribe()
					clock.sleep(1000)
				})
			},
			() {
				clock.sleep(1)
				topic.publish(1)
				topic.publish(2)
				clock.now()
			},
		)
		testing.equal(published, 1000)
	})
}

a_slow_subscriber_can_miss_values = () {
	kept = (topic : topics.#Topic[Int]) {
		scopes.run(() {
			queue = topic.subscribe()
			arrays.each(arrays.range(0, 5), topic.publish)
			topic.close()
			queues.drain(queue)
		})
	}
	testing.equal(kept(topics.sliding[Int](2)), arrays.of(3, 4))
	testing.equal(kept(topics.dropping[Int](2)), arrays.of(0, 1))
}

each_ends_when_the_topic_is_closed = () {
	topic = topics.unbounded[Int]()
	received = queues.unbounded[Int]()
	ready = queues.unbounded[()]()
	_ = tasks.both(
		() {
			topics.each(topic, (value) {
				ready.offer(())
				received.offer(value)
			})
			received.close()
		},
		() {
			// Nobody knows when the other task has subscribed, so it is told until it answers.
			tell = () -> () {
				topic.publish(1)
				queues.select(arrays.of(() { ready.take() }, () <- (clock : #Clock) {
					clock.sleep(1)
					#None()
				}))
				|> (#Some(_)) { () } & (#None()) { tell() }
			}
			tell()
			topic.close()
		},
	)
	testing.equal(arrays.get(queues.drain(received), 0), #Some(1))
}

a_closed_topic_takes_nothing = () {
	topic = topics.unbounded[Int]()
	topic.close()
	topic.close()
	topics.each(topic, (_) { testing.fail("Nothing was published.") })
	testing.equal(testing.panics(() { topic.publish(1) }), "topics.publish: a value was published to a closed topic.")
}
