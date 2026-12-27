// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The console: standard input, output, and error. '#Console' is the service that has them. 'print' needs it, and a
// function that reads names it:
//
//     name = () <- (console : #Console) -> String { console.read_line() |> (#Some(line)) { line } & (#None()) { "" } }
//
// 'main' receives 'live', the console of the process. A test provides another one, such as 'capture'.

(
	std/collections/arrays,
	(#Cons, #Nil, List, to_array) = std/collections/lists,
	(cell) = std/concurrency/states,
	std/data/strings,
	(csharp) = std/languages,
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

--- csharp
using System;
using System.IO;
using System.Threading.Tasks;
using I.Runtime;

public static ValueTask Write(string text) => Write(global::System.Console.Out, text);

public static ValueTask WriteError(string text) => Write(global::System.Console.Error, text);

// As in Go, the tasks that write take turns, so at most one thread waits for whoever reads. Both streams have the same
// turn, because .NET writes to one of them at a time.
private static readonly Permits writing = new(1);

private static async ValueTask Write(TextWriter stream, string text)
{
    await writing.Take();
    try
    {
        stream.Write(text);
    }
    finally
    {
        writing.Give();
    }
}

public static async ValueTask<Option<string>> Line() =>
    await Input.Take(true) is string line ? new Some<string>(line) : new None();

public static async ValueTask<string> ReadToEnd() => await Input.Take(false) ?? "";

// Standard input. Reading it blocks a thread, so one task reads at a time, on a thread that is not of the scheduler. A
// task that is cancelled stops waiting, and what arrives later is for the next one that asks.
private static class Input
{
    private static readonly Permits turn = new(1);
    // Each wait for input crosses to another thread and back, so each takes as much as there is, up to this.
    private const int Chunk = 64 * 1024;
    private static readonly StreamReader stream =
        new(global::System.Console.OpenStandardInput(), global::System.Console.InputEncoding, false, Chunk);
    private static char[] buffer = new char[Chunk];
    private static int start, end;
    private static Task<int> reading;

    // The next line or all that is left, or null at the end.
    public static async ValueTask<string> Take(bool line)
    {
        await turn.Take();
        try
        {
            var searched = 0;
            while (true)
            {
                var at = line ? Array.IndexOf(buffer, '\n', start + searched, end - start - searched) : -1;
                searched = end - start;
                if (at < 0 && await More()) continue;
                if (start == end) return null;
                var stop = at < 0 ? end : at;
                var text = new string(buffer, start, stop - start);
                start = at < 0 ? end : at + 1;
                return line && text.EndsWith('\r') ? text[..^1] : text;
            }
        }
        finally
        {
            turn.Give();
        }
    }

    // Waits for more of the input, and says whether there was any.
    private static async ValueTask<bool> More()
    {
        if (reading == null)
        {
            Array.Copy(buffer, start, buffer, 0, end - start);
            end -= start;
            start = 0;
            if (end == buffer.Length) Array.Resize(ref buffer, 2 * end);
            reading = Task.Run(() => stream.Read(buffer, end, buffer.Length - end));
        }
        var count = await reading.WaitAsync(Fiber.Cancellation);
        reading = null;
        end += count;
        return count > 0;
    }
}

--- i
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

// The console of the process.
live = () <- (foreign : #Foreign) -> #Console {
	#Console(
		write       = (text : String) { write(text) <- (foreign) },
		write_error = (text : String) { write_error(text) <- (foreign) },
		read_line   = () -> Option[String] { line() <- (foreign) },
		read_all    = () -> String { read_to_end() <- (foreign) },
	)
}

// Writes a line to standard output.
print = (text : String) <- (console : #Console) -> () { console.write(text <> "\n") }

// Writes a line to standard error.
print_error = (text : String) <- (console : #Console) -> () { console.write_error(text <> "\n") }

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
