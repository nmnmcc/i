// SPDX-License-Identifier: GPL-3.0-or-later

// Tasks use the same values, states and queues on as many processors as I_PROCESSORS says.
(
	std/concurrency/queues,
	std/concurrency/states,
	std/concurrency/tasks,
)

// compute comes back once two tasks compute at the same time, and wait once six wait in C.
compute : () -> Bool = @extern("processors_compute")
wait : () -> Bool = @extern("processors_wait")

Entry = (value = Int, read = () -> Int)

// Makes a cell that keeps a function that keeps the cell, and that another task changes.
knot = (value : Int) -> Int {
	initial : Entry = (value = 0, read = () { 0 })
	states.cell(initial, (get, put, _) {
		_ = tasks.both(() { put((value = value, read = () { get().value })) }, () { () })
		get().read()
	})
}

// The sum of what eight tasks pass to eight others.
passed = (count : Int) -> Int {
	queue = queues.bounded[#Map[Int, String]](16)
	(_, sums) = tasks.both(
		() {
			_ = tasks.replicate(8, () { arrays.each(arrays.range(0, count), (n) { queue.offer(maps.from_array(arrays.of((n, show(n))))) }) })
			queue.close()
		},
		() { tasks.replicate(8, () { arrays.sum(arrays.map(queues.drain(queue), (m) { arrays.sum(maps.keys(m)) })) }) },
	)
	arrays.sum(sums)
}

main = () <- (process : #Process) {
	tree = arrays.fold(arrays.range(0, 2000), maps.empty[Int, String](), (m, n) { maps.insert(m, n, show(n)) })
	lengths = tasks.map(arrays.range(0, 64), (n) { strings.length(strings.concat(maps.values(maps.insert(tree, n, "")))) })
	print(show((arrays.sum(lengths), maps.size(tree))))
	(_, total) = states.run(0, () <- (count : states.#State[Int]) {
		tasks.map(arrays.range(0, 32), (_) {
			arrays.each(arrays.range(0, 2000), (_) {
				_ = count.update((n) { n + 1 })
				()
			})
		})
	})
	print(show(total))
	print(show(passed(1000)))
	print(show(arrays.sum(tasks.map(arrays.range(0, 3000), knot))))
	alone = process.variable("I_PROCESSORS") == #Some("1")
	print(show(alone || arrays.all(tasks.replicate(2, compute), (met) { met })))
	print(show(alone || arrays.all(tasks.replicate(6, wait), (met) { met })))
}
