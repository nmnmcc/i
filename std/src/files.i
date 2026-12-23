// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Files. A function that uses them needs '#Files', and an operation that cannot be done raises a 'FileError':
//
//     settings = catch(() { files.read("app.toml") }) |> (#Ok(text)) { text } & (#Error(_)) { "" }
//
// 'main' receives the real file system; a test provides another one, such as 'memory'. Paths are separated by '/'.

(
	std/arrays,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(cell) = std/states,
	std/strings,
)

(
	#Files(..),
	FileError,
	#NotFound(..),
	#Denied(..),
	#IoError(..),
	read,
	read_lines,
	write,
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

#Files = (
	read             = (String) <- (#Fail[FileError]) -> String,
	write            = (String, String) <- (#Fail[FileError]) -> (),
	append           = (String, String) <- (#Fail[FileError]) -> (),
	delete           = (String) <- (#Fail[FileError]) -> (),
	exists           = (String) -> Bool,
	list             = (String) <- (#Fail[FileError]) -> Array[String],
	create_directory = (String) <- (#Fail[FileError]) -> (),
)

// The text of a file, which is UTF-8.
read = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> String { files.read(path) }

// The lines of a file, without their line breaks.
read_lines = (path : String) <- (files : #Files, fail : #Fail[FileError]) -> Array[String] {
	strings.lines(files.read(path))
}

// Replaces the contents of a file.
write = (path : String, text : String) <- (files : #Files, fail : #Fail[FileError]) -> () { files.write(path, text) }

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

// Runs 'body' with files that are kept in memory, starting with 'initial' as pairs of a path and a text. The result
// has the files that are left, in the order of their paths. A directory exists while a file is in it.
memory = [A, N](initial : Array[(String, String)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, String)]) {
	cell(maps.of_array(initial), (get : () -> #Map[String, String], _ : (#Map[String, String]) -> (), update : ((#Map[String, String]) -> #Map[String, String]) -> #Map[String, String]) {
		change = (next : (#Map[String, String]) -> #Map[String, String]) {
			_ = update(next)
			()
		}
		value = body() <- (#Files(
			read = (path : String) <- (fail : #Fail[FileError]) -> String {
				maps.get(get(), path) |> (#Some(text)) { text } & (#None()) { fail.raise(#NotFound(path)) }
			},
			write = (path : String, text : String) {
				change((files : #Map[String, String]) -> #Map[String, String] { maps.insert(files, path, text) })
			},
			append = (path : String, text : String) {
				change((files : #Map[String, String]) -> #Map[String, String] {
					before = maps.get(files, path) |> (#Some(old)) { old } & (#None()) { "" }
					maps.insert(files, path, before <> text)
				})
			},
			delete = (path : String) {
				change((files : #Map[String, String]) -> #Map[String, String] { maps.remove(files, path) })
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
