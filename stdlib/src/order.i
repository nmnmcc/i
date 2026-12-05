//// The result of comparing two values, and functions to work with it.
////
//// Compare functions in `std` have the type `(a, a) -> Order`, for example
//// `int.compare` and `string.compare`. `list.sort` takes such a function.
////
//// Stability: stable. Since: 1.0.0.
(
	Order(..)
	negate
	reverse
	to_int
	compare
	max
	min
	break_tie
	is_less
	is_equal
	is_greater
)

Less = ()
Equal = ()
Greater = ()
/// The result of a comparison: the first value is `Less` than, `Equal` to,
/// or `Greater` than the second.
Order = Less | Equal | Greater

/// Turns `Less` into `Greater` and `Greater` into `Less`. `Equal` stays.
///
/// ```i
/// order.negate(order.Less())  // Greater
/// ```
negate = (order : Order) -> Order {
	order |>
		(Less()) { Greater() }
		& (Equal()) { Equal() }
		& (Greater()) { Less() }
}

/// Gives a compare function that orders values the other way round.
///
/// ```i
/// list.sort([1, 3, 2], order.reverse(int.compare))  // [3, 2, 1]
/// ```
reverse = <A, N>(orderer : (A, A) <- N -> Order) -> (A, A) <- N -> Order {
	(a, b) { orderer(b, a) }
}

/// `-1` for `Less`, `0` for `Equal`, and `1` for `Greater`.
to_int = (order : Order) -> Int {
	order |> (Less()) { -1 } & (Equal()) { 0 } & (Greater()) { 1 }
}

/// Compares two orders, with `Less < Equal < Greater`.
compare = (a : Order, with : Order) -> Order {
	x = to_int(a)
	y = to_int(with)
	{ x == y } |>
		(True()) { Equal() }
		& (False()) {
			{ x < y } |> (True()) { Less() } & (False()) { Greater() }
		}
}

/// The greater of two orders, with `Less < Equal < Greater`.
max = (a : Order, b : Order) -> Order {
	compare(a, b) |> (Less()) { b } & (_) { a }
}

/// The smaller of two orders, with `Less < Equal < Greater`.
min = (a : Order, b : Order) -> Order {
	compare(a, b) |> (Greater()) { b } & (_) { a }
}

/// Puts comparisons together: compare by the first key, and break ties by
/// the second. It gives `order` when it is not `Equal`. For `Equal`, it is
/// `next`, or the value of `make()`. `make` is called only for `Equal`, and
/// only once, so the second comparison is done only when it is needed.
///
/// ```i
/// order.break_tie(int.compare(1, 1), next = order.Less())  // Less
/// order.break_tie(int.compare(1, 2), next = order.Greater())  // Less
/// order.break_tie(int.compare(1, 1), make = () { string.compare("a", "b") })  // Less
/// ```
break_tie =
	(order : Order, next = next : Order) -> Order {
		order |> (Equal()) { next } & (_) { order }
	}
	& <N>(order : Order, make = make : () <- N -> Order) -> Order {
		order |> (Equal()) { make() } & (_) { order }
	}

/// `True` for `Less`.
is_less = (order : Order) -> Bool { order == Less() }

/// `True` for `Equal`.
is_equal = (order : Order) -> Bool { order == Equal() }

/// `True` for `Greater`.
is_greater = (order : Order) -> Bool { order == Greater() }
