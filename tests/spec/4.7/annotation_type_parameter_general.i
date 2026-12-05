// spec: 4.6, 4.7
// expect: pass

// A value that is general enough has the written polymorphic type, and each
// use of the name has its own instance.
id : <A>(A) -> A = (x) { x }
len : <A>(List(A)) -> Int = (xs) { xs |> ([]) { 0 } & ([_, ..rest]) { 1 + len(rest) } }

main = () {
	n : Int = id(1)
	s : String = id("s")
	assert(len([n]) + len([s]) == 2)
}
