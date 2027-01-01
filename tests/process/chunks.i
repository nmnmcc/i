// SPDX-License-Identifier: GPL-3.0-or-later

main = () <- (files : #Files) {
	path = "chunks/copy.bin"
	large = bytes.from_array(arrays.init(200000, (n : Int) -> Int { n % 251 }))
	files.write_chunks(path, (write) {
		write(bytes.take(large, 70000))
		write(bytes.skip(large, 70000))
	})
	(_, count) = states.run(0, () <- (count : #State[Int]) {
		files.read_chunks(path, (part : Bytes) {
			_ = count.update((before : Int) -> Int { before + bytes.length(part) })
			()
		})
	})
	print(show((count, files.read_bytes(path) == large)))
	// A function that fails leaves the file as it was, and nothing beside it.
	print(show(catch(() {
		files.write_chunks(path, (write) {
			write(bytes.take(large, 10))
			raise("no more")
		})
	})))
	print(show((files.read_bytes(path) == large, files.list("chunks"))))
	print(show(
		catch(() { files.read_chunks("chunks/none", (_ : Bytes) { () }) })
		|> (#Error(files.#NotFound(..))) { "not found" } & (_) { "something else" },
	))
	print(show(
		catch(() { files.write_chunks("chunks/none/x", (_) { () }) })
		|> (#Error(files.#NotFound(..))) { "not found" } & (_) { "something else" },
	))
}
