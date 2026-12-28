// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Done, #Wait) = std/concurrency/coroutines,
	(if) = std/core,
	std/data/strings,
	(raise) = std/failures,
	std/testing,
)

(
	values_are_collected,
	a_function_pauses_and_goes_on,
	every_pause_is_answered,
	a_pause_can_be_deep,
	a_failure_passes_a_coroutine,
	a_continuation_is_resumed_once,
	a_function_pauses_only_inside,
	many_coroutines_pause,
)

values_are_collected = () {
	found = coroutines.collect((emit : (Int) -> ()) {
		emit(1)
		arrays.each(arrays.of(2, 3), emit)
	})
	testing.equal(found, arrays.of(1, 2, 3))
	testing.equal(coroutines.collect((_ : (Int) -> ()) { () }), arrays.of())
}

sum_of_two = (pause : (String) -> Int) -> Int { pause("first") + pause("second") }

a_function_pauses_and_goes_on = () {
	coroutines.start(sum_of_two)
	|> (#Done(_)) { testing.fail("It has not paused.") }
	 & (#Wait(asked, resume)) {
		testing.equal(asked, "first")
		resume(1)
		|> (#Done(_)) { testing.fail("It has not paused again.") }
		 & (#Wait(asked, resume)) {
			testing.equal(asked, "second")
			resume(2)
			|> (#Done(sum)) { testing.equal(sum, 3) }
			 & (#Wait(..)) { testing.fail("It has paused a third time.") }
		 }
	 }
}

every_pause_is_answered = () {
	lengths = coroutines.drive(coroutines.start(sum_of_two), strings.length)
	testing.equal(lengths, 11)
	testing.equal(coroutines.drive(coroutines.start((_ : (Int) -> Int) { "at once" }), (n) { n }), "at once")
}

a_pause_can_be_deep = () {
	down = (depth : Int, pause : (Int) -> Int) -> Int {
		@if(depth == 0, pause(0), down(depth - 1, pause) + 1)
	}
	testing.equal(coroutines.drive(coroutines.start((pause : (Int) -> Int) { down(1000, pause) }), (_) { 5 }), 1005)
}

a_failure_passes_a_coroutine = () {
	raised = testing.raises(() {
		coroutines.drive(coroutines.start((pause : (Int) -> Int) -> Int {
			raise("after " <> strings.repeat("x", pause(1)))
		}), (n) { n + 1 })
	})
	testing.equal(raised, "after xx")
}

a_continuation_is_resumed_once = () {
	message = testing.panics(() {
		coroutines.start(sum_of_two)
		|> (#Wait(_, resume)) {
			_ = resume(1)
			_ = resume(1)
			()
		}
		 & (#Done(_)) { testing.fail("It has not paused.") }
	})
	testing.equal(message, "coroutines.start: a continuation can be resumed only once.")
}

a_function_pauses_only_inside = () {
	escaped = coroutines.start((pause : (Int) -> Int) -> (Int) -> Int { pause })
	message = testing.panics(() {
		escaped
		|> (#Done(pause)) { pause(1) }
		 & (#Wait(..)) { testing.fail("It has paused.") }
	})
	testing.equal(message, "coroutines.start: 'pause' was called outside its coroutine.")
}

many_coroutines_pause = () {
	counted = (pause : (Int) -> Int) -> Int { arrays.fold(arrays.range(0, 100), 0, (total, n) { total + pause(n) }) }
	sums = arrays.init(100, (_ : Int) { coroutines.drive(coroutines.start(counted), (n) { n }) })
	testing.equal(arrays.sum(sums), 495000)
}
