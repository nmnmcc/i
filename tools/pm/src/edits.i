// SPDX-License-Identifier: GPL-3.0-or-later

// Change a dependency without rewriting comments, whitespace or unrelated tables.
// The manifest has already been parsed. Only the source ranges are needed here.

(
	set,
	remove,
	is_inline,
)

Line = (start = Int, end = Int, next = Int, value = Int, key = Array[String], table = Bool)

// A quoted dot is part of the key. Quoted strings in a value can also contain '#' and newlines.
parts = (key : String) -> Array[String] {
	tokens = regex.find_all(key, "\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*'|[A-Za-z0-9_-]+")
	arrays.map(tokens, (token) {
		word = token.text
		strings.at(word, 0)
		|> ("'") { strings.slice(word, 1, strings.length(word) - 2) }
		 & ("\"") { catch(() { json.parse(word) }) |> (#Ok(text : String)) { text } & (_) { word } }
		 & (_) { word }
	})
}

lines = (text : String) -> Array[Line] {
	size = strings.length(text)
	has = (i : Int, ch : String) { i < size && strings.at(text, i) == ch }
	space = (i : Int) -> Int { @if(has(i, " ") || has(i, "\t") || has(i, "\r"), space(i + 1), i) }
	comment = (i : Int) -> Int { @if(i == size || has(i, "\n"), i, comment(i + 1)) }
	quoted = (i : Int, quote : String, triple : Bool) -> Int {
		after = (j : Int) -> Int { @if(has(j, quote), after(j + 1), j) }
		i
		|> (_ ? i >= size) { size }
		 & (_ ? quote == "\"" && has(i, "\\")) { quoted(i + 2, quote, triple) }
		 & (_ ? has(i, quote) && not(triple)) { i + 1 }
		 & (_ ? has(i, quote) && has(i + 1, quote) && has(i + 2, quote)) { after(i + 3) }
		 & (_) { quoted(i + 1, quote, triple) }
	}
	// The end of the value, the start of the next line, and the first '=' outside a string.
	scan = (i : Int, depth : Int, end : Int, equal : Int) -> (Int, Int, Int) {
		at = space(i)
		ch = @if(at < size, strings.at(text, at), "\n")
		ch
		|> ("\n" ? depth == 0 || at == size) { (end, math.min(at + 1, size), equal) }
		 & ("#") { scan(comment(at), depth, end, equal) }
		 & (_ ? ch == "\"" || ch == "'") {
			triple = has(at + 1, ch) && has(at + 2, ch)
			next = quoted(at + @if(triple, 3, 1), ch, triple)
			scan(next, depth, next, equal)
		 }
		 & (_) {
			level = @if(ch == "{" || ch == "[", depth + 1, @if(ch == "}" || ch == "]", depth - 1, depth))
			scan(at + 1, level, at + 1, @if(ch == "=" && equal < 0, at, equal))
		 }
	}
	read = (start : Int, found : List[Line]) -> Array[Line] {
		@if(start >= size, lists.to_array(lists.reverse(found)), {
			(end, next, equal) = scan(start, 0, start, -1)
			@if(end == start, read(next, found), {
				key = parts(strings.slice(text, start, @if(equal < 0, end, equal) - start))
				line = (start = start, end = end, next = next, value = space(equal + 1), key = key, table = equal < 0)
				read(next, #Cons(line, found))
			})
		})
	}
	read(0, #Nil())
}

// A dotted assignment before the first table already declares its parent.
root_keys = (rows : Array[Line]) -> Array[Line] {
	arrays.take_while(rows, (row) { not(row.table) })
}

// is_inline reports whether the document writes 'dependencies' as a value.
is_inline = (text : String) -> Bool {
	arrays.exists(root_keys(lines(text)), (line) { line.key == arrays.of("dependencies") })
}

Change = (start = Int, end = Int, table = Bool, value = Option[(Int, Int)])

// A dotted key occupies its own line. A dependency table also owns the assignments up to the next table.
ranges = (rows : Array[Line], name : String) -> Array[Change] {
	walk = (i : Int, section : Array[String], found : List[Change]) -> Array[Change] {
		arrays.get(rows, i)
		|> (#None()) { lists.to_array(found) }
		 & (#Some(line)) {
			key = @if(line.table, line.key, arrays.append(section, line.key))
			is_target = arrays.take(key, 2) == arrays.of("dependencies", name)
			inside = arrays.take(section, 2) == arrays.of("dependencies", name)
			next = (changes : List[Change]) { walk(i + 1, @if(line.table, line.key, section), changes) }
			@if(not(is_target), next(found), {
				found
				|> (#Cons(previous, older) ? inside && not(line.table)) {
					next(#Cons((..previous, end = line.next), older))
				}
				 & (_) {
					simple = not(line.table) && arrays.length(key) == 2
					value = @if(simple, #Some((line.value, line.end)), #None())
					next(#Cons((start = line.start, end = line.next, table = line.table, value = value), found))
				 }
			})
		 }
	}
	walk(0, arrays.of(), #Nil())
}

blank = (text : String) -> Bool { strings.ends_with(text, "\n\n") || strings.ends_with(text, "\n\r\n") }

without = (text : String, changes : Array[Change]) -> String {
	arrays.fold(changes, text, (result, change) {
		before = strings.take(result, change.start)
		after = strings.skip(result, change.end)
		trim = change.table && blank(before) && { after == "" || strings.starts_with(after, "\n") || strings.starts_with(after, "\r") }
		count = @if(strings.ends_with(before, "\r\n"), 2, 1)
		@if(trim, strings.take(before, strings.length(before) - count), before) <> after
	})
}

// remove returns the text without the dependency 'name'.
remove = (text : String, name : String) -> String { without(text, ranges(lines(text), name)) }

// set replaces the value of a dependency, or adds it below the last item in the table.
set = (text : String, name : String, value : String) -> String {
	rows = lines(text)
	changes = ranges(rows, name)
	arrays.first(changes)
	|> (#Some((value = #Some((start, end)), ..)) ? arrays.length(changes) == 1) {
		strings.take(text, start) <> value <> strings.skip(text, end)
	}
	 & (_) {
		rest = without(text, changes)
		newline = @if(strings.contains(text, "\r\n"), "\r\n", "\n")
		key = @if(regex.is_match(name, "^[A-Za-z0-9_-]+$"), name, json.stringify(name))
		left = lines(rest)
		dotted = arrays.filter(root_keys(left), (item) { arrays.first(item.key) == #Some("dependencies") })
		prefix = @if(arrays.is_empty(dotted), "", "dependencies.")
		line = prefix <> key <> " = " <> value <> newline
		last = options.map(arrays.last(dotted), (item) { item.next })
		(_, at) = arrays.fold(left, (#False(), last), ((inside : Bool, last : Option[Int]), item) -> (Bool, Option[Int]) {
			in_table = @if(item.table, item.key == arrays.of("dependencies"), inside)
			(in_table, @if(in_table, #Some(item.next), last))
		})
		at
		|> (#Some(index)) {
			before = strings.take(rest, index)
			before <> @if(strings.ends_with(before, "\n"), "", newline) <> line <> strings.skip(rest, index)
		}
		 & (#None()) {
			sep = @if(rest == "" || blank(rest), "", @if(strings.ends_with(rest, "\n"), newline, newline <> newline))
			rest <> sep <> "[dependencies]" <> newline <> line
		 }
	 }
}
