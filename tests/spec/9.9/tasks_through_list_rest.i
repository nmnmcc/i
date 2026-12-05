// spec: 9.9
// expect: pass
// An entry that reaches a function using the implicit Scheduler runs in
// task.run. Here its only path to it goes through the rest of a list.
(
	i/task
)

parts = () {
	state = task.ref(5)
	[task.update(state, (n) { (n, n) })]
}

main = () {
	xs = [0, ..parts()]
	assert(xs == [0, 5])
}
