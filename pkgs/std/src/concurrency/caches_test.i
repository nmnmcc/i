// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/caches,
	std/concurrency/queues,
	std/concurrency/scopes,
	(#State) = std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	std/failures,
	(#Some) = std/options,
	(#Clock) = std/system/clock,
	std/system/time,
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
	a_computation_has_what_the_cache_has_not_what_its_caller_has,
	a_computation_that_was_cancelled_is_forgotten,
	an_entry_that_computes_is_not_dropped,
	a_lifetime_is_measured_by_ticks,
	a_cache_computes_nothing_after_its_run,
)

// A service of the caller is inherited when a task starts. Changing it inside a call is local to the call.
#Mark = (active = Bool)

is_marked = () <- (mark : #Mark) -> Bool { mark.active }

marked = [A, N](body : () <- (..N, #Mark) -> A) -> A { body() <- (#Mark(active = #True())) }

unmarked = [A, N](body : () <- (..N, #Mark) -> A) -> A { body() <- (#Mark(active = #False())) }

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
			testing.equal(
				(cache.get(1), cache.get(1), cache.get(2), cache.get(1)),
				("value 1", "value 1", "value 2", "value 1"),
			)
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
			found = tasks.map(arrays.range(0, 10), (number) { cache.get(number % 2) }, concurrency = 10)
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

a_computation_has_what_the_cache_has_not_what_its_caller_has = () {
	unmarked(() {
		caches.run((_ : Int) { is_marked() }, (cache) {
			marked(() {
				testing.check(is_marked(), "The caller of the cache is not marked.")
				testing.check(not(cache.get(1)), "The computation has what the caller of the cache has.")
			})
		})
	})
}

a_computation_that_was_cancelled_is_forgotten = () <- (clock : #Clock) {
	scopes.run(() {
		prefetch = tasks.start(() -> String {
			clock.sleep(1000)
			"fetched"
		})
		(_, _) = states.run(0, () <- (calls : #State[Int]) {
			lookup = (_ : Int) -> String {
				number = calls.update((before : Int) { before + 1 })
				@if(number == 1, prefetch.join(), "computed")
			}
			caches.run(lookup, (cache) {
				caller = tasks.start(() { cache.get(1) })
				clock.sleep(100)
				prefetch.cancel()
				testing.equal(caller.await(), tasks.#Cancelled())
				testing.equal(cache.size(), 0)
				testing.equal(cache.get(1), "computed")
			})
		})
		()
	})
}

an_entry_that_computes_is_not_dropped = () <- (clock : #Clock) {
	noted((lookup, computed) {
		slow = (key : Int) {
			clock.sleep(1000)
			lookup(key)
		}
		caches.run(slow, (cache) {
			scopes.run(() {
				first = tasks.start(() { cache.get(1) })
				clock.sleep(100)
				second = tasks.start(() { cache.get(2) })
				clock.sleep(100)
				testing.equal((cache.get(1), first.join(), second.join()), ("value 1", "value 1", "value 2"))
			})
			// Both are computed now, and only the one that was used last is kept.
			testing.equal(cache.size(), 1)
		}, capacity = 1)
		testing.equal(arrays.sort(computed()), arrays.of(1, 2))
	})
}

a_lifetime_is_measured_by_ticks = () <- (clock : #Clock) {
	// The time of day of this clock stands still, as if it were set back again and again.
	set_back = #Clock(..clock, now = () { 0 })
	noted((lookup, computed) {
		caches.run(lookup, (cache) {
			_ = cache.get(1)
			clock.sleep(1000)
			_ = cache.get(1)
			()
		}, lifetime = #Some(time.seconds(1))) <- (set_back)
		testing.equal(computed(), arrays.of(1, 1))
	})
}

a_cache_computes_nothing_after_its_run = () {
	kept = caches.run((key : Int) { show(key) }, (cache) { cache })
	testing.equal(testing.panics(() { kept.get(1) }), "caches.get: the cache is used after 'run' has returned.")
}
