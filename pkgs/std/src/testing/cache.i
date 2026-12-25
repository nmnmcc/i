// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What 'i test' keeps of the tests that have passed. A test runs again if its code has changed, or anything that it has
// read from the real world. 'watched' notes what that is: the test gets services that do what those of the real world
// do, and write down each question with a digest of its answer. Asking the same questions again tells whether something
// has changed. As for 'go test', the files that count are those of the project, and what reaches a test in another way,
// such as over the network, is not noticed.

(
	std/arrays,
	(Bytes) = std/bytes,
	(#Console) = std/console,
	(if, show) = std/core,
	std/encoding,
	(catch) = std/failures,
	(#Files, FileError) = std/files,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	std/paths,
	(#Process) = std/process,
	(#Error, #Ok) = std/results,
	std/schema,
	(#Set) = std/sets,
	(cell) = std/states,
	std/strings,
)

(
	Kept,
	Question,
	watched,
	is_current,
	load,
	store,
)

--- C#
using System;
using System.Security.Cryptography;
using System.Threading.Tasks;
using I.Runtime;

// Identifies the bytes that 'parts' passes to its argument.
public static async ValueTask<string> Digest(Func<Func<Bytes, ValueTask>, ValueTask> parts)
{
    using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
    await parts(part =>
    {
        hash.AppendData(part.Memory.Span);
        return ValueTask.CompletedTask;
    });
    return Convert.ToHexString(hash.GetHashAndReset(), 0, 16);
}

--- i
// What a file of the project holds, whether there is one, and which names a directory has.
#Content = (String)
#Presence = (String)
#Listing = (String)

// The value of an environment variable.
#Variable = (String)

// The arguments of the program, and its input, which cannot be asked for again.
#Arguments = ()
#Input = ()

Question = #Content | #Presence | #Listing | #Variable | #Arguments | #Input

// What is known about a test that has passed: the code that has run, how long each of its steps took, and the questions
// that it has asked with digests of the answers.
Kept = (code = String, steps = Array[(name = String, milliseconds = Int)], asked = Array[(Question, String)])

question = @schema.of(
	#Content(schema.string),
	#Presence(schema.string),
	#Listing(schema.string),
	#Variable(schema.string),
	#Arguments(),
	#Input(),
)

file = schema.dictionary(@schema.of((
	code  = schema.string,
	steps = schema.array(@schema.of((name = schema.string, milliseconds = schema.int))),
	asked = schema.array(@schema.of((question, schema.string))),
)))

// The digest of the answer to a question.
answer = (question : Question) <- (files : #Files, process : #Process) -> String {
	question
	|> (#Content(path)) { of_failure(() { digest((emit) { files.read_chunks(path, emit) }) }) }
	 & (#Presence(path)) { show(files.exists(path)) }
	 & (#Listing(path)) { of_failure(() { of_texts(files.list(path)) }) }
	 & (#Variable(name)) { process.variable(name) |> (#Some(value)) { of_texts(arrays.of(value)) } & (#None()) { "" } }
	 & (#Arguments()) { of_texts(process.arguments()) }
	 & (#Input()) { "" }
}

of_texts = (texts : Array[String]) -> String {
	digest((emit : (Bytes) -> ()) { arrays.each(texts, (text) { emit(encoding.to_utf8(show(text))) }) })
}

// What the system says about a failure can differ from one time to the next, so only its kind counts.
of_failure = [N](body : () <- (..N, #Fail[FileError]) -> String) -> String {
	catch(body)
	|> (#Ok(found)) { found }
	 & (#Error(files.#NotFound(_))) { "not found" }
	 & (#Error(files.#Denied(_))) { "denied" }
	 & (#Error(files.#IoError(_, _))) { "failed" }
}

// The path of a file of the project, from its directory, in which the tests run. Another file, such as a temporary one,
// has none.
inside = (path : String) -> Option[String] {
	found = paths.relative(".", path)
	@if(paths.is_absolute(found) || found == ".." || strings.starts_with(found, "../"), #None(), #Some(found))
}

// Runs 'body' with services that note what it asks. What a file holds after the test has written it says nothing about
// the real world.
watched = [A, N](
	console : #Console,
	files   : #Files,
	process : #Process,
	body    : (#Console, #Files, #Process) <- (..N) -> A,
) -> (value = A, asked = Array[(Question, String)]) {
	start = (asked = maps.empty[Question, String](), own = sets.empty[Question]())
	cell(start, (get : () -> Notes, _ : (Notes) -> (), update : ((Notes) -> Notes) -> Notes) {
		ask = (question : Question) {
			before = get()
			@if(maps.contains_key(before.asked, question) || sets.contains(before.own, question), (), {
				found = answer(question) <- (files, process)
				_ = update((notes) {
					@if(maps.contains_key(notes.asked, question), notes, (..notes, asked = maps.insert(notes.asked, question, found)))
				})
				()
			})
		}
		ask_file = (kind : (String) -> Question, path : String) {
			inside(path) |> (#Some(path)) { ask(kind(path)) } & (#None()) { () }
		}
		// The test has made the file what it is, or removed it.
		own = (path : String) {
			inside(path)
			|> (#Some(path)) {
				_ = update((notes) { (..notes, own = sets.add(sets.add(notes.own, #Content(path)), #Presence(path))) })
				()
			}
			 & (#None()) { () }
		}
		value = body(
			#Console(
				write       = console.write,
				write_error = console.write_error,
				read_line = () -> Option[String] {
					ask(#Input())
					console.read_line()
				},
				read_all = () -> String {
					ask(#Input())
					console.read_all()
				},
			),
			#Files(
				read = (path : String) -> String {
					ask_file(#Content, path)
					files.read(path)
				},
				read_bytes = (path : String) -> Bytes {
					ask_file(#Content, path)
					files.read_bytes(path)
				},
				read_chunks = [N](path : String, consume : (Bytes) <- (..N) -> ()) {
					ask_file(#Content, path)
					files.read_chunks(path, consume)
				},
				exists = (path : String) -> Bool {
					ask_file(#Presence, path)
					files.exists(path)
				},
				list = (path : String) -> Array[String] {
					ask_file(#Listing, path)
					files.list(path)
				},
				write = (path : String, text : String) {
					files.write(path, text)
					own(path)
				},
				write_bytes = (path : String, data : Bytes) {
					files.write_bytes(path, data)
					own(path)
				},
				write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
					files.write_chunks(path, produce)
					own(path)
				},
				append = (path : String, text : String) {
					ask_file(#Content, path)
					files.append(path, text)
					own(path)
				},
				delete = (path : String) {
					files.delete(path)
					own(path)
				},
				create_directory = (path : String) {
					files.create_directory(path)
					own(path)
				},
			),
			#Process(
				arguments = () -> Array[String] {
					ask(#Arguments())
					process.arguments()
				},
				variable = (name : String) -> Option[String] {
					ask(#Variable(name))
					process.variable(name)
				},
				exit = process.exit,
			),
		)
		(value = value, asked = maps.to_array(get().asked))
	})
}

Notes = (asked = #Map[Question, String], own = #Set[Question])

// Whether every question that the test has asked still has the same answer.
is_current = (kept : Kept) -> Bool {
	arrays.forall(kept.asked, ((question, found)) { question != #Input() && answer(question) == found })
}

// What an earlier run has kept, by the names of the tests. A file that cannot be read holds nothing.
load = (path : String) <- (files : #Files) -> #Map[String, Kept] {
	catch(() { schema.parse(file, files.read(path)) }) |> (#Ok(found)) { found } & (#Error(_)) { maps.empty() }
}

store = (path : String, kept : #Map[String, Kept]) <- (files : #Files) {
	files.create_directory(paths.directory(path))
	files.write(path, schema.stringify(file, kept))
}
