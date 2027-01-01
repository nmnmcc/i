// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The console: standard input, output, and error. '#Console' is the service that has them. 'print' needs it, and a
// function that reads names it:
//
//     name = () <- (console : #Console) -> String { options.default_value(console.read_line(), "") }
//
// 'main' receives 'live', the console of the process. A test provides another one, such as 'capture'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	std/concurrency/states,
	(if) = std/core,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	#Console(..),
	live,
	print,
	print_error,
	capture,
	silent,
)

line = () <- (_ : #Foreign) -> Option[String] { read_line() |> arrays.first }

write : (String) <- (#Foreign) -> () = @extern("i_p_write", pure = #True())
write_error : (String) <- (#Foreign) -> () = @extern("i_p_write_error", pure = #True())
read_line : () <- (#Foreign) -> Array[String] = @extern("i_p_read_line", pure = #True())
read_to_end : () <- (#Foreign) -> String = @extern("i_p_read_to_end", pure = #True())

// A #Console is standard input, output, and error.
#Console = (
	// Writes to standard output, without a line break.
	write = (String) -> (),
	// Writes to standard error, without a line break.
	write_error = (String) -> (),
	// The next line of standard input, without its line break, or '#None' at the end of the input.
	read_line = () -> Option[String],
	// The rest of standard input.
	read_all = () -> String,
)

// live returns the console of the process.
live = () <- (foreign : #Foreign) -> #Console {
	#Console(
		write       = (text) { write(text) <- (foreign) },
		write_error = (text) { write_error(text) <- (foreign) },
		read_line   = () { line() <- (foreign) },
		read_all    = () { read_to_end() <- (foreign) },
	)
}

// print writes 'text' and a line break to standard output.
print = (text : String) <- (console : #Console) -> () { console.write(text <> "\n") }

// print_error writes 'text' and a line break to standard error.
print_error = (text : String) <- (console : #Console) -> () { console.write_error(text <> "\n") }

// The line that was read last, and the input that is left.
Input = (line = Option[String], rest = String)

// capture runs 'body' with a console that reads 'input' and keeps what is written to standard output and to standard
// error, and returns it with the result of 'body'. As 'live' does, 'read_line' returns a line without its "\n" or
// "\r\n".
capture = [A, N](input : String, body : () <- (..N, #Console) -> A) -> (value = A, output = String, errors = String) {
	start : Input = (line = #None(), rest = input)
	nothing : List[String] = #Nil()
	states.cell(start, (_, _, update) {
		states.cell(nothing, (output, _, add_output) {
			states.cell(nothing, (errors, _, add_error) {
				value = body() <- (#Console(
					write = (text) {
						_ = add_output((parts) { #Cons(text, parts) })
						()
					},
					write_error = (text) {
						_ = add_error((parts) { #Cons(text, parts) })
						()
					},
					read_line = () { update((before) { next_line(before.rest) }).line },
					// The update makes what is left the line, so there is one.
					read_all = () { options.or_panic(update((before) { (line = #Some(before.rest), rest = "") }).line) },
				))
				(value = value, output = joined(output()), errors = joined(errors()))
			})
		})
	})
}

// silent runs 'body' with a console that has no input and discards what is written.
silent = [A, N](body : () <- (..N, #Console) -> A) -> A {
	body() <- (#Console(
		write       = (_) { () },
		write_error = (_) { () },
		read_line   = () { #None() },
		read_all    = () { "" },
	))
}

// The parts were added at the front.
joined = (parts : List[String]) -> String { strings.join(arrays.reverse(lists.to_array(parts)), "") }

// The next line of the text, and what is left after it.
next_line : (String) -> Input =
	  ("") { (line = #None(), rest = "") }
	& (text) {
		strings.index_of(text, "\n")
		|> (#None()) { (line = #Some(without_return(text)), rest = "") }
		 & (#Some(end)) {
			line = without_return(strings.slice(text, 0, end))
			(line = #Some(line), rest = strings.slice(text, end + 1, strings.length(text)))
		 }
	}

// A line without the '\r' of a line break "\r\n".
without_return = (line : String) -> String {
	@if(strings.ends_with(line, "\r"), strings.slice(line, 0, strings.length(line) - 1), line)
}
