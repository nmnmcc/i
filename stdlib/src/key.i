//// Typed keys for heterogeneous immutable values.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#32-language-support-and-native-effects--lane-a.
(
	new
	wrap
	unwrap
	Lookup(..)
)

Found(A) = (A)

Missing = ()
Lookup(A) = Found(A) | Missing
/// Makes a fresh identity key. A key's answer type is invariant.
@runtime("ilang:key", "new")
new : <A>() -> Key(A)

/// Marks a value with its key.
@runtime("ilang:key", "wrap")
wrap : <A>(Key(A), A) -> Keyed

@runtime("ilang:key", "read")
read : <A>(Key(A), Keyed) -> Result(A, ())

/// Reads only a value marked by this same key.
unwrap = <A>(k : Key(A), x : Keyed) -> Lookup(A) {
	read(k, x) |> (Ok(v)) { Found(v) } & (Error(_)) { Missing() }
}
