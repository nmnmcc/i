//// Functions for the built-in type `Bool = True | False`.
////
//// To put two bools together, use the operators `&&` and `||`: they work
//// out the right side only when it is needed. A branch (`b |> (True()) { … }
//// & (False()) { … }`) takes the place of a guard function.
////
//// Stability: stable. Since: 1.0.0.
(
	i/core
	order = (Order, Less, Equal, Greater) = i/order
)

(
	not
	xor
	xnor
	to_string
	to_int
	compare
)

/// `False` for `True`, and `True` for `False`.
///
/// ```i
/// bool.not(True())  // False
/// ```
not = (a : Bool) -> Bool { core.not(a) }

/// `True` when exactly one is `True`.
///
/// ```i
/// bool.xor(True(), False())  // True
/// ```
xor = (a : Bool, b : Bool) -> Bool { a != b }

/// `True` when both are the same.
///
/// ```i
/// bool.xnor(False(), False())  // True
/// ```
xnor = (a : Bool, b : Bool) -> Bool { a == b }

/// `"True"` or `"False"`.
///
/// ```i
/// bool.to_string(True())  // "True"
/// ```
to_string = (bool : Bool) -> String {
	bool |> (True()) { "True" } & (False()) { "False" }
}

/// `1` for `True` and `0` for `False`.
///
/// ```i
/// bool.to_int(False())  // 0
/// ```
to_int = (bool : Bool) -> Int { bool |> (True()) { 1 } & (False()) { 0 } }

/// Compares two bools, with `False < True`.
///
/// ```i
/// bool.compare(False(), True())  // Less
/// ```
compare = (a : Bool, with : Bool) -> Order {
	(a, with) |>
		((True(), False())) { Greater() }
		& ((False(), True())) { Less() }
		& (_) { Equal() }
}
