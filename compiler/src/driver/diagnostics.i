// SPDX-License-Identifier: GPL-3.0-or-later

// Order diagnostics by file name, then by source position. Columns count
// UTF-16 code units. A supplementary character gets just one space under it.

(
	(#Place) = compiler/core,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
)

(
	describe,
	report,
)

identifier = (rule : String) -> String {
	@if(rule == "", "i", "I" <> strings.concat(arrays.map(strings.split(rule, "."), (part) { strings.pad_start(part, 2, "0") })))
}

excerpt = (text : String, at : #Place) -> String {
	line = options.default_value(arrays.get(strings.split(text, "\n"), at.line - 1), "")
	end = options.default_value(strings.index_of(line, "\r"), strings.length(line))
	s = strings.take(line, end)
	@if(end == 0 || at.column <= 0 || end > 300 || bytes.length(encoding.to_utf8(s)) > 300, "", {
		prefix = strings.codes(strings.take(s, at.column - 1))
		spaces = arrays.choose(prefix, (c) {
			c
			|> (9) { #Some("\t") }
			 & (_ ? c >= 56320 && c < 57344) { #None() }
			 & (_) { #Some(" ") }
		})
		"    " <> s <> "\n    " <> strings.concat(spaces) <> "^\n"
	})
}

// describe limits a report to ten faults. The caller supplies the source
// for a file number, including files with incomplete imports.
describe = [N](errors : Array[#Fault], source : (Int) <- (..N) -> (String, String)) -> String {
	location = (fault : #Fault) {
		fault.at
		|> (#Some(at)) { (source(at.file).0, at.line, at.column) }
		 & (#None()) { ("", 0, 0) }
	}
	ordered = arrays.sort_by(errors, location)
	lines = arrays.map(arrays.take(ordered, 10), (fault) {
		message = identifier(fault.rule) <> ": " <> fault.message <> "\n"
		fault.at
		|> (#Some(at)) {
			(path, text) = source(at.file)
			prefix = @if(path == "", "", path <> ":" <> show(at.line) <> ":" <> show(at.column) <> ": ")
			prefix <> message <> excerpt(text, at)
		}
		 & (#None()) { message }
	})
	more = arrays.length(errors) - 10
	suffix = @if(more <= 0, "", "error: " <> show(more) <> @if(more == 1, " more error is", " more errors are") <> " not shown.\n")
	strings.concat(lines) <> suffix
}

// report prints diagnostics for an open module graph.
report = (input : String, errors : Array[#Fault]) <- (_ : #Modules, console : #Console) -> () {
	console.write_error(describe(errors, (id) {
		id
		|> (-1) { (input, "") }
		 & (_ ? id < 0) { ("", "") }
		 & (_) {
			m = modules.module(id)
			(m.file, m.text)
		 }
	}))
}
