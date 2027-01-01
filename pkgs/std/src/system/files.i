// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Files of text and of bytes. '#Files' is the service that has them. A function that uses files names it, and an
// operation that cannot be done raises a 'FileError':
//
//     settings = (path : String) <- (files : #Files) -> String {
//         catch(() { files.read(path) })
//         |> (#Ok(text)) { text }
//          & (#Error(files.#NotFound(..))) { "" }
//          & (#Error(other)) { raise(other) }
//     }
//
// 'main' receives 'live', the files of the computer. A test provides 'memory', or files of its own. Paths are separated
// by '/'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/coroutines,
	std/concurrency/queues,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some) = std/options,
	std/system/paths,
	std/system/time/time,
)

(
	#Files(..),
	FileError,
	Contents,
	#NotFound(..),
	#Denied(..),
	#IoFailed(..),
	#Stat(..),
	Change,
	#Created(..),
	#Changed(..),
	#Removed(..),
	live,
	memory,
)

// #NotFound says that no file or directory is at the path.
#NotFound = (path = String)

// #Denied says that the program may not access the path.
#Denied = (path = String)

// #IoFailed says that an operation on the path failed for another reason, which 'message' tells.
#IoFailed = (path = String, message = String)

// FileError is what an operation on files can raise.
FileError = #NotFound | #Denied | #IoFailed

// A #Stat is what is at a path: a file of this many bytes, or a directory, and when it was changed last.
#Stat = (is_directory = Bool, size = Int, modified = time.#Instant)

// Change is what has happened at a path, which each case holds. One change can be reported more than once.
Change = #Created | #Changed | #Removed

// #Created says that something has appeared at the path: it was made, or moved there.
#Created = (String)

// #Changed says that what is at the path has changed. It is reported for the watched path itself when changes were
// lost, so that a program looks at all of it again.
#Changed = (String)

// #Removed says that what was at the path is gone: it was deleted, or moved away.
#Removed = (String)

#Stream = ()
#DirectoryWatch = ()
Stream = Handle[#Stream]
Fail = (Int, String, String) <- (#Fail[FileError]) -> Never

open : (String, Int, Fail) <- (#Fail[FileError]) -> Stream = @extern("i_p_file_open")
commit : (Stream, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_file_commit")
close : (Stream, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_file_close")
read : (Stream, Fail) <- (#Fail[FileError]) -> Bytes = @extern("i_p_file_read")
write : (Stream, Bytes, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_file_write")
each : [A, N](Stream, Bool, (A) <- (..N) -> (), Fail) <- (..N, #Fail[FileError]) -> () = @extern("i_p_file_each")
remove : (String, Bool, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_file_remove")
read_directory : (String, Fail) <- (#Fail[FileError]) -> Array[String] = @extern("i_p_file_list")
is_file : (String) -> Bool = @extern("i_p_is_file")
mkdir : (String, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_mkdir")
transfer : (String, String, Bool, Fail) <- (#Fail[FileError]) -> () = @extern("i_p_file_transfer")
status : (String, Fail) <- (#Fail[FileError]) -> (Bool, Int, Int) = @extern("i_p_file_stat")
temporary : (String, Fail) <- (#Fail[FileError]) -> String = @extern("i_p_temp_dir")
observe : (String, Fail) <- (#Fail[FileError]) -> Handle[#DirectoryWatch] = @extern("i_p_watch")
events : (Handle[#DirectoryWatch]) -> Array[(Int, String)] = @extern("i_p_changes")

failure : Fail =
	  (1, path, _) { raise(#NotFound(path = path)) }
	& (2, path, _) { raise(#Denied(path = path)) }
	& (3, path, _) { raise(directory_failure(path)) }
	& (4, path, _) { raise(#IoFailed(path = path, message = "'" <> path <> "' is not a directory.")) }
	& (5, path, _) { raise(#IoFailed(path = path, message = "'" <> path <> "' exists.")) }
	& (6, path, _) { raise(#IoFailed(path = path, message = "'" <> path <> "' is not removed: it is a root, or the current directory, or one above it.")) }
	& (_, path, message) { raise(#IoFailed(path = path, message = message)) }

with_file = [A, N](path : String, mode : Int, body : (Stream) <- (..N) -> A) <- (_ : #Foreign, _ : #Fail[FileError]) -> A {
	stream = open(paths.normalize(path), mode, (kind, _, detail) { failure(kind, path, detail) })
	scopes.ensure(() { body(stream) }, () { close(stream, failure) })
}

contents = (path : String) <- (_ : #Foreign, _ : #Fail[FileError]) -> Bytes {
	with_file(path, 0, (stream) { read(stream, failure) })
}

save = (path : String, data : Bytes, mode : Int) <- (_ : #Foreign, _ : #Fail[FileError]) -> () {
	with_file(path, mode, (stream) { write(stream, data, failure) })
}

pass_on = (watch : Handle[#DirectoryWatch], changes : queues.#Queue[Change]) <- (_ : #Foreign) -> () {
	arrays.each(events(watch), ((kind, path)) {
		changes.offer(kind |> (0) { #Created(path) } & (1) { #Changed(path) } & (_) { #Removed(path) })
	})
	pass_on(watch, changes)
}

// Contents is what a file holds: a text, or bytes.
Contents = String | Bytes

// A #Files reads and writes files and directories.
#Files = (
	// The text of a file, which is UTF-8. The mark with which some programs start such a file is not a part of the
	// text.
	read = (String) <- (#Fail[FileError]) -> String,
	// The bytes of a file.
	read_bytes = (String) <- (#Fail[FileError]) -> Bytes,
	// Passes what a file holds to a function in parts, in order, so that a file of any size can be read.
	read_chunks = [N](String, (Bytes) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Passes each line of a text file to a function, without its line break, as the lines are read.
	read_lines = [N](String, (String) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Replaces what a file holds.
	write = (path : String, text : String) <- (#Fail[FileError]) -> (),
	// Replaces what a file holds with bytes.
	write_bytes = (String, Bytes) <- (#Fail[FileError]) -> (),
	// Replaces what a file holds with the parts that a function passes to its argument. The file is replaced when the
	// function returns, and stays as it was if it does not:
	//
	//     files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) })
	write_chunks = [N](String, ((Bytes) -> ()) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Adds a text to the end of a file.
	append = (path : String, text : String) <- (#Fail[FileError]) -> (),
	// Removes a file. It is not a failure if there is none.
	delete = (String) <- (#Fail[FileError]) -> (),
	// Whether there is a file at the path.
	exists = (String) -> Bool,
	// The names of the files and directories in a directory, in order.
	list = (String) <- (#Fail[FileError]) -> Array[String],
	// Creates a directory and those above it. It is not a failure if it exists.
	create_directory = (String) <- (#Fail[FileError]) -> (),
	// Copies the file at 'source' to 'target', whose file it replaces at once.
	copy = (source : String, target : String) <- (#Fail[FileError]) -> (),
	// Moves the file or directory at 'source' to 'target'. A file there is replaced, and a directory is not.
	rename = (source : String, target : String) <- (#Fail[FileError]) -> (),
	// What is at a path. A symbolic link stands for what it points to.
	stat = (String) <- (#Fail[FileError]) -> #Stat,
	// Removes a file, or a directory with all that it contains. It is not a failure if there is nothing there. A root,
	// the current directory, and those above it are not removed.
	delete_all = (String) <- (#Fail[FileError]) -> (),
	// A new directory among the temporary files, whose name starts with 'prefix', which is removed with all that it
	// contains when the scope ends.
	temporary_directory = (prefix : String = _) <- (#Scope, #Fail[FileError]) -> String,
	// The changes of the file at a path, or in the directory and below it, from now until the scope ends, when the
	// queue is closed. A change can be reported more than once:
	//
	//     queues.each(files.watch("src"), (_) { build() })
	watch = (String) <- (#Scope, #Fail[FileError]) -> queues.#Queue[Change],
)

// live returns the files of the computer.
live = () <- (foreign : #Foreign) -> #Files {
	#Files(
		read       = (path) { to_text(contents(path) <- (foreign)) },
		read_bytes = (path) { contents(path) <- (foreign) },
		read_chunks = [N](path : String, action : (Bytes) <- (..N) -> ()) {
			with_file(path, 0, (stream) { each(stream, #False(), action, failure) }) <- (foreign)
		},
		read_lines = [N](path : String, action : (String) <- (..N) -> ()) {
			with_file(path, 0, (stream) { each(stream, #True(), action, failure) }) <- (foreign)
		},
		write       = (path, text) { save(path, encoding.to_utf8(text), 1) <- (foreign) },
		write_bytes = (path, data) { save(path, data, 1) <- (foreign) },
		write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
			with_file(path, 3, (stream) <- (failed : #Fail[FileError]) {
				produce((data) { write(stream, data, failure) <- (foreign, failed) })
				commit(stream, failure) <- (foreign, failed)
			}) <- (foreign)
		},
		append           = (path, text) { save(path, encoding.to_utf8(text), 2) <- (foreign) },
		delete           = (path) { remove(path, #False(), failure) <- (foreign) },
		exists           = (path) { is_file(path) <- (foreign) },
		list             = (path) { arrays.sort(read_directory(path, failure) <- (foreign)) },
		create_directory = (path) { mkdir(path, failure) <- (foreign) },
		copy             = (source, target) { transfer(source, target, #False(), failure) <- (foreign) },
		rename           = (source, target) { transfer(source, target, #True(), failure) <- (foreign) },
		stat = (path) {
			(is_directory, size, modified) = status(path, failure) <- (foreign)
			#Stat(is_directory = is_directory, size = size, modified = time.#Instant(milliseconds = modified))
		},
		delete_all = (path) { remove(path, #True(), failure) <- (foreign) },
		temporary_directory = (prefix : String = "i-") <- (_ : #Scope) {
			@if(strings.contains(prefix, "/"), raise(#IoFailed(path = prefix, message = "The prefix of a name cannot contain '/'.")), ())
			scopes.acquire(() { temporary(prefix, failure) <- (foreign) }, (path) {
				_ = catch(() { remove(path, #True(), failure) <- (foreign) })
				()
			})
		},
		watch = (path) <- (_ : #Scope) {
			watch = observe(path, failure) <- (foreign)
			changes = queues.unbounded[Change]()
			scopes.defer(changes.close)
			_ = tasks.start(() { pass_on(watch, changes) <- (foreign) })
			changes
		},
	)
}

// memory runs 'body' with files that are kept in memory, which start as 'initial', pairs of a path and what the file
// holds, in directories that exist. It returns the result of 'body' with the files that are left, in the order of their
// paths, which are normalized. Every operation does what it does with the files of the computer.
memory = [A, N](initial : Array[(String, Contents)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, Contents)]) {
	tree = arrays.fold(initial, maps.empty(), (tree : Tree, (path : String, contents : Contents)) -> Tree {
		key = paths.normalize(path)
		maps.insert(with_directory(tree, paths.directory(key)), key, contents)
	})
	start : State = (tree = tree, times = maps.empty(), count = 0, watchers = maps.empty())
	states.cell(start, (get, _, update) {
		lookup = (path : String) -> Contents | #Directory | #Nothing { entry(get().tree, paths.normalize(path)) }
		is_file = (path : String) -> Bool { lookup(path) |> (_ : Contents) { #True() } & (_) { #False() } }
		is_nothing = (path : String) -> Bool { lookup(path) == #Nothing() }
		read_contents = (path : String) <- (_ : #Fail[FileError]) -> Contents {
			lookup(path)
			|> (contents : Contents) { contents }
			 & (#Directory()) { raise(directory_failure(path)) }
			 & (#Nothing()) { raise(#NotFound(path = path)) }
		}
		edit = (change : (Tree) -> Tree) {
			_ = update((state) { (..state, tree = change(state.tree)) })
			()
		}
		// Notes the order of a change, which stands for its time, and reports it to those that watch the path.
		report = (path : String, to_change : (String) -> Change) {
			key = paths.normalize(path)
			state = update((state) {
				(..state, count = state.count + 1, times = maps.insert(state.times, key, state.count + 1))
			})
			arrays.each(maps.values(state.watchers), (watcher) {
				@if(is_within(key, watcher.key), watcher.changes.offer(to_change(reported_path(watcher, key))), ())
			})
		}
		// Changes what a path holds, if a file can be there.
		change_file = (path : String, change : (Tree, String) -> Tree) <- (_ : #Fail[FileError]) -> () {
			key = paths.normalize(path)
			(lookup(path), lookup(paths.directory(key)))
			|> ((#Directory(), _)) { raise(directory_failure(path)) }
			 & ((_, #Directory())) { edit((tree) { change(tree, key) }) }
			 & ((_ : Contents | #Nothing, _ : Contents | #Nothing)) { raise(#NotFound(path = path)) }
		}
		put = (path : String, contents : Contents) {
			existed = is_file(path)
			change_file(path, (tree, key) { maps.insert(tree, key, contents) })
			report(path, @if(existed, #Changed, #Created))
		}
		value = body() <- (#Files(
			read        = (path) { to_text(read_contents(path)) },
			read_bytes  = (path) { to_bytes(read_contents(path)) },
			write       = (path, text) { put(path, text) },
			write_bytes = put,
			read_chunks = [N](path : String, action : (Bytes) <- (..N) -> ()) {
				data = to_bytes(read_contents(path))
				@if(bytes.is_empty(data), (), action(data))
			},
			write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
				// Before anything is produced, as with a real file.
				change_file(path, (tree, _) { tree })
				put(path, bytes.concat(coroutines.collect(produce)))
			},
			append = (path, text) { put(path, appended(lookup(path), text)) },
			delete = (path) {
				existed = is_file(path)
				change_file(path, (tree, key) { maps.remove(tree, key) })
				@if(existed, report(path, #Removed), ())
			},
			exists = is_file,
			list = (path) {
				lookup(path)
				|> (#Directory()) { names(get().tree, paths.normalize(path)) }
				 & (#Nothing()) { raise(#NotFound(path = path)) }
				 & (_ : Contents) { raise(#IoFailed(path = path, message = "'" <> path <> "' is not a directory.")) }
			},
			create_directory = (path) {
				key = paths.normalize(path)
				@if(is_under_file(get().tree, key), raise(#IoFailed(path = path, message = "A file is in the way.")), ())
				existed = not(is_nothing(path))
				edit((tree) { with_directory(tree, key) })
				@if(existed, (), report(path, #Created))
			},
			read_lines = [N](path : String, action : (String) <- (..N) -> ()) {
				arrays.each(split_lines(to_text(read_contents(path))), action)
			},
			copy = (source, target) { put(target, read_contents(source)) },
			rename = (source, target) {
				(old, new) = (paths.normalize(source), paths.normalize(target))
				lookup(source)
				|> (#Nothing()) { raise(#NotFound(path = source)) }
				 & (contents : Contents) {
					@if(old == new, (), {
						put(target, contents)
						edit((tree) { maps.remove(tree, old) })
						report(source, #Removed)
					})
				 }
				 & (#Directory()) {
					@if(is_nothing(target), (), raise(#IoFailed(path = target, message = "'" <> target <> "' exists.")))
					@if(is_within(new, old), raise(#IoFailed(path = source, message = "A directory cannot move into itself.")), ())
					@if(lookup(paths.directory(new)) == #Directory(), (), raise(#NotFound(path = target)))
					edit((tree) { moved(tree, old, new) })
					report(source, #Removed)
					report(target, #Created)
				 }
			},
			stat = (path) {
				modified = time.#Instant(milliseconds = maps.get_or(get().times, paths.normalize(path), 0))
				lookup(path)
				|> (contents : Contents) {
					#Stat(is_directory = #False(), size = bytes.length(to_bytes(contents)), modified = modified)
				}
				 & (#Directory()) { #Stat(is_directory = #True(), size = 0, modified = modified) }
				 & (#Nothing()) { raise(#NotFound(path = path)) }
			},
			delete_all = (path) {
				key = paths.normalize(path)
				is_protected = arrays.all(paths.segments(key), (part) { part == "." || part == ".." })
				@if(
					is_protected,
					raise(#IoFailed(
						path    = path,
						message = "'" <> path <> "' is not removed: it is a root, or the current directory, or one above it.",
					)),
					(),
				)
				existed = not(is_nothing(path))
				edit((tree) { maps.filter(tree, (other, _) { not(is_within(other, key)) }) })
				@if(existed, report(path, #Removed), ())
			},
			temporary_directory = (prefix : String = "i-") <- (_ : #Scope) {
				@if(
					strings.contains(prefix, "/"),
					raise(#IoFailed(path = prefix, message = "The prefix of a name cannot contain '/'.")),
					(),
				)
				count = update((state) { (..state, count = state.count + 1) }).count
				path = "/tmp/" <> prefix <> show(count)
				edit((tree) { with_directory(tree, path) })
				scopes.defer(() {
					edit((tree) { maps.filter(tree, (other, _) { not(is_within(other, path)) }) })
				})
				path
			},
			watch = (path) <- (_ : #Scope) {
				@if(is_nothing(path), raise(#NotFound(path = path)), ())
				changes = queues.unbounded[Change]()
				id = update((state) {
					watcher = (path = path, key = paths.normalize(path), changes = changes)
					(..state, count = state.count + 1, watchers = maps.insert(state.watchers, state.count + 1, watcher))
				}).count
				scopes.defer(() {
					_ = update((state) { (..state, watchers = maps.remove(state.watchers, id)) })
					changes.close()
				})
				changes
			},
		))
		(value = value, files = arrays.choose(maps.to_array(get().tree), ((path, node)) {
			node |> (contents : Contents) { #Some((path, contents)) } & (#Directory()) { #None() }
		}))
	})
}

// The files in memory, the order of the changes of each path, and those that watch.
State = (tree = Tree, times = #Map[String, Int], count = Int, watchers = #Map[Int, Watcher])

// What is at each normalized path. The directories that are always there are not among them.
Tree = #Map[String, Contents | #Directory]

// One that watches a path, which it gave, and the changes that it has not received yet.
Watcher = (path = String, key = String, changes = queues.#Queue[Change])

#Directory = ()
#Nothing = ()

// Whether a normalized path is the other one or below it.
is_within = (path : String, directory : String) -> Bool {
	path == directory
		|| strings.starts_with(path, without_slash(directory) <> "/")
		|| { directory == "." && not(strings.starts_with(path, "/")) }
}

// The path below what a watcher watches, as it gave the latter.
reported_path = (watcher : Watcher, key : String) -> String {
	@if(key == watcher.key, watcher.path, {
		below = @if(watcher.key == ".", key, strings.skip(key, strings.length(watcher.key) + 1))
		without_slash(watcher.path) <> "/" <> below
	})
}

// A path without a '/' at its end.
without_slash = (path : String) -> String {
	@if(strings.ends_with(path, "/"), strings.slice(path, 0, strings.length(path) - 1), path)
}

// The tree with what is at 'from' and below it moved to 'to'.
moved = (tree : Tree, from : String, to : String) -> Tree {
	arrays.fold(maps.to_array(tree), tree, (after : Tree, (path, node)) -> Tree {
		@if(
			is_within(path, from),
			maps.insert(maps.remove(after, path), to <> strings.skip(path, strings.length(from)), node),
			after,
		)
	})
}

// The lines of a text, without their line breaks, '\n' or '\r\n'.
split_lines = (text : String) -> Array[String] {
	parts = strings.split(text, "\n")
	count = arrays.length(parts)
	lines = @if(arrays.at(parts, count - 1) == "", arrays.take(parts, count - 1), parts)
	arrays.map(lines, (line) { @if(strings.ends_with(line, "\r"), strings.slice(line, 0, strings.length(line) - 1), line) })
}

// The failure of what is done with a file at the path of a directory, with the words of the system for it.
directory_failure = (path : String) -> FileError { #IoFailed(path = path, message = "'" <> path <> "' is a directory.") }

entry = (tree : Tree, path : String) -> Contents | #Directory | #Nothing {
	is_always_there = arrays.all(paths.segments(path), (part) { part == "." || part == ".." || strings.ends_with(part, ":") })
	@if(is_always_there, #Directory(), maps.get_or(tree, path, #Nothing()))
}

// Whether the path or one above it is that of a file.
is_under_file = (tree : Tree, path : String) -> Bool {
	entry(tree, path)
	|> (_ : Contents) { #True() }
	 & (#Directory()) { #False() }
	 & (#Nothing()) { is_under_file(tree, paths.directory(path)) }
}

// The tree with a directory at the path, and with those above it.
with_directory = (tree : Tree, path : String) -> Tree {
	@if(entry(tree, path) == #Nothing(), maps.insert(with_directory(tree, paths.directory(path)), path, #Directory()), tree)
}

// The text that a file holds, without the mark at its start.
to_text =
	  (text : String) -> String { @if(strings.starts_with(text, "\u{feff}"), strings.skip(text, 1), text) }
	& (data : Bytes) -> String { to_text(encoding.from_utf8_lossy(data)) }

to_bytes =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

// What a file holds after a text is added to what it held, if anything.
appended = (before : Contents | #Directory | #Nothing, text : String) -> Contents {
	before
	|> (old : String) { old <> text }
	 & (old : Bytes) { bytes.concat(arrays.of(old, encoding.to_utf8(text))) }
	 & (_ : #Directory | #Nothing) { text }
}

// The names of what is directly in a directory, in order.
names = (tree : Tree, directory : String) -> Array[String] {
	parent = @if(directory == ".", "", directory)
	maps.keys(tree)
	|> arrays.filter((path) { paths.directory(path) == parent })
	|> arrays.map(paths.name)
}
