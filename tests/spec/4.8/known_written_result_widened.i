// spec: 4.7, 4.8, 6.12
// expect: compile-error E0501

// Inside its group, `f` is known from what is written: `(A, Int) -> A`. But
// inference may give `A` in the result more values (§4.7): here `f` also
// gives `1`. So the call `f("s", 0)` has no known type from `A`, and the
// selection of `choose` takes both branches. The result may be `"int"`, and
// `n + 1` is a type error. Before, the call was known to be `"s"`, only the
// `String` branch was taken, and `n + 1` trapped at run time.
choose = (n : Int) { "int" } & (s : String) { 0 }
f = <A>(x : A, d : Int) -> A {
	d |> (0) { 1 } & (_) {
		n = choose(f("s", 0))
		assert(n + 1 == 1)
		x
	}
}
main = () {
	assert(f(5, 1) == 5)
}
