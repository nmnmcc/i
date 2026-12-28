// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
	(#Clock) = std/system/clock,
	(#Files, #IoFailed, #NotFound) = std/system/files,
	std/system/time,
	std/testing,
)

(
	a_file_keeps_what_is_written,
	a_file_is_text_or_bytes,
	a_file_that_is_not_there_is_a_failure,
	a_directory_is_not_a_file,
	a_directory_lists_what_is_in_it,
	a_file_is_read_and_written_in_parts,
	the_files_that_are_left_are_the_result,
	lines_are_read_without_their_breaks,
	files_are_copied_and_moved,
	what_is_at_a_path_is_described,
	a_directory_is_removed_with_what_it_contains,
	a_temporary_directory_lasts_as_long_as_its_scope,
	changes_are_reported_until_the_scope_ends,
	a_read_only_file_is_removed,
)

a_file_keeps_what_is_written = () <- (files : #Files) {
	files.create_directory("notes")
	files.write("notes/a.txt", "one\n")
	files.append("notes/a.txt", "two")
	testing.equal(files.read("notes/a.txt"), "one\ntwo")
	files.write("notes/a.txt", "")
	testing.equal(files.read("notes/a.txt"), "")
	files.append("new.txt", "made")
	testing.equal(files.read("new.txt"), "made")
}

a_file_is_text_or_bytes = () <- (files : #Files) {
	files.write("a", "é")
	testing.equal(files.read_bytes("a"), bytes.from_array(arrays.of(195, 169)))
	files.write_bytes("b", bytes.from_array(arrays.of(104, 255)))
	files.append("b", "i")
	testing.equal(files.read("b"), "h�i")
}

a_file_that_is_not_there_is_a_failure = () <- (files : #Files) {
	testing.equal(testing.raises(() { files.read("gone") }), #NotFound(path = "gone"))
	testing.equal(testing.raises(() { files.read_bytes("gone") }), #NotFound(path = "gone"))
	testing.equal(testing.raises(() { files.list("gone") }), #NotFound(path = "gone"))
	files.delete("gone")
}

a_directory_is_not_a_file = () <- (files : #Files) {
	files.create_directory("notes")
	files.write("a", "")
	refused = #IoFailed(path = "notes", message = "'notes' is a directory.")
	testing.equal(testing.raises(() { files.read("notes") }), refused)
	testing.equal(testing.raises(() { files.write("notes", "") }), refused)
	testing.equal(testing.raises(() { files.list("a") }), #IoFailed(path = "a", message = "'a' is not a directory."))
}

a_directory_lists_what_is_in_it = () <- (files : #Files) {
	files.create_directory("src/a")
	files.write("src/b.i", "")
	files.write("src/a/deep.i", "")
	files.write("srcs", "")
	testing.equal(files.list("src"), arrays.of("a", "b.i"))
	testing.equal(files.list("."), arrays.of("src", "srcs"))
	testing.check(files.exists("src/b.i"), "'src/b.i' is not a file.")
	testing.check(not(files.exists("src")), "The directory 'src' counts as a file.")
	files.delete("src/b.i")
	files.delete("src/a/deep.i")
	testing.equal((files.list("src"), files.list("src/a")), (arrays.of("a"), arrays.of()))
}

a_file_is_read_and_written_in_parts = () <- (files : #Files) {
	files.write_chunks("a", (write) {
		write(encoding.to_utf8("ab"))
		write(encoding.to_utf8("cd"))
	})
	testing.equal(files.read("a"), "abcd")
	parts = coroutines.collect((emit : (bytes.Bytes) -> ()) { files.read_chunks("a", emit) })
	testing.equal(bytes.concat(parts), encoding.to_utf8("abcd"))
	files.write_chunks("empty", (_) { () })
	files.read_chunks("empty", (_) { testing.fail("A part of an empty file was passed.") })
}

the_files_that_are_left_are_the_result = () {
	kept = files.memory(arrays.of(("b", "2"), ("a", "1")), () <- (files : #Files) {
		files.write("c", "3")
		files.delete("b")
		files.read("a")
	})
	testing.equal(kept, (value = "1", files = arrays.of(("a", "1"), ("c", "3"))))
}

// Runs 'body' with a new directory in memory, and then with one of the computer.
on_both = (body : (String) <- (#Clock, #Files, #Scope, #Fail[files.FileError | String]) -> ()) <- (files : #Files, _ : #Clock) {
	files.create_directory("work")
	scopes.run(() { body("work") })
	testing.real(() <- (files : #Files, _ : #Clock) {
		scopes.run(() { body(files.temporary_directory()) })
	})
}

lines_are_read_without_their_breaks = () {
	on_both((directory) <- (files : #Files) {
		path = directory <> "/lines"
		lines = () { coroutines.collect((emit : (String) -> ()) { files.read_lines(path, emit) }) }
		files.write(path, "\u{feff}a\r\nb\n\nc")
		testing.equal(lines(), arrays.of("a", "b", "", "c"))
		long = strings.repeat("x", 200000)
		files.write(path, long <> "\n")
		testing.equal(lines(), arrays.of(long))
		files.write(path, "")
		testing.equal(lines(), arrays.of())
		testing.equal(
			testing.raises(() { files.read_lines(directory <> "/gone", (_) { () }) }),
			#NotFound(path = directory <> "/gone"),
		)
	})
}

files_are_copied_and_moved = () {
	on_both((directory) <- (files : #Files) {
		child = (name : String) { directory <> "/" <> name }
		directory_failure = (path : String) { #IoFailed(path = path, message = "'" <> path <> "' is a directory.") }
		files.write(child("a"), "one")
		files.write(child("b"), "two")
		files.copy(child("a"), child("b"))
		testing.equal((files.read(child("a")), files.read(child("b"))), ("one", "one"))
		files.rename(child("b"), child("c"))
		testing.check(not(files.exists(child("b"))), "The file that was renamed is still there.")
		testing.equal(files.read(child("c")), "one")
		files.create_directory(child("d/inner"))
		files.write(child("d/inner/e"), "deep")
		files.rename(child("d"), child("f"))
		testing.equal(files.read(child("f/inner/e")), "deep")
		testing.equal(testing.raises(() { files.copy(child("f"), child("g")) }), directory_failure(child("f")))
		testing.equal(testing.raises(() { files.rename(child("a"), child("f")) }), directory_failure(child("f")))
		files.create_directory(child("h"))
		testing.equal(
			testing.raises(() { files.rename(child("f"), child("h")) }),
			#IoFailed(path = child("h"), message = "'" <> child("h") <> "' exists."),
		)
		testing.equal(testing.raises(() { files.copy(child("gone"), child("g")) }), #NotFound(path = child("gone")))
		testing.equal(testing.raises(() { files.rename(child("gone"), child("g")) }), #NotFound(path = child("gone")))
		testing.equal(files.list(directory), arrays.of("a", "c", "f", "h"))
	})
}

what_is_at_a_path_is_described = () {
	on_both((directory) <- (files : #Files) {
		file = directory <> "/a"
		files.write(file, "abc")
		first = files.stat(file)
		testing.equal((first.is_directory, first.size), (#False(), 3))
		testing.check(files.stat(directory).is_directory, "'" <> directory <> "' is not a directory.")
		files.append(file, "é")
		second = files.stat(file)
		testing.equal(second.size, 5)
		testing.check(
			second.modified.milliseconds >= first.modified.milliseconds,
			"The later change, " <> show(second.modified) <> ", is before " <> show(first.modified) <> ".",
		)
		testing.equal(testing.raises(() { files.stat(directory <> "/gone") }), #NotFound(path = directory <> "/gone"))
	})
}

a_directory_is_removed_with_what_it_contains = () {
	on_both((directory) <- (files : #Files) {
		files.create_directory(directory <> "/a/b")
		files.write(directory <> "/a/b/c", "")
		files.delete_all(directory <> "/a")
		testing.equal(files.list(directory), arrays.of())
		files.delete_all(directory <> "/gone")
		message = "'.' is not removed: it is a root, or the current directory, or one above it."
		testing.equal(testing.raises(() { files.delete_all(".") }), #IoFailed(path = ".", message = message))
	})
}

a_temporary_directory_lasts_as_long_as_its_scope = () <- (_ : #Files) {
	check = () <- (files : #Files) {
		path = scopes.run(() {
			made = files.temporary_directory()
			files.write(made <> "/a", "x")
			made
		})
		testing.equal(testing.raises(() { files.stat(path) }), #NotFound(path = path))
	}
	check()
	testing.real(check)
}

changes_are_reported_until_the_scope_ends = () <- (files : #Files) {
	on_both((directory) <- (files : #Files) {
		changes = files.watch(directory)
		file = directory <> "/a"
		files.write(file, "x")
		files.delete(file)
		tasks.timeout(time.seconds(30), () { until(changes, files.#Removed(file), arrays.of()) })
		|> (#Some(reported)) {
			testing.check(arrays.contains(reported, files.#Created(file)), "The creation is not among " <> show(reported) <> ".")
		}
		 & (#None()) { testing.fail("No removal was reported within 30 seconds.") }
	})
	closed = scopes.run(() { files.watch("work") })
	testing.equal(closed.take(), #None())
}

// The changes up to the one that is awaited.
until = (changes : queues.#Queue[files.Change], last : files.Change, seen : Array[files.Change]) -> Array[files.Change] {
	changes.take()
	|> (#Some(change)) {
		reported = arrays.append(seen, arrays.of(change))
		@if(change == last, reported, until(changes, last, reported))
	}
	 & (#None()) { seen }
}

--- csharp
public static void Protect(string path) => System.IO.File.SetAttributes(path, System.IO.FileAttributes.ReadOnly);

--- i
// Windows removes no read-only file unless its protection is taken away first, which both operations do, as in Go.
a_read_only_file_is_removed = () <- (_ : #Foreign) {
	testing.real(() <- (files : #Files, _ : #Clock) {
		scopes.run(() {
			directory = files.temporary_directory()
			files.write(directory <> "/one", "x")
			protect(directory <> "/one")
			files.delete(directory <> "/one")
			testing.equal(files.exists(directory <> "/one"), #False())
			files.create_directory(directory <> "/tree/deep")
			files.write(directory <> "/tree/deep/two", "x")
			protect(directory <> "/tree/deep/two")
			files.delete_all(directory <> "/tree")
			testing.equal(files.list(directory), arrays.of())
		})
	})
}
