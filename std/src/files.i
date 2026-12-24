// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Files of text and of bytes. A function that uses them needs '#Files', and an operation that cannot be done raises a
// 'FileError':
//
//     settings = catch(() { files.read("app.toml") }) |> (#Ok(text)) { text } & (#Error(_)) { "" }
//
// 'main' receives the real file system; a test provides another one, such as 'memory'. Paths are separated by '/'.

(
	std/arrays,
	binary = (Bytes) = std/bytes,
	(bound, if) = std/core,
	std/coroutines,
	std/encoding,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(cell) = std/states,
	std/strings,
)

(
	#Files(..),
	FileError,
	Contents,
	#NotFound(..),
	#Denied(..),
	#IoError(..),
	read,
	read_bytes,
	read_chunks,
	read_lines,
	write,
	write_bytes,
	write_chunks,
	append,
	delete,
	exists,
	list,
	create_directory,
	memory,
)

// There is no file or directory at the path.
#NotFound = (String)

// The program may not access the path.
#Denied = (String)

// Another failure: the path and what went wrong.
#IoError = (String, String)

FileError = #NotFound | #Denied | #IoError

// What a file holds: a text, or bytes.
Contents = String | Bytes

#Files = (
	read             = (String) <- (#Fail[FileError]) -> String,
	read_bytes       = (String) <- (#Fail[FileError]) -> Bytes,
	write            = (String, String) <- (#Fail[FileError]) -> (),
	write_bytes      = (String, Bytes) <- (#Fail[FileError]) -> (),
	read_chunks      = (String, (Bytes) -> ()) <- (#Fail[FileError]) -> (),
	write_chunks     = (String, ((Bytes) -> ()) -> ()) <- (#Fail[FileError]) -> (),
	append           = (String, String) <- (#Fail[FileError]) -> (),
	delete           = (String) <- (#Fail[FileError]) -> (),
	exists           = (String) -> Bool,
	list             = (String) <- (#Fail[FileError]) -> Array[String],
	create_directory = (String) <- (#Fail[FileError]) -> (),
)

// The text of a file, which is UTF-8.
read = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> String { files.read(path) }

// The bytes of a file.
read_bytes = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> Bytes { files.read_bytes(path) }

// Passes what a file holds to 'consume' in parts, in order, so that a file of any size can be read.
read_chunks = [N](path : String, consume : (Bytes) <- (..N) -> ()) <- (files : #Files, fail : #Fail[FileError]) -> () {
	files.read_chunks(path, bound(consume))
}

// The lines of a file, without their line breaks.
read_lines = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> Array[String] {
	strings.lines(files.read(path))
}

// Replaces the contents of a file.
write = (path : String, text : String) <- (files : #Files, fail : #Fail[FileError]) -> () { files.write(path, text) }

// Replaces the contents of a file with bytes.
write_bytes = (path : String, data : Bytes) <- (files : #Files, fail : #Fail[FileError]) -> () {
	files.write_bytes(path, data)
}

// Replaces the contents of a file with the parts that 'producer' passes to its argument. The file is replaced when
// 'producer' returns, and stays as it was if it does not:
//
//     files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) })
write_chunks = [N](path : String, producer : ((Bytes) -> ()) <- (..N) -> ()) <- (files : #Files, fail : #Fail[FileError]) -> () {
	files.write_chunks(path, bound(producer))
}

// Adds to the end of a file.
append = (path : String, text : String) <- (files : #Files, fail : #Fail[FileError]) -> () { files.append(path, text) }

// Removes a file. It is not a failure if there is none.
delete = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> () { files.delete(path) }

// Whether there is a file at the path.
exists = (path : String) <- (files : #Files) -> Bool { files.exists(path) }

// The names of the files and directories in a directory, in order.
list = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> Array[String] { files.list(path) }

// Creates a directory and those above it. It is not a failure if it exists.
create_directory = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> () { files.create_directory(path) }

// Runs 'body' with files that are kept in memory, starting with 'initial' as pairs of a path and what it holds. The
// result has the files that are left, in the order of their paths. A directory exists while a file is in it.
memory = [A, N](initial : Array[(String, Contents)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, Contents)]) {
	cell(maps.of_array(initial), (get : () -> #Map[String, Contents], _ : (#Map[String, Contents]) -> (), update : ((#Map[String, Contents]) -> #Map[String, Contents]) -> #Map[String, Contents]) {
		change = (next : (#Map[String, Contents]) -> #Map[String, Contents]) {
			_ = update(next)
			()
		}
		found = (path : String) <- (fail : #Fail[FileError]) -> Contents {
			maps.get(get(), path) |> (#Some(contents)) { contents } & (#None()) { fail.raise(#NotFound(path)) }
		}
		put = (path : String, contents : Contents) {
			change((files : #Map[String, Contents]) -> #Map[String, Contents] { maps.insert(files, path, contents) })
		}
		value = body() <- (#Files(
			read        = (path : String) <- (fail : #Fail[FileError]) -> String { as_text(found(path)) },
			read_bytes  = (path : String) <- (fail : #Fail[FileError]) -> Bytes { as_bytes(found(path)) },
			write       = put,
			write_bytes = put,
			read_chunks = (path : String, consume : (Bytes) -> ()) <- (fail : #Fail[FileError]) {
				data = as_bytes(found(path))
				@if(binary.is_empty(data), (), consume(data))
			},
			write_chunks = (path : String, producer : ((Bytes) -> ()) -> ()) {
				put(path, binary.concat(coroutines.collect(producer)))
			},
			append = (path : String, text : String) {
				change((files : #Map[String, Contents]) -> #Map[String, Contents] {
					maps.insert(files, path, joined(maps.get(files, path), text))
				})
			},
			delete = (path : String) {
				change((files : #Map[String, Contents]) -> #Map[String, Contents] { maps.remove(files, path) })
			},
			exists = (path : String) -> Bool { maps.contains_key(get(), path) },
			list = (path : String) <- (fail : #Fail[FileError]) -> Array[String] {
				names = entries(maps.keys(get()), path)
				arrays.length(names) == 0 && path != "." |> (#True()) { fail.raise(#NotFound(path)) } & (#False()) { names }
			},
			create_directory = (_ : String) { () },
		))
		(value = value, files = maps.to_array(get()))
	})
}

as_text =
	  (text : String) -> String { text }
	& (data : Bytes) -> String { encoding.from_utf8_lossy(data) }

as_bytes =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

// What a file holds after a text is added to what it held, if anything.
joined = (before : Option[Contents], text : String) -> Contents {
	before
	|> (#None()) { text }
	 & (#Some(old : String)) { old <> text }
	 & (#Some(old : Bytes)) { binary.concat(arrays.of(old, encoding.to_utf8(text))) }
}

// The names that 'paths' have directly in 'directory'. The paths are in order, so equal names are adjacent.
entries = (paths : Array[String], directory : String) -> Array[String] {
	prefix = directory == "." |> (#True()) { "" } & (#False()) { directory <> "/" }
	arrays.distinct(
		paths
		|> arrays.filter((path : String) { strings.starts_with(path, prefix) })
		|> arrays.map((path : String) -> String {
			rest = strings.slice(path, strings.length(prefix), strings.length(path))
			strings.index_of(rest, "/") |> (#None()) { rest } & (#Some(end)) { strings.slice(rest, 0, end) }
		}),
	)
}
