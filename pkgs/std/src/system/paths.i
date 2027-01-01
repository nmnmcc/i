// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Paths of files, as text. Nothing here reads the file system; 'std/system/files' does. The separator is '/' on every
// platform. Windows, which accepts it, also has '\', and a path that has it is given back with '/'.
//
//     source = paths.join("src", "main.i")                        // "src/main.i"
//     compiled = paths.name(paths.with_extension(source, ".o")) // "main.o"

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(if) = std/core,
	std/data/strings,
	(#None, #Some) = std/options,
)

(
	join,
	directory,
	name,
	stem,
	extension,
	with_extension,
	is_absolute,
	normalize,
	relative,
	segments,
)

// join returns the parts joined with separators, such as 'paths.join("src", "main.i")'. A part that is absolute
// replaces what is before it.
join = (..parts : String) -> String { combined(arrays.of(..parts)) }

// directory returns the path without its last part, or "" if it has one part only.
directory = (path : String) -> String { parent(path) }

combined = (parts : Array[String]) -> String {
	arrays.fold(parts, "", (before, part) {
		@if(
			before == "" || is_absolute(part),
			part,
			@if(part == "" || strings.ends_with(before, "/"), before <> part, before <> "/" <> part),
		)
	})
}

parent = (path : String) -> String {
	strings.last_index_of(path, "/")
	|> (#None()) { "" }
	 & (#Some(0)) { @if(path == "/", "", "/") }
	 & (#Some(end)) { strings.take(path, end) }
}

// name returns the last part of a path.
name = (path : String) -> String {
	strings.last_index_of(path, "/") |> (#None()) { path } & (#Some(at)) { strings.skip(path, at + 1) }
}

// stem returns the last part without its extension.
stem = (path : String) -> String {
	text = name(path)
	strings.last_index_of(text, ".") |> (#None()) { text } & (#Some(at)) { strings.take(text, at) }
}

// extension returns the last extension, including the dot.
extension = (path : String) -> String {
	text = name(path)
	strings.last_index_of(text, ".")
	|> (#None()) { "" }
	 & (#Some(at)) { @if(at == strings.length(text) - 1, "", strings.skip(text, at)) }
}

// with_extension replaces the extension of 'path'.
with_extension = (path : String, extension : String) -> String {
	text = name(path)
	root = strings.take(path, strings.length(path) - strings.length(text))
	separator = @if(extension == "" || strings.starts_with(extension, "."), "", ".")
	@if(path == "", "", root <> stem(text) <> separator <> extension)
}

// is_absolute reports whether the path starts at the root.
is_absolute = (path : String) -> Bool { strings.starts_with(path, "/") }

// segments returns the nonempty parts of a path.
segments = (path : String) -> Array[String] { arrays.filter(strings.split(path, "/"), (part) { part != "" }) }

// normalize removes extra separators, the current directory, and parts cancelled by a parent directory.
normalize = (path : String) -> String {
	root = is_absolute(path)
	empty : List[String] = #Nil()
	kept = arrays.fold(segments(path), empty, (before, part) {
		part
		|> (".") { before }
		 & ("..") {
			before
			|> (#Cons(last, rest) ? last != "..") { rest }
			 & (_) { @if(root, before, #Cons(part, before)) }
		 }
		 & (_) { #Cons(part, before) }
	})
	text = strings.join(lists.to_array(lists.reverse(kept)), "/")
	@if(root, "/" <> text, @if(text == "", ".", text))
}

// relative returns the path from directory 'from' to 'to'. An empty path is the current directory.
relative = (from : String, to : String) -> String {
	start = normalize(from)
	end = normalize(to)
	@if(is_absolute(start) != is_absolute(end), end, {
		left = @if(start == ".", arrays.of(), segments(start))
		right = @if(end == ".", arrays.of(), segments(end))
		first = common(left, right, 0)
		up = arrays.init(arrays.length(left) - first, (_) { ".." })
		normalize(strings.join(arrays.append(up, arrays.skip(right, first)), "/"))
	})
}

common = (left : Array[String], right : Array[String], index : Int) -> Int {
	@if(
		index < arrays.length(left) && index < arrays.length(right) && arrays.at(left, index) == arrays.at(right, index),
		common(left, right, index + 1),
		index,
	)
}
