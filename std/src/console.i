// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The console: standard input, output, and error. A function that uses it needs '#Console', so its type says so.
// 'main' receives the real console; a test provides another one, such as 'capture'.

(
	std/arrays,
	(#Cons, #Nil, List, to_array) = std/lists,
	(#None, #Some, Option) = std/options,
	(cell) = std/states,
	std/strings,
)

(
	#Console(..),
	print,
	write,
	print_error,
	read_line,
	read_all,
	capture,
	silent,
)

#Console = (
	write       = (String) -> (),
	write_error = (String) -> (),
	read_line   = () -> Option[String],
	read_all    = () -> String,
)

// Writes a line to standard output.
print = (text : String) <- (console : #Console) -> () { console.write(text <> "\n") }

// Writes to standard output without a line break.
write = (text : String) <- (console : #Console) -> () { console.write(text) }

// Writes a line to standard error.
print_error = (text : String) <- (console : #Console) -> () { console.write_error(text <> "\n") }

// The next line of standard input, without its line break, or '#None' at the end of the input.
read_line = () <- (console : #Console) -> Option[String] { console.read_line() }

// The rest of standard input.
read_all = () <- (console : #Console) -> String { console.read_all() }

// The line that was read last, and the input that is left.
Input = (line = Option[String], rest = String)

// Runs 'body' with a console that reads 'input' and keeps what is written.
capture = [A, N](input : String, body : () <- (..N, #Console) -> A) -> (value = A, output = String, errors = String) {
	start = (line = #None(), rest = input)
	cell(start, (_ : () -> Input, _ : (Input) -> (), read : ((Input) -> Input) -> Input) {
		cell(#Nil(), (out : () -> List[String], _ : (List[String]) -> (), add_out : ((List[String]) -> List[String]) -> List[String]) {
			cell(#Nil(), (err : () -> List[String], _ : (List[String]) -> (), add_err : ((List[String]) -> List[String]) -> List[String]) {
				value = body() <- (#Console(
					write = (text : String) {
						_ = add_out((parts : List[String]) -> List[String] { #Cons(text, parts) })
						()
					},
					write_error = (text : String) {
						_ = add_err((parts : List[String]) -> List[String] { #Cons(text, parts) })
						()
					},
					read_line = () -> Option[String] { read((left : Input) -> Input { next_line(left.rest) }).line },
					read_all = () -> String {
						read((left : Input) -> Input { (line = #Some(left.rest), rest = "") }).line
						|> (#Some(text)) { text }
						 & (#None()) { "" }
					},
				))
				(value = value, output = joined(out()), errors = joined(err()))
			})
		})
	})
}

// Runs 'body' with a console that has no input and discards what is written.
silent = [A, N](body : () <- (..N, #Console) -> A) -> A {
	body() <- (#Console(
		write       = (_ : String) { () },
		write_error = (_ : String) { () },
		read_line   = () -> Option[String] { #None() },
		read_all    = () -> String { "" },
	))
}

// The parts were added at the front.
joined = (parts : List[String]) -> String { strings.join(arrays.reverse(to_array(parts)), "") }

next_line = (text : String) -> Input {
	strings.length(text) == 0 |> (#True()) { (line = #None(), rest = "") } & (#False()) {
		strings.index_of(text, "\n")
		|> (#None()) { (line = #Some(text), rest = "") }
		 & (#Some(end)) {
			(line = #Some(strings.slice(text, 0, end)), rest = strings.slice(text, end + 1, strings.length(text)))
		 }
	}
}
