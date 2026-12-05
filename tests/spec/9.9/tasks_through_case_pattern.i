// spec: 9.9
// expect: pass
// An entry that reaches a function using the implicit Scheduler runs in
// task.run. Here its only path to it goes through a pattern of a case.
(
	i/task
)

width = () {
	state = task.ref(4)
	task.update(state, (n) { (n, n) })
}

main = () {
	<<3:u4>> |>
		(<<x:u(width())>>) { assert(x == 3) }
		& (_) { panic("no match") }
}
