// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The services of the real world do what the ones that a test provides do.

(
	std/arrays,
	std/bytes,
	(show) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	std/files,
	(#Some) = std/options,
	std/process,
	std/queues,
	std/random,
	std/scopes,
	std/strings,
	std/testing,
)

(
	files_on_disk_are_as_files_in_memory,
	a_large_file_has_several_parts,
	a_failed_write_leaves_the_file,
	the_process_has_variables,
	random_numbers_differ,
)

--- C#
using System.IO;

public static string MakeDirectory() => Directory.CreateTempSubdirectory("i-test-").FullName.Replace('\\', '/');

public static void RemoveDirectory(string path) => Directory.Delete(path, true);

--- i
// Runs 'body' with the path of a new directory on the disk.
on_disk = [A, E](body : (String) <- (#Fail[E], files.#Files) -> A) <- (_ : testing.#Test) -> A {
	testing.real(() {
		directory = make_directory()
		scopes.ensure(() { body(directory) }, () { remove_directory(directory) })
	})
}

// What a series of operations on files in a directory says.
story = (root : String) <- (_ : files.#Files) -> Array[String] {
	said = queues.unbounded[String]()
	// The path of an error is that of the operation.
	tell = [A](body : () <- (#Fail[files.FileError], files.#Files) -> A) {
		result = catch(body)
		said.offer(strings.replace(show(result), root, "root"))
	}
	at = (path : String) { root <> "/" <> path }
	tell(() { files.write(at("a.txt"), "one\n") })
	tell(() { files.append(at("a.txt"), "two é😀") })
	tell(() { files.append(at("new.txt"), "") })
	tell(() { files.read(at("a.txt")) })
	tell(() { files.read_lines(at("./x/../a.txt")) })
	tell(() { files.read_bytes(at("a.txt")) })
	tell(() { files.read(at("gone.txt")) })
	tell(() { files.read_bytes(at("gone.txt")) })
	tell(() { files.read_chunks(at("gone.txt"), (_) { () }) })
	tell(() { files.list(at("gone")) })
	tell(() { files.delete(at("gone.txt")) })
	tell(() { files.create_directory(at("b/c")) })
	tell(() { files.write_bytes(at("b/c/bytes"), bytes.of_array(arrays.of(239, 187, 191, 104, 255))) })
	tell(() { files.read(at("b/c/bytes")) })
	tell(() { files.write_bytes(at("b/wide"), bytes.of_array(arrays.of(255, 254, 104, 0))) })
	tell(() { files.read(at("b/wide")) })
	tell(() { files.write_chunks(at("Z"), (write) { arrays.each(arrays.of("a", "", "b"), (part : String) { write(encoding.to_utf8(part)) }) }) })
	tell(() { files.read(at("Z")) })
	tell(() { files.read_chunks(at("Z"), (part) { said.offer(encoding.from_utf8_lossy(part)) }) })
	tell(() { files.list(root) })
	tell(() { files.list(at("b/")) })
	tell(() { (files.exists(at("Z")), files.exists(at("b")), files.exists(at("none"))) })
	tell(() { files.delete(at("Z")) })
	tell(() { (files.exists(at("Z")), files.list(at("."))) })
	said.close()
	queues.drain(said)
}

files_on_disk_are_as_files_in_memory = () { testing.equal(on_disk(story), story("a/directory")) }

a_large_file_has_several_parts = () {
	on_disk((root) {
		data = encoding.to_utf8(strings.repeat("0123456789", 20000))
		files.write_bytes(root <> "/large", data)
		parts = queues.unbounded[bytes.Bytes]()
		files.read_chunks(root <> "/large", parts.offer)
		parts.close()
		read = queues.drain(parts)
		testing.check(arrays.length(read) > 1, "It is read in parts.")
		testing.equal(bytes.concat(read), data)
	})
}

// Whoever reads the file while it is written, or after that has failed, reads what it held.
a_failed_write_leaves_the_file = () {
	on_disk((root) {
		path = root <> "/a"
		files.write(path, "before")
		raised = testing.raises(() {
			files.write_chunks(path, (write) {
				write(encoding.to_utf8("af"))
				testing.equal(files.read(path), "before")
				raise("stopped")
			})
		})
		testing.equal((raised, files.read(path), files.list(root)), ("stopped", "before", arrays.of("a")))
	})
}

the_process_has_variables = () {
	testing.real(() { process.variable("PATH") |> (#Some(_)) { () } & (_) { testing.fail("There is always a PATH.") } })
}

random_numbers_differ = () {
	numbers = testing.real(() { arrays.init(100, (_ : Int) { random.int(0, 1000000000) }) })
	testing.check(arrays.length(arrays.distinct(numbers)) > 90, "Two are hardly ever the same.")
}
