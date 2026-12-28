// SPDX-License-Identifier: GPL-3.0-or-later

// Tells apart values of which nothing is known.

#Box = [A](A)
#Consumer = [A]((A) -> Int)
Chain = () | (Int, Chain)

describe : (Any) -> String =
	  (number : Int) { "integer " <> show(number) }
	& (number : Float) { "float " <> show(number) }
	& (text : String) { "string " <> text }
	& (#True()) { "true" }
	& (numbers : Array[Int]) { "integers that add up to " <> show(arrays.sum(numbers)) }
	& (rows : Array[Array[String]]) { "rows of strings " <> show(rows) }
	& (items : Array[Any]) { "other array " <> show(arrays.length(items)) }
	& (#Box(number : Int)) { "box of integer " <> show(number) }
	& (#Box(value)) { "box of " <> describe(value) }
	& (#Consumer(_)) { "consumer" }
	& (chain : Chain) { "chain " <> show(chain) }
	& ((first, second)) { "pair of " <> describe(first) <> " and " <> describe(second) }
	& ((name = text : String)) { "name " <> text }
	& ((first, ..others : String)) { "strings after " <> describe(first) <> ": " <> show(others) }
	& (_) { "other" }

main = () {
	print(describe(1))
	print(describe(1.5))
	print(describe("a"))
	print(describe(#True()))
	print(describe(#False()))
	print(describe(arrays.of(1, 2, 3)))
	print(describe(arrays.of(arrays.of("a"), arrays.of("b", "c"))))
	print(describe(arrays.of(1, "a")))
	print(describe(#Box(7)))
	print(describe(#Box(#Box("x"))))
	print(describe(#Consumer((number : Int) { number })))
	print(describe(()))
	print(describe((1, ())))
	print(describe((1, (2, ()))))
	print(describe((1, "b")))
	print(describe((name = "n")))
	print(describe((0, "b", "c")))
	print(describe((0, "b", 3)))
	print(describe(print))
}
