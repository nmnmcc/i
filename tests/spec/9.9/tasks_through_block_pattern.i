// spec: 9.9
// expect: pass
// An entry that reaches a function using the implicit Scheduler runs in
// task.run. Here its only path to it goes through the pattern of a binding in a block.
(
	i/task
)

width = () {
	state = task.ref(4)
	task.update(state, (n) { (n, n) })
}

main = () {
	<<x:u(width())>> = <<3:u4>>
	assert(x == 3)
}
