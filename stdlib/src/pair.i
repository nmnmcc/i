//// Functions over tuples of two parts, `(a, b)`. To make a pair, write
//// `(a, b)`; to read its parts, write `p.0` and `p.1`.
////
//// Stability: stable. Since: 1.0.0.
(
	swap
	map_first
	map_second
)

/// The pair with its parts the other way round.
///
/// ```i
/// pair.swap((1, "a"))  // ("a", 1)
/// ```
swap = <A, B>(pair : (A, B)) -> (B, A) {
	(x, y) = pair
	(y, x)
}

/// Changes the first part of a pair with a function.
///
/// ```i
/// pair.map_first((1, "a"), (n) { n + 1 })  // (2, "a")
/// ```
map_first = <A, B, C, N>(of : (A, B), with : (A) <- N -> C) -> (C, B) {
	(x, y) = of
	(with(x), y)
}

/// Changes the second part of a pair with a function.
///
/// ```i
/// pair.map_second((1, "a"), (s) { s <> "b" })  // (1, "ab")
/// ```
map_second = <A, B, C, N>(of : (A, B), with : (B) <- N -> C) -> (A, C) {
	(x, y) = of
	(x, with(y))
}
