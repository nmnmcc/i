// spec: 4.1, 4.8
// expect: pass
(
	main
)
map = <A, B>(xs : List(A), f : (A) -> B) -> List(B) {
	xs |> ([]) { [] } & ([x, ..rest]) { [f(x), ..map(rest, f)] }
}

main = () {
	assert(map([], (x) { x.name }) == [])
	()
}
