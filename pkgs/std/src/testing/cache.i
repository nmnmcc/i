// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What 'i test' keeps of the tests that have passed. A test runs again if its code has changed, or anything that it has
// read from the real world. 'watched' notes what that is: the test gets services that do what those of the real world
// do, and write down each question with a digest of its answer. Asking the same questions again tells whether something
// has changed. As for 'go test', the files that count are those of the project, and what reaches a test in another way,
// such as over the network, is not noticed.
//
// Not for other packages: only 'std/testing' uses it.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	std/concurrency/scopes,
	std/concurrency/states,
	(if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/system/commands,
	(#Console) = std/system/console,
	(#Files) = std/system/files,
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

// Question is what a test has asked of the real world, which can answer differently later.
Question = #Content | #Presence | #Listing | #Status | #Variable | #Arguments | #Input

// Kept is what is known about a test that has passed: the code that has run, how long each of its steps took, and the
// questions that it has asked with digests of the answers.
Kept = (code = String, steps = Array[(name = String, milliseconds = Int)], asked = Array[(Question, String)])

file_schema = @schemas.of[#Map[String, Kept]]()

// The digest of the answer to a question.
answer = (question : Question) <- (files : #Files, process : #Process) -> String {
	question
	|> (#Content(path)) { or_failure_kind(() { digest((emit) { files.read_chunks(path, emit) }) }) }
	 & (#Presence(path)) { show(files.exists(path)) }
	 & (#Listing(path)) { or_failure_kind(() { digest_texts(files.list(path)) }) }
	 & (#Status(path)) {
		or_failure_kind(() {
			found = files.stat(path)
			digest_texts(arrays.of(show((found.is_directory, found.size, found.modified))))
		})
	 }
	 & (#Variable(name)) { process.variable(name) |> (#Some(value)) { digest_texts(arrays.of(value)) } & (#None()) { "" } }
	 & (#Arguments()) { digest_texts(process.arguments()) }
	 & (#Input()) { "" }
}

digest_texts = (texts : Array[String]) -> String {
	digest((emit : (Bytes) -> ()) { arrays.each(texts, (text) { emit(encoding.to_utf8(show(text))) }) })
}

// What 'body' returns, or the kind of what it raises. What the system says about a failure can differ from one time to
// the next, so only the kind counts.
or_failure_kind = [N](body : () <- (..N, #Fail[files.FileError]) -> String) -> String {
	catch(body)
	|> (#Ok(found)) { found }
	 & (#Error(files.#NotFound(..))) { "not found" }
	 & (#Error(files.#Denied(..))) { "denied" }
	 & (#Error(files.#IoFailed(..))) { "failed" }
}

// The path of a file of the project, from its directory, in which the tests run. Another file, such as a temporary one,
// has none.
project_path = (path : String) -> Option[String] {
	relative = paths.relative(".", path)
	@if(paths.is_absolute(relative) || relative == ".." || strings.starts_with(relative, "../"), #None(), #Some(relative))
}

// watched runs 'body' with services that note what it asks, and returns what it asked, with digests of the answers.
// What a file holds after 'body' has written it says nothing about the real world, so it is not noted.
watched = [A, N](
	console : #Console,
	files   : #Files,
	process : #Process,
	runner  : commands.#Commands,
	body    : (#Console, #Files, #Process, commands.#Commands) <- (..N) -> A,
) -> (value = A, asked = Array[(Question, String)]) {
	start : Journal = (asked = maps.empty(), own = sets.empty())
	states.cell(start, (get, _, update) {
		ask = (question : Question) {
			before = get()
			@if(maps.contains_key(before.asked, question) || sets.contains(before.own, question), (), {
				answered = answer(question) <- (files, process)
				_ = update((journal) {
					@if(
						maps.contains_key(journal.asked, question),
						journal,
						(..journal, asked = maps.insert(journal.asked, question, answered)),
					)
				})
				()
			})
		}
		ask_file = (question : (String) -> Question, path : String) {
			options.each(project_path(path), (path) { ask(question(path)) })
		}
		// Notes that the test has made the file what it is, or has removed it.
		claim = (path : String) {
			options.each(project_path(path), (path) {
				_ = update((journal) {
					files_claimed = sets.add(sets.add(journal.own, #Content(path)), #Presence(path))
					(..journal, own = sets.add(files_claimed, #Status(path)))
				})
				()
			})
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
					claim(path)
				},
				write_bytes = (path : String, data : Bytes) {
					files.write_bytes(path, data)
					claim(path)
				},
				write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
					files.write_chunks(path, produce)
					claim(path)
				},
				append = (path : String, text : String) {
					ask_file(#Content, path)
					files.append(path, text)
					claim(path)
				},
				delete = (path : String) {
					files.delete(path)
					claim(path)
				},
				create_directory = (path : String) {
					files.create_directory(path)
					claim(path)
				},
				read_lines = [N](path : String, action : (String) <- (..N) -> ()) {
					ask_file(#Content, path)
					files.read_lines(path, action)
				},
				stat = (path : String) -> files.#Stat {
					ask_file(#Status, path)
					files.stat(path)
				},
				copy = (source : String, target : String) {
					ask_file(#Content, source)
					files.copy(source, target)
					claim(target)
				},
				rename = (source : String, target : String) {
					ask_file(#Content, source)
					files.rename(source, target)
					claim(source)
					claim(target)
				},
				delete_all = (path : String) {
					files.delete_all(path)
					claim(path)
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
			commands.#Commands(
				run = (command : commands.#Command, input : String) -> commands.#Finished {
					ask(#Input())
					runner.run(command, input)
				},
				status = (command : commands.#Command) -> Int {
					ask(#Input())
					runner.status(command)
				},
				start = (command : commands.#Command) <- (_ : scopes.#Scope) -> commands.#Running {
					ask(#Input())
					runner.start(command)
				},
			),
		)
		(value = value, asked = maps.to_array(get().asked))
	})
}

// What a test has asked, with digests of the answers, and the questions about the files that it has written.
Journal = (asked = #Map[Question, String], own = #Set[Question])

// is_current reports whether every question that the test has asked still has the same answer. A test that has read
// input or run a program is never current.
is_current = (kept : Kept) -> Bool {
	arrays.all(kept.asked, ((question, answered)) { question != #Input() && answer(question) == answered })
}

// load returns what an earlier run has kept in the file at 'path', by the names of the tests. A file that cannot be
// read, or that holds something else, holds nothing.
load = (path : String) <- (files : #Files) -> #Map[String, Kept] {
	catch(() { schemas.parse(file_schema, files.read(path)) })
	|> (#Ok(kept)) { kept }
	 & (#Error(_ : files.FileError | json.#InvalidJson | schemas.#Invalid)) { maps.empty() }
}

// store writes 'kept' to the file at 'path', whose directory it creates.
store = (path : String, kept : #Map[String, Kept]) <- (files : #Files) -> () {
	files.create_directory(paths.directory(path))
	files.write(path, schemas.stringify(file_schema, kept))
}
