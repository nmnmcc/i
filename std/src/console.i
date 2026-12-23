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

// Runs 'body' with a console that reads 'input' and keeps what is written.
capture = [A, N](input : String, body : () <- (..N, #Console) -> A) -> (value = A, output = String, errors = String) {
	cell(input, (rest : () -> String, set_rest : (String) -> ()) {
		cell(#Nil(), (out : () -> List[String], set_out : (List[String]) -> ()) {
			cell(#Nil(), (err : () -> List[String], set_err : (List[String]) -> ()) {
				value = body() <- (#Console(
					write       = (text : String) { set_out(#Cons(text, out())) },
					write_error = (text : String) { set_err(#Cons(text, err())) },
					read_line   = () -> Option[String] { next_line(rest, set_rest) },
					read_all = () -> String {
						text = rest()
						set_rest("")
						text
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

next_line = (rest : () -> String, set_rest : (String) -> ()) -> Option[String] {
	text = rest()
	strings.length(text) == 0 |> (#True()) { #None() } & (#False()) {
		strings.index_of(text, "\n") |> (#None()) {
			set_rest("")
			#Some(text)
		} & (#Some(end)) {
			set_rest(strings.slice(text, end + 1, strings.length(text)))
			#Some(strings.slice(text, 0, end))
		}
	}
}
