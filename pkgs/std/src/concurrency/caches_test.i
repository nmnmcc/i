// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/caches,
	std/concurrency/queues,
	std/concurrency/scopes,
	(#State) = std/concurrency/states,
	std/concurrency/tasks,
	(if, show) = std/core,
	std/failures,
	(#Some) = std/options,
	(#Clock) = std/system/clock,
	time = std/system/time,
	std/testing,
)

(
	a_value_is_computed_once,
	callers_of_a_key_share_one_computation,
	the_key_used_longest_ago_is_dropped,
	a_value_expires_after_its_lifetime,
	a_failure_is_not_kept,
	a_value_can_be_set_and_forgotten,
	a_cancelled_caller_does_not_stop_the_computation,
	what_still_computes_is_cancelled_with_the_cache,
)

// Runs 'body' with a lookup that writes down what it computes, and returns it.
noted = [A, N](body : ((Int) -> String, () -> Array[Int]) <- (..N, #State[Array[Int]]) -> A) -> A {
	(result, _) = states.run(arrays.of[Int](), () <- (seen : #State[Array[Int]]) {
		body(
			(key : Int) -> String {
				_ = seen.update((before : Array[Int]) -> Array[Int] { arrays.append(before, arrays.of(key)) })
				"value " <> show(key)
			},
			() -> Array[Int] { seen.get() },
		)
	})
	result
}

a_value_is_computed_once = () {
	noted((lookup, computed) {
		caches.run(lookup, (cache) {
			testing.equal((cache.get(1), cache.get(1), cache.get(2), cache.get(1)), ("value 1", "value 1", "value 2", "value 1"))
			testing.equal(cache.size(), 2)
		})
		testing.equal(computed(), arrays.of(1, 2))
	})
}

callers_of_a_key_share_one_computation = () <- (clock : #Clock) {
	noted((lookup, computed) {
		started = clock.ticks()
		slow = (key : Int) {
			clock.sleep(1000)
			lookup(key)
		}
		caches.run(slow, (cache) {
			found = tasks.map(arrays.range(0, 10), (number) { cache.get(number % 2) }, 10)
			testing.equal(arrays.distinct(arrays.sort(found)), arrays.of("value 0", "value 1"))
		})
		testing.equal(arrays.sort(computed()), arrays.of(0, 1))
		testing.equal(clock.ticks() - started, 1000)
	})
}

the_key_used_longest_ago_is_dropped = () {
	noted((lookup, computed) {
		caches.run(lookup, (cache) {
			_ = (cache.get(1), cache.get(2), cache.get(1), cache.get(3))
			testing.equal(cache.size(), 2)
			// 2 was used longest ago when 3 came.
			_ = (cache.get(1), cache.get(3))
			testing.equal(computed(), arrays.of(1, 2, 3))
			_ = cache.get(2)
			testing.equal(computed(), arrays.of(1, 2, 3, 2))
		}, capacity = 2)
	})
}

a_value_expires_after_its_lifetime = () <- (clock : #Clock) {
	noted((lookup, computed) {
		caches.run(lookup, (cache) {
			_ = cache.get(1)
			clock.sleep(999)
			_ = cache.get(1)
			testing.equal(computed(), arrays.of(1))
			clock.sleep(1)
			_ = cache.get(1)
			testing.equal(computed(), arrays.of(1, 1))
		}, lifetime = #Some(time.seconds(1)))
	})
}

a_failure_is_not_kept = () {
	_ = states.run(0, () <- (calls : #State[Int]) {
		lookup = (key : Int) -> String {
			number = calls.update((before : Int) { before + 1 })
			@if(number == 1, failures.raise("busy"), "value " <> show(key))
		}
		caches.run(lookup, (cache) {
			testing.equal(testing.raises(() { cache.get(1) }), "busy")
			testing.equal(cache.size(), 0)
			testing.equal(cache.get(1), "value 1")
		})
		testing.equal(calls.get(), 2)
	})
	()
}

a_value_can_be_set_and_forgotten = () {
	noted((lookup, computed) {
		caches.run(lookup, (cache) {
			cache.set(1, "set")
			testing.equal(cache.get(1), "set")
			testing.equal(computed(), arrays.of[Int]())
			cache.invalidate(1)
			testing.equal((cache.get(1), cache.size()), ("value 1", 1))
		})
	})
}

a_cancelled_caller_does_not_stop_the_computation = () <- (clock : #Clock) {
	noted((lookup, computed) {
		started = clock.ticks()
		slow = (key : Int) {
			clock.sleep(1000)
			lookup(key)
		}
		caches.run(slow, (cache) {
			scopes.run(() {
				caller = tasks.start(() { cache.get(1) })
				clock.sleep(500)
				caller.cancel()
			})
			testing.equal(cache.get(1), "value 1")
		})
		testing.equal((computed(), clock.ticks() - started), (arrays.of(1), 1000))
	})
}

what_still_computes_is_cancelled_with_the_cache = () <- (clock : #Clock) {
	left = queues.unbounded[String]()
	forever = (key : Int) -> String {
		scopes.ensure(
			() -> String {
				clock.sleep(1000000)
				show(key)
			},
			() { left.offer("cancelled") },
		)
	}
	caches.run(forever, (cache) {
		_ = tasks.timeout(time.seconds(1), () { cache.get(1) })
		()
	})
	left.close()
	testing.equal(queues.drain(left), arrays.of("cancelled"))
}
