// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The services of the real world do what the ones that a test provides do.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/scopes,
	(show) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
	(#Error) = std/results,
	(#Files) = std/system/files,
	(#Process) = std/system/process,
	std/system/random,
	std/testing,
)

(
	files_on_disk_are_as_files_in_memory,
	a_large_file_has_several_parts,
	a_failed_write_leaves_the_file,
	the_process_has_variables,
	random_numbers_differ,
)

--- csharp
using System.IO;

public static string MakeDirectory() => Directory.CreateTempSubdirectory("i-test-").FullName.Replace('\\', '/');

public static void RemoveDirectory(string path) => Directory.Delete(path, true);

--- i
// Runs 'body' with the path of a new directory on the disk.
on_disk = [A, E](body : (String) <- (#Fail[E], files.#Files) -> A) <- (_ : testing.#Test, _ : #Foreign) -> A {
	testing.real(() {
		directory = make_directory()
		scopes.ensure(() { body(directory) }, () { remove_directory(directory) })
	})
}

// What each of a series of operations in a directory gives, or the failure that it raises. The message of a failure of
// the system is that of the system.
story = (root : String) <- (files : #Files) -> Array[String] {
	said = queues.unbounded[String]()
	tell = [A](what : String, body : () <- (#Fail[files.FileError], files.#Files) -> A) {
		result = catch(body) |> (#Error(files.#IoFailed(path, ..))) { "an error at " <> path } & (other) { show(other) }
		said.offer(what <> ": " <> strings.replace(result, root, "root"))
	}
	below = (path : String) { root <> "/" <> path }
	tell("write", () { files.write(below("a.txt"), "one\n") })
	tell("append", () { files.append(below("a.txt"), "two é😀") })
	tell("append to nothing", () { files.append(below("new.txt"), "") })
	tell("read", () { files.read(below("a.txt")) })
	tell("read lines", () { strings.lines(files.read(below("./x/../a.txt"))) })
	tell("read bytes", () { files.read_bytes(below("a.txt")) })
	tell("read nothing", () { files.read(below("gone.txt")) })
	tell("read the bytes of nothing", () { files.read_bytes(below("gone.txt")) })
	tell("read the parts of nothing", () { files.read_chunks(below("gone.txt"), (_) { () }) })
	tell("list nothing", () { files.list(below("gone")) })
	tell("delete nothing", () { files.delete(below("gone.txt")) })
	tell("make directories", () { files.create_directory(below("b/c")) })
	tell("make them again", () { files.create_directory(below("b/c")) })
	tell("list an empty directory", () { files.list(below("b/c")) })
	tell("write bytes", () { files.write_bytes(below("b/c/bytes"), bytes.from_array(arrays.of(239, 187, 191, 104, 255))) })
	tell("read bytes as text", () { files.read(below("b/c/bytes")) })
	tell("write what looks like UTF-16", () {
		files.write_bytes(below("b/wide"), bytes.from_array(arrays.of(255, 254, 104, 0)))
	})
	tell("read it", () { files.read(below("b/wide")) })
	tell("write parts", () {
		files.write_chunks(below("Z"), (write) {
			arrays.each(arrays.of("a", "", "b"), (part : String) { write(encoding.to_utf8(part)) })
		})
	})
	tell("read them", () { files.read(below("Z")) })
	tell("read parts", () { files.read_chunks(below("Z"), (part) { said.offer(encoding.from_utf8_lossy(part)) }) })
	tell("list", () { files.list(root) })
	tell("list with a separator", () { files.list(below("b/")) })
	tell("are files", () { (files.exists(below("Z")), files.exists(below("b")), files.exists(below("none"))) })
	tell("delete", () { files.delete(below("Z")) })
	tell("list the rest", () { (files.exists(below("Z")), files.list(below("."))) })

	// Where no directory is, and where one is.
	tell("write into none", () { files.write(below("none/one"), "1") })
	tell("append into none", () { files.append(below("none/one"), "1") })
	tell("write bytes into none", () { files.write_bytes(below("none/one"), encoding.to_utf8("1")) })
	tell("write parts into none", () { files.write_chunks(below("none/one"), (_) { said.offer("not called") }) })
	tell("delete from none", () { files.delete(below("none/one")) })
	tell("read a directory", () { files.read(below("b")) })
	tell("write a directory", () { files.write(below("b"), "1") })
	tell("append to a directory", () { files.append(below("b"), "1") })
	tell("write parts to a directory", () { files.write_chunks(below("b"), (_) { said.offer("not called") }) })
	tell("delete a directory", () { files.delete(below("b")) })

	// A file is not a directory.
	tell("list a file", () { files.list(below("a.txt")) })
	tell("make a directory of a file", () { files.create_directory(below("a.txt")) })
	tell("make a directory in a file", () { files.create_directory(below("a.txt/more")) })
	tell("write in a file", () { files.write(below("a.txt/more"), "1") })
	tell("read in a file", () { files.read(below("a.txt/more")) })
	said.close()
	queues.drain(said)
}

files_on_disk_are_as_files_in_memory = () <- (files : #Files) {
	real = on_disk(story)
	files.create_directory("a/directory")
	found = story("a/directory")
	testing.equal(arrays.length(found), arrays.length(real))
	testing.each(arrays.zip(found, real), ((found, expected)) { testing.equal(found, expected) })
}

a_large_file_has_several_parts = () {
	on_disk((root) <- (files : #Files) {
		data = encoding.to_utf8(strings.repeat("0123456789", 20000))
		files.write_bytes(root <> "/large", data)
		parts = queues.unbounded[bytes.Bytes]()
		files.read_chunks(root <> "/large", parts.offer)
		parts.close()
		read = queues.drain(parts)
		testing.check(arrays.length(read) > 1, "The file was read in " <> show(arrays.length(read)) <> " part.")
		testing.equal(bytes.concat(read), data)
	})
}

// Whoever reads the file while it is written, or after that has failed, reads what it held.
a_failed_write_leaves_the_file = () {
	on_disk((root) <- (files : #Files) {
		path = root <> "/a"
		files.write(path, "before")
		read_while_written = queues.unbounded[String]()
		raised = testing.raises(() {
			files.write_chunks(path, (write) {
				write(encoding.to_utf8("af"))
				read_while_written.offer(files.read(path))
				raise("stopped")
			})
		})
		read_while_written.close()
		testing.equal(queues.drain(read_while_written), arrays.of("before"))
		testing.equal((raised, files.read(path), files.list(root)), ("stopped", "before", arrays.of("a")))
	})
}

the_process_has_variables = () {
	testing.real(() <- (process : #Process) {
		process.variable("PATH")
		|> (#Some(_)) { () }
		 & (#None()) { testing.fail("There is no variable 'PATH'.") }
	})
}

random_numbers_differ = () {
	numbers = testing.real(() { arrays.init(100, (_ : Int) { random.int(0, 1000000000) }) })
	different = arrays.length(arrays.distinct(numbers))
	testing.check(different > 90, "Only " <> show(different) <> " of 100 numbers are different.")
}
