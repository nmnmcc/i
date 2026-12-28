// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What 'i test' keeps of the tests that have passed. A test runs again if its code has changed, or anything that it has
// read from the real world. 'watched' notes what that is: the test gets services that do what those of the real world
// do, and write down each question with a digest of its answer. Asking the same questions again tells whether something
// has changed. As for 'go test', the files that count are those of the project, and what reaches a test in another way,
// such as over the network, is not noticed.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	std/concurrency/scopes,
	(cell) = std/concurrency/states,
	(if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Command, #Commands, #Finished, #Running) = std/system/commands,
	(#Console) = std/system/console,
	(#Files, FileError) = std/system/files,
	std/system/paths,
	(#Process) = std/system/process,
)

(
	Kept,
	Question,
	watched,
	is_current,
	load,
	store,
)

--- csharp pure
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
// What a file of the project holds, whether there is one, which names a directory has, and what is known of a path.
#Content = (String)
#Presence = (String)
#Listing = (String)
#Status = (String)

// The value of an environment variable.
#Variable = (String)

// The arguments of the program, its input, and what other programs do, which cannot be asked for again.
#Arguments = ()
#Input = ()

Question = #Content | #Presence | #Listing | #Status | #Variable | #Arguments | #Input

// What is known about a test that has passed: the code that has run, how long each of its steps took, and the questions
// that it has asked with digests of the answers.
Kept = (code = String, steps = Array[(name = String, milliseconds = Int)], asked = Array[(Question, String)])

file = @schemas.of[#Map[String, Kept]]()

// The digest of the answer to a question.
answer = (question : Question) <- (files : #Files, process : #Process) -> String {
	question
	|> (#Content(path)) { of_failure(() { digest((emit) { files.read_chunks(path, emit) }) }) }
	 & (#Presence(path)) { show(files.exists(path)) }
	 & (#Listing(path)) { of_failure(() { of_texts(files.list(path)) }) }
	 & (#Status(path)) {
		of_failure(() {
			found = files.stat(path)
			of_texts(arrays.of(show((found.is_directory, found.size, found.modified))))
		})
	 }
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
	 & (#Error(files.#NotFound(..))) { "not found" }
	 & (#Error(files.#Denied(..))) { "denied" }
	 & (#Error(files.#IoFailed(..))) { "failed" }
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
	console  : #Console,
	files    : #Files,
	process  : #Process,
	commands : #Commands,
	body     : (#Console, #Files, #Process, #Commands) <- (..N) -> A,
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
				_ = update((notes) {
					(..notes, own = sets.add(sets.add(sets.add(notes.own, #Content(path)), #Presence(path)), #Status(path)))
				})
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
				read_chunks = [N](path : String, action : (Bytes) <- (..N) -> ()) {
					ask_file(#Content, path)
					files.read_chunks(path, action)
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
				read_lines = [N](path : String, action : (String) <- (..N) -> ()) {
					ask_file(#Content, path)
					files.read_lines(path, action)
				},
				stat = (path : String) -> files.#Stat {
					ask_file(#Status, path)
					files.stat(path)
				},
				copy = (from : String, to : String) {
					ask_file(#Content, from)
					files.copy(from, to)
					own(to)
				},
				rename = (from : String, to : String) {
					ask_file(#Content, from)
					files.rename(from, to)
					own(from)
					own(to)
				},
				delete_all = (path : String) {
					files.delete_all(path)
					own(path)
				},
				temporary_directory = files.temporary_directory,
				// What happens to files cannot be asked for again.
				watch = (path : String) <- (_ : scopes.#Scope) {
					ask(#Input())
					files.watch(path)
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
			#Commands(
				run = (command : #Command, input : String) -> #Finished {
					ask(#Input())
					commands.run(command, input)
				},
				status = (command : #Command) -> Int {
					ask(#Input())
					commands.status(command)
				},
				start = (command : #Command) <- (_ : scopes.#Scope) -> #Running {
					ask(#Input())
					commands.start(command)
				},
			),
		)
		(value = value, asked = maps.to_array(get().asked))
	})
}

Notes = (asked = #Map[Question, String], own = #Set[Question])

// Whether every question that the test has asked still has the same answer.
is_current = (kept : Kept) -> Bool {
	arrays.all(kept.asked, ((question, found)) { question != #Input() && answer(question) == found })
}

// What an earlier run has kept, by the names of the tests. A file that cannot be read holds nothing.
load = (path : String) <- (files : #Files) -> #Map[String, Kept] {
	catch(() { schemas.parse(file, files.read(path)) }) |> (#Ok(found)) { found } & (#Error(_)) { maps.empty() }
}

store = (path : String, kept : #Map[String, Kept]) <- (files : #Files) {
	files.create_directory(paths.directory(path))
	files.write(path, schemas.stringify(file, kept))
}
