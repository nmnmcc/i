// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(not, show) = std/core,
	std/data/strings,
	std/system/commands,
	(#Console) = std/system/console,
	(#Files) = std/system/files,
	(#Process) = std/system/process,
	std/testing,
	std/testing/cache,
)

(
	an_answer_that_changes_is_noticed,
	a_variable_that_changes_is_noticed,
	what_a_test_wrote_itself_does_not_count,
	what_a_test_adds_to_counts,
	a_file_outside_of_the_project_does_not_count,
	a_test_that_runs_a_program_runs_again,
	input_cannot_be_read_again,
	a_value_is_not_kept_as_text,
	what_is_stored_is_loaded,
	a_file_that_cannot_be_read_holds_nothing,
)

// What there is to keep of a test that runs 'body'.
kept = [N](
	body : (#Files, #Process, #Console, commands.#Commands) <- (..N) -> (),
) <- (console : #Console, files : #Files, process : #Process) -> cache.Kept {
	// Every program succeeds and writes nothing.
	succeeding = commands.fixed(
		(_, _) { commands.#Finished(status = 0, output = "", errors = "") },
		() <- (runner : commands.#Commands) { runner },
	)
	noted = cache.watched(console, files, process, succeeding, (console, files, process, runner) {
		body(files, process, console, runner)
	})
	(code = "code", steps = arrays.of((name = "a/b_test/c", milliseconds = 12)), asked = noted.asked)
}

an_answer_that_changes_is_noticed = () <- (files : #Files) {
	files.create_directory("data")
	files.write("data/one", "1")
	// 'ask' asks one question, whose answer is another one when there is another text in the file at 'path'.
	notices = (name : String, path : String, ask : (#Files) <- (#Fail[files.FileError]) -> ()) {
		testing.step(name, () {
			one = kept((files, _, _, _) { ask(files) })
			testing.equal(arrays.length(one.asked), 1)
			testing.check(cache.is_current(one), "Nothing has changed, but the test would run again.")
			files.write(path, "2")
			testing.check(not(cache.is_current(one)), "'" <> path <> "' has changed, but the test would not run again.")
			files.delete("data/two")
			files.write("data/one", "1")
			testing.check(cache.is_current(one), "'" <> path <> "' is as before, but the test would run again.")
		})
	}
	notices("a text", "data/one", (files) {
		_ = files.read("data/one")
		()
	})
	notices("bytes", "data/one", (files) {
		_ = files.read_bytes("./data/one")
		()
	})
	notices("parts", "data/one", (files) { files.read_chunks("data/../data/one", (_) { () }) })
	notices("no file", "data/two", (files) {
		_ = files.exists("data/two")
		()
	})
	notices("a directory", "data/two", (files) {
		_ = files.list("data")
		()
	})
}

a_variable_that_changes_is_noticed = () {
	one = process.fixed(arrays.of("a"), arrays.of(("NAME", "1")), () {
		kept((_, process, _, _) {
			_ = process.variable("NAME")
			_ = process.variable("OTHER")
			_ = process.arguments()
			()
		})
	})
	is_current = (arguments : Array[String], variables : Array[(String, String)]) -> Bool {
		process.fixed(arguments, variables, () { cache.is_current(one) })
	}
	testing.equal(arrays.length(one.asked), 3)
	testing.check(is_current(arrays.of("a"), arrays.of(("NAME", "1"), ("UNKNOWN", "2"))), "A variable that was not asked for counts.")
	testing.check(not(is_current(arrays.of("a"), arrays.of(("NAME", "2")))), "A variable that has changed does not count.")
	testing.check(not(is_current(arrays.of("a"), arrays.of())), "A variable that is gone does not count.")
	testing.check(not(is_current(arrays.of("a"), arrays.of(("NAME", "1"), ("OTHER", "")))), "A variable that is new does not count.")
	testing.check(not(is_current(arrays.of("b"), arrays.of(("NAME", "1")))), "An argument that has changed does not count.")
}

what_a_test_wrote_itself_does_not_count = () {
	one = kept((files, _, _, _) {
		files.create_directory("out")
		files.write("out/text", "1")
		files.write_bytes("out/bytes", files.read_bytes("out/text"))
		files.write_chunks("out/parts", (emit) { emit(files.read_bytes("out/bytes")) })
		files.delete("out/text")
		testing.check(not(files.exists("out/text")), "'out/text' is still there.")
		testing.equal(files.read("./out/parts"), "1")
	})
	testing.equal(one.asked, arrays.of())
}

what_a_test_adds_to_counts = () <- (files : #Files) {
	files.write("log", "1")
	one = kept((files, _, _, _) { files.append("log", "2") })
	testing.check(not(cache.is_current(one)), "What the file held before does not count.")
	files.write("log", "1")
	testing.check(cache.is_current(one), "The file is as before, but the test would run again.")
}

a_file_outside_of_the_project_does_not_count = () {
	one = kept((files, _, _, _) {
		_ = files.exists("/tmp/other")
		_ = files.exists("../other")
		_ = files.exists("data/../../other")
		()
	})
	testing.equal(one.asked, arrays.of())
	testing.equal(arrays.length(kept((files, _, _, _) {
		_ = files.exists("..other")
		()
	}).asked), 1)
}

a_test_that_runs_a_program_runs_again = () {
	one = kept((_, _, _, runner) {
		_ = runner.run(commands.command("date"), "")
		()
	})
	testing.check(not(cache.is_current(one)), "A test that has run a program counts as current.")
}

input_cannot_be_read_again = () {
	one = console.capture("a line\n", () {
		kept((_, _, console, _) {
			_ = console.read_line()
			()
		})
	}).value
	testing.check(not(cache.is_current(one)), "A test that has read input counts as current.")
}

// The variables of a process can be secrets, and the file is one that others may see.
a_value_is_not_kept_as_text = () <- (files : #Files) {
	process.fixed(arrays.of(), arrays.of(("TOKEN", "secret")), () {
		cache.store("obj/kept.json", maps.from_array(arrays.of(("a", kept((_, process, _, _) {
			_ = process.variable("TOKEN")
			()
		})))))
	})
	text = files.read("obj/kept.json")
	testing.contains(text, "TOKEN")
	testing.check(not(strings.contains(text, "secret")), "The value is in " <> show(text) <> ".")
}

what_is_stored_is_loaded = () {
	one = kept((files, process, console, _) {
		_ = files.exists("a")
		_ = files.list(".")
		_ = process.variable("NAME")
		_ = process.arguments()
		_ = console.read_all()
		()
	})
	stored = maps.from_array(arrays.of(("a/b_test/c", one), ("a/b_test/d", (..one, asked = arrays.of()))))
	cache.store("obj/test/kept.json", stored)
	testing.equal(cache.load("obj/test/kept.json"), stored)
}

a_file_that_cannot_be_read_holds_nothing = () <- (files : #Files) {
	testing.equal(cache.load("none.json"), maps.empty())
	files.write("other.json", "{\"a\": 1}")
	testing.equal(cache.load("other.json"), maps.empty())
	files.write("half.json", "{\"a\"")
	testing.equal(cache.load("half.json"), maps.empty())
}
