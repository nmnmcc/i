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
	std/paths,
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

// The text of a file, which is UTF-8. The mark with which some programs start such a file is not a part of the text.
read = (path : String) <- (files : #Files) -> String {
	text = files.read(path)
	strings.starts_with(text, mark) |> (#True()) { strings.skip(text, 1) } & (#False()) { text }
}

mark = "\u{feff}"

// The bytes of a file.
read_bytes = (path : String) <- (files : #Files) -> Bytes { files.read_bytes(path) }

// Passes what a file holds to 'consume' in parts, in order, so that a file of any size can be read.
read_chunks = [N](path : String, consume : (Bytes) <- (..N) -> ()) <- (files : #Files) -> () {
	files.read_chunks(path, bound(consume))
}

// The lines of a file, without their line breaks.
read_lines = (path : String) <- (_ : #Files) -> Array[String] {
	strings.lines(read(path))
}

// Replaces the contents of a file.
write = (path : String, text : String) <- (files : #Files) -> () { files.write(path, text) }

// Replaces the contents of a file with bytes.
write_bytes = (path : String, data : Bytes) <- (files : #Files) -> () {
	files.write_bytes(path, data)
}

// Replaces the contents of a file with the parts that 'producer' passes to its argument. The file is replaced when
// 'producer' returns, and stays as it was if it does not:
//
//     files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) })
write_chunks = [N](path : String, producer : ((Bytes) -> ()) <- (..N) -> ()) <- (files : #Files) -> () {
	files.write_chunks(path, bound(producer))
}

// Adds to the end of a file.
append = (path : String, text : String) <- (files : #Files) -> () { files.append(path, text) }

// Removes a file. It is not a failure if there is none.
delete = (path : String) <- (files : #Files) -> () { files.delete(path) }

// Whether there is a file at the path.
exists = (path : String) <- (files : #Files) -> Bool { files.exists(path) }

// The names of the files and directories in a directory, in order.
list = (path : String) <- (files : #Files) -> Array[String] { files.list(path) }

// Creates a directory and those above it. It is not a failure if it exists.
create_directory = (path : String) <- (files : #Files) -> () { files.create_directory(path) }

// Runs 'body' with files that are kept in memory, starting with 'initial' as pairs of a path and what it holds, in
// directories that exist. The result has the files that are left, in the order of their paths, which are normalized. Every
// operation does what it does with real files.
memory = [A, N](initial : Array[(String, Contents)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, Contents)]) {
	started = arrays.fold(initial, maps.empty(), (entries : Entries, (path : String, contents : Contents)) -> Entries {
		key = paths.normalize(path)
		maps.insert(with_directory(entries, paths.directory(key)), key, contents)
	})
	cell(started, (get : () -> Entries, _ : (Entries) -> (), update : ((Entries) -> Entries) -> Entries) {
		found = (path : String) -> Contents | #Directory | #Nothing { entry(get(), paths.normalize(path)) }
		contents = (path : String) <- (fail : #Fail[FileError]) -> Contents {
			found(path)
			|> (held : Contents) { held }
			 & (#Directory()) { fail.raise(#Denied(path)) }
			 & (#Nothing()) { fail.raise(#NotFound(path)) }
		}
		// Changes what a path holds, if a file can be there.
		change = (path : String, next : (Entries, String) -> Entries) <- (fail : #Fail[FileError]) -> () {
			key = paths.normalize(path)
			(found(path), found(paths.directory(key)))
			|> ((#Directory(), _)) { fail.raise(#Denied(path)) }
			 & ((_, #Directory())) {
				_ = update((entries : Entries) -> Entries { next(entries, key) })
				()
			 }
			 & (_) { fail.raise(#NotFound(path)) }
		}
		put = (path : String, held : Contents) {
			change(path, (entries : Entries, key : String) -> Entries { maps.insert(entries, key, held) })
		}
		value = body() <- (#Files(
			read        = (path : String) -> String { as_text(contents(path)) },
			read_bytes  = (path : String) -> Bytes { as_bytes(contents(path)) },
			write       = put,
			write_bytes = put,
			read_chunks = (path : String, consume : (Bytes) -> ()) {
				data = as_bytes(contents(path))
				@if(binary.is_empty(data), (), consume(data))
			},
			write_chunks = (path : String, producer : ((Bytes) -> ()) -> ()) {
				// Before anything is produced, as with a real file.
				change(path, (entries : Entries, _ : String) -> Entries { entries })
				put(path, binary.concat(coroutines.collect(producer)))
			},
			append = (path : String, text : String) {
				change(path, (entries : Entries, key : String) -> Entries {
					maps.insert(entries, key, joined(entry(entries, key), text))
				})
			},
			delete = (path : String) { change(path, (entries : Entries, key : String) -> Entries { maps.remove(entries, key) }) },
			exists = (path : String) -> Bool { found(path) |> (_ : Contents) { #True() } & (_) { #False() } },
			list = (path : String) <- (fail : #Fail[FileError]) -> Array[String] {
				found(path)
				|> (#Directory()) { names_in(get(), paths.normalize(path)) }
				 & (_) { fail.raise(#NotFound(path)) }
			},
			create_directory = (path : String) <- (fail : #Fail[FileError]) -> () {
				key = paths.normalize(path)
				(found(path), under_file(get(), paths.directory(key)))
				|> ((_ : Contents, _)) { fail.raise(#IoError(path, "A file has this path.")) }
				 & ((_, #True())) { fail.raise(#NotFound(path)) }
				 & (_) {
					_ = update((entries : Entries) -> Entries { with_directory(entries, key) })
					()
				 }
			},
		))
		(value = value, files = arrays.choose(maps.to_array(get()), ((path : String, held : Contents | #Directory)) -> Option[(String, Contents)] {
			held |> (contents : Contents) { #Some((path, contents)) } & (#Directory()) { #None() }
		}))
	})
}

#Directory = ()
#Nothing = ()

// What is at each normalized path. The directories that are always there are not among them.
Entries = #Map[String, Contents | #Directory]

entry = (entries : Entries, path : String) -> Contents | #Directory | #Nothing {
	always = arrays.forall(paths.segments(path), (part : String) { part == "." || part == ".." || strings.ends_with(part, ":") })
	always |> (#True()) { #Directory() } & (#False()) {
		maps.get(entries, path) |> (#Some(found)) { found } & (#None()) { #Nothing() }
	}
}

// Whether the path or one above it is that of a file.
under_file = (entries : Entries, path : String) -> Bool {
	entry(entries, path)
	|> (_ : Contents) { #True() }
	 & (#Directory()) { #False() }
	 & (#Nothing()) { under_file(entries, paths.directory(path)) }
}

// The entries with a directory at the path, and with those above it.
with_directory = (entries : Entries, path : String) -> Entries {
	entry(entries, path)
	|> (#Nothing()) { maps.insert(with_directory(entries, paths.directory(path)), path, #Directory()) }
	 & (_) { entries }
}

as_text =
	  (text : String) -> String { text }
	& (data : Bytes) -> String { encoding.from_utf8_lossy(data) }

as_bytes =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

// What a file holds after a text is added to what it held, if anything.
joined = (before : Contents | #Directory | #Nothing, text : String) -> Contents {
	before
	|> (old : String) { old <> text }
	 & (old : Bytes) { binary.concat(arrays.of(old, encoding.to_utf8(text))) }
	 & (_) { text }
}

// The names of what is directly in a directory, in order.
names_in = (entries : Entries, directory : String) -> Array[String] {
	parent = @if(directory == ".", "", directory)
	maps.keys(entries)
	|> arrays.filter((path : String) { paths.directory(path) == parent })
	|> arrays.map(paths.name)
}
