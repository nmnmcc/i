// SPDX-License-Identifier: GPL-3.0-or-later
// Tells apart values of which nothing is known.

#Box = [A](A)
#Consumer = [A]((A) -> Int)
Chain = () | (Int, Chain)

describe : (Any) -> String =
	  (n : Int) { "integer " <> show(n) }
	& (f : Float) { "float " <> show(f) }
	& (s : String) { "string " <> s }
	& (#True()) { "true" }
	& (xs : Array[Int]) { "integers that add up to " <> show(arrays.sum(xs)) }
	& (xs : Array[Array[String]]) { "rows of strings " <> show(xs) }
	& (xs : Array[Any]) { "other array " <> show(arrays.length(xs)) }
	& (#Box(n : Int)) { "box of integer " <> show(n) }
	& (#Box(v)) { "box of " <> describe(v) }
	& (#Consumer(_)) { "consumer" }
	& (c : Chain) { "chain " <> show(c) }
	& ((first, second)) { "pair of " <> describe(first) <> " and " <> describe(second) }
	& ((name = n : String)) { "name " <> n }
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
	print(describe(#Consumer((n : Int) { n })))
	print(describe(()))
	print(describe((1, ())))
	print(describe((1, (2, ()))))
	print(describe((1, "b")))
	print(describe((name = "n")))
	print(describe((0, "b", "c")))
	print(describe((0, "b", 3)))
	print(describe(print))
}
