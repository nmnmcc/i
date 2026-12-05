// spec: 9.9
// expect: pass
// An entry that reaches a function using the implicit Scheduler runs in
// task.run. Here its only path to it goes through the size of a bit array segment.
(
	i/core
	i/task
)

width = () {
	state = task.ref(4)
	task.update(state, (n) { (n, n) })
}

main = () {
	x = <<3:u(width())>>
	assert(core.bit_size(x) == 4)
}
