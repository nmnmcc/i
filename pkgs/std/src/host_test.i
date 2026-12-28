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
	(#Some) = std/options,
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
	at = (path : String) { root <> "/" <> path }
	tell("write", () { files.write(at("a.txt"), "one\n") })
	tell("append", () { files.append(at("a.txt"), "two é😀") })
	tell("append to nothing", () { files.append(at("new.txt"), "") })
	tell("read", () { files.read(at("a.txt")) })
	tell("read lines", () { strings.lines(files.read(at("./x/../a.txt"))) })
	tell("read bytes", () { files.read_bytes(at("a.txt")) })
	tell("read nothing", () { files.read(at("gone.txt")) })
	tell("read the bytes of nothing", () { files.read_bytes(at("gone.txt")) })
	tell("read the parts of nothing", () { files.read_chunks(at("gone.txt"), (_) { () }) })
	tell("list nothing", () { files.list(at("gone")) })
	tell("delete nothing", () { files.delete(at("gone.txt")) })
	tell("make directories", () { files.create_directory(at("b/c")) })
	tell("make them again", () { files.create_directory(at("b/c")) })
	tell("list an empty directory", () { files.list(at("b/c")) })
	tell("write bytes", () { files.write_bytes(at("b/c/bytes"), bytes.from_array(arrays.of(239, 187, 191, 104, 255))) })
	tell("read bytes as text", () { files.read(at("b/c/bytes")) })
	tell("write what looks like UTF-16", () { files.write_bytes(at("b/wide"), bytes.from_array(arrays.of(255, 254, 104, 0))) })
	tell("read it", () { files.read(at("b/wide")) })
	tell("write parts", () {
		files.write_chunks(at("Z"), (write) { arrays.each(arrays.of("a", "", "b"), (part : String) { write(encoding.to_utf8(part)) }) })
	})
	tell("read them", () { files.read(at("Z")) })
	tell("read parts", () { files.read_chunks(at("Z"), (part) { said.offer(encoding.from_utf8_lossy(part)) }) })
	tell("list", () { files.list(root) })
	tell("list with a separator", () { files.list(at("b/")) })
	tell("are files", () { (files.exists(at("Z")), files.exists(at("b")), files.exists(at("none"))) })
	tell("delete", () { files.delete(at("Z")) })
	tell("list the rest", () { (files.exists(at("Z")), files.list(at("."))) })

	// Where no directory is, and where one is.
	tell("write into none", () { files.write(at("none/one"), "1") })
	tell("append into none", () { files.append(at("none/one"), "1") })
	tell("write bytes into none", () { files.write_bytes(at("none/one"), encoding.to_utf8("1")) })
	tell("write parts into none", () { files.write_chunks(at("none/one"), (_) { said.offer("not called") }) })
	tell("delete from none", () { files.delete(at("none/one")) })
	tell("read a directory", () { files.read(at("b")) })
	tell("write a directory", () { files.write(at("b"), "1") })
	tell("append to a directory", () { files.append(at("b"), "1") })
	tell("write parts to a directory", () { files.write_chunks(at("b"), (_) { said.offer("not called") }) })
	tell("delete a directory", () { files.delete(at("b")) })

	// A file is not a directory.
	tell("list a file", () { files.list(at("a.txt")) })
	tell("make a directory of a file", () { files.create_directory(at("a.txt")) })
	tell("make a directory in a file", () { files.create_directory(at("a.txt/more")) })
	tell("write in a file", () { files.write(at("a.txt/more"), "1") })
	tell("read in a file", () { files.read(at("a.txt/more")) })
	said.close()
	queues.drain(said)
}

files_on_disk_are_as_files_in_memory = () <- (files : #Files) {
	real = on_disk(story)
	files.create_directory("a/directory")
	found = story("a/directory")
	arrays.each(arrays.zip(found, real), ((found, expected)) { testing.step(expected, () { testing.equal(found, expected) }) })
	testing.equal(arrays.length(found), arrays.length(real))
}

a_large_file_has_several_parts = () {
	on_disk((root) <- (files : #Files) {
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
	on_disk((root) <- (files : #Files) {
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
	testing.real(() <- (process : #Process) { process.variable("PATH") |> (#Some(_)) { () } & (_) { testing.fail("There is always a PATH.") } })
}

random_numbers_differ = () {
	numbers = testing.real(() { arrays.init(100, (_ : Int) { random.int(0, 1000000000) }) })
	testing.check(arrays.length(arrays.distinct(numbers)) > 90, "Two are hardly ever the same.")
}
