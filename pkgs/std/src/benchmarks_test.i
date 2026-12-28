// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What the library costs: 'i test pkgs/std --bench --filter benchmarks_test' measures it.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/queues,
	std/concurrency/tasks,
	(if, show) = std/core,
	std/data/json,
	std/data/schemas,
	std/data/strings,
	std/system/random,
	std/testing,
)

(
	the_cost_of_calls,
	the_cost_of_arrays_of_numbers,
	the_cost_of_maps_of_numbers,
	the_cost_of_texts,
	the_cost_of_documents,
	the_cost_of_many_tasks,
)

the_cost_of_calls = () {
	testing.benchmark("nothing", () { 0 })
	testing.benchmark("fib(20), which calls itself 21,891 times", () { fib(20) })
}

fib = (n : Int) -> Int { @if(n < 2, n, fib(n - 1) + fib(n - 2)) }

the_cost_of_arrays_of_numbers = () {
	numbers = random.shuffle(arrays.range(0, 1000))
	testing.benchmark("map 1,000", () { arrays.map(numbers, (n) { n + 1 }) })
	testing.benchmark("filter 1,000", () { arrays.filter(numbers, (n) { n % 2 == 0 }) })
	testing.benchmark("fold 1,000", () { arrays.fold(numbers, 0, (sum, n) { sum + n }) })
	testing.benchmark("sort 1,000", () { arrays.sort(numbers) })
}

the_cost_of_maps_of_numbers = () {
	pairs = arrays.map(random.shuffle(arrays.range(0, 1000)), (n) { (n, n) })
	map = maps.from_array(pairs)
	testing.benchmark("from_array 1,000", () { maps.from_array(pairs) })
	testing.benchmark("get of 1,000", () { maps.get(map, 700) })
	testing.benchmark("insert into 1,000", () { maps.insert(map, 700, 1) })
}

the_cost_of_texts = () {
	numbers = arrays.range(0, 100)
	words = arrays.repeat("ab", 100)
	line = strings.join(arrays.map(numbers, show), ",")
	testing.benchmark("split into 100", () { strings.split(line, ",") })
	testing.benchmark("join 100", () { strings.join(words, ",") })
	testing.benchmark("show 100 numbers", () { show(numbers) })
}

the_cost_of_documents = () {
	row = @schemas.of((id = schemas.int, name = schemas.string, tags = schemas.array(schemas.string)))
	rows = arrays.init(100, (n) { (id = n, name = "name " <> show(n), tags = arrays.of("a", "b")) })
	text = schemas.stringify(schemas.array(row), rows)
	testing.benchmark("read 100 rows of JSON", () { json.parse(text) })
	testing.benchmark("read 100 rows with a schema", () { schemas.parse(schemas.array(row), text) })
	testing.benchmark("write 100 rows with a schema", () { schemas.stringify(schemas.array(row), rows) })
}

the_cost_of_many_tasks = () {
	numbers = arrays.range(0, 1000)
	testing.benchmark("start a task and wait for it", () { tasks.replicate(1, () { 0 }) })
	testing.benchmark("1,000 tasks", () { tasks.map(numbers, (n) { n }, concurrency = 1000) })
	testing.benchmark("a queue of 1,000 between two tasks", () {
		queue = queues.bounded[Int](100)
		tasks.both(
			() { arrays.each(numbers, queue.offer) },
			() {
				arrays.each(numbers, (_) {
					_ = queue.take()
					()
				})
			},
		)
	})
}
