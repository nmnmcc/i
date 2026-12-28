// SPDX-License-Identifier: GPL-3.0-or-later

// Tells apart the values of unions, intersections, and differences.

Word = Any & String

length = (_ : (..Int)) { "numbers" } & (_ : (..Int | String)) { "mixed" }
elements = (_ : Array[Int]) { "numbers" } & (_ : Array[Int | String]) { "mixed" }
held = (_ : #Some[Int - 0]) { "a number" } & (_ : #Some[Int]) { "zero" } & (_ : #Some[String]) { "text" }
divided = (n : Int - 0) { 100 / n } & (0) { 0 }
other = (value : Any - Int - "a") { show(value) } & (_ : Int) { "number" } & (_ : "a") { "letter" }
either = [A](value : A | #None) -> A | Int { value |> (#None()) { 7 } & (present) { present } }
narrow = (value : #Some[Int | String] - #Some[Int]) { value }
both = (value : Any) { value |> (word : Word - "") { word } & (_) { "no word" } }

pairs = (value : (Int | String, Int) - (Int, 0)) {
	value |> ((0, n)) { "0 and " <> show(n) } & ((n : Int, _)) { show(n) } & ((text, _)) { text }
}

size : (Int) -> Int & (String | #None) -> String = (n : Int) { n } & (#None()) { "nothing" } & (text) { text }

main = () {
	print(length((1, 2)) <> ", " <> length((1, "2")) <> ", " <> length(()))
	print(elements(arrays.of(1, 2)) <> ", " <> elements(arrays.of(1, "2")))
	print(held(#Some(1)) <> ", " <> held(#Some(0)) <> ", " <> held(#Some("0")))
	print(show((divided(5), divided(0))))
	print(other(1) <> ", " <> other("a") <> ", " <> other("b") <> ", " <> other((1, 2)))
	print(show((either(#None()), either("x"))))
	print(show(narrow(#Some("x"))))
	print(both("word") <> ", " <> both("") <> ", " <> both(1))
	print(pairs((0, 1)) <> ", " <> pairs((2, 1)) <> ", " <> pairs(("three", 0)))
	print(show((size(3), size("three"), size(#None()))))
}
