// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	std/bytes,
	std/encoding,
	(#Files, #IoError, #NotFound) = std/files,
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
	testing.equal(files.read_bytes("a"), bytes.of_array(arrays.of(195, 169)))
	files.write_bytes("b", bytes.of_array(arrays.of(104, 255)))
	files.append("b", "i")
	testing.equal(files.read("b"), "h�i")
}

a_file_that_is_not_there_is_a_failure = () <- (files : #Files) {
	testing.equal(testing.raises(() { files.read("gone") }), #NotFound("gone"))
	testing.equal(testing.raises(() { files.read_bytes("gone") }), #NotFound("gone"))
	testing.equal(testing.raises(() { files.list("gone") }), #NotFound("gone"))
	files.delete("gone")
}

a_directory_is_not_a_file = () <- (files : #Files) {
	files.create_directory("notes")
	files.write("a", "")
	refused = #IoError("notes", "'notes' is a directory.")
	testing.equal(testing.raises(() { files.read("notes") }), refused)
	testing.equal(testing.raises(() { files.write("notes", "") }), refused)
	testing.equal(testing.raises(() { files.list("a") }), #IoError("a", "'a' is not a directory."))
}

a_directory_lists_what_is_in_it = () <- (files : #Files) {
	files.create_directory("src/a")
	files.write("src/b.i", "")
	files.write("src/a/deep.i", "")
	files.write("srcs", "")
	testing.equal(files.list("src"), arrays.of("a", "b.i"))
	testing.equal(files.list("."), arrays.of("src", "srcs"))
	testing.equal((files.exists("src/b.i"), files.exists("src")), (#True(), #False()))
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
	files.read_chunks("a", (part) { testing.equal(encoding.from_utf8_lossy(part), "abcd") })
	files.write_chunks("empty", (_) { () })
	files.read_chunks("empty", (_) { testing.fail("There is no part.") })
}

the_files_that_are_left_are_the_result = () {
	kept = files.memory(arrays.of(("b", "2"), ("a", "1")), () <- (files : #Files) {
		files.write("c", "3")
		files.delete("b")
		files.read("a")
	})
	testing.equal(kept, (value = "1", files = arrays.of(("a", "1"), ("c", "3"))))
}
