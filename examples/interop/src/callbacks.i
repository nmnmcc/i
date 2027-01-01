// SPDX-License-Identifier: GPL-3.0-or-later

// A callback receives the services of the code that calls it.

(
	#Counter(..),
	quadruple,
	sum,
	repeat,
	greet,
	pick,
	status,
	shout,
	clamped,
	page,
)

// #Counter numbers messages.
#Counter = (
	// next returns the number of the next message.
	next = () -> Int,
)

twice = (n : Int) -> Int { n * 2 }

// C code can also call generic functions and functions that need services.

first = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] { arrays.find(items, wanted) }

stamp = (message : String) <- (counter : #Counter) -> String { show(counter.next()) <> " " <> message }

apply_twice : ((Int) -> Int, Int) -> Int = @extern("sample_twice", pure = #True())
// repeat calls 'action' for each number from 0 to 'count' minus one, in order.
repeat : [N](Int, (Int) <- (..N) -> ()) <- (..N) -> () = @extern("sample_repeat", pure = #True())
call : [A, B, N]((A) <- (..N) -> B, A) <- (..N) -> B = @extern("sample_call", pure = #True())

// quadruple returns four times the number.
quadruple = (n : Int) -> Int { apply_twice(twice, n) }

// sum returns the sum of the items.
sum = (items : Array[Int]) -> Int { arrays.sum(items) }

// greet returns a greeting for 'name'.
greet = (name : String) -> String { "Hello, " <> name <> "!" }

// pick returns the first word that has more than three characters.
pick = () -> Option[String] { first(arrays.of("one", "three"), (word) { strings.length(word) > 3 }) }

// status returns the message that says that the program has started, with its number.
status = () <- (_ : #Counter) -> String { call(stamp, "started") }

// shout returns 'text' in capitals.
shout = (text : String) -> String { call(strings.to_upper, text) }

// clamped returns four times the number, kept between 0 and 100.
clamped = (n : Int) -> Int { math.clamp(quadruple(n), 0, 100) }

// page is a page of HTML.
page = "<h1>Hello</h1>\n"
