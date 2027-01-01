// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The host of a program. Running a program calls 'run(main)' [5.1], so what 'main' can need is what the parameter of
// 'run' lists: services, for which it provides 'live' of their modules, and '#Fail' for a failure that nothing handled.
// It is ordinary i: any function can provide the same services, or others. 'expand' does the same for a call of '@',
// which runs while the program compiles [7.1].
//
//     main = () { print("Hello") } // 'run' provides the console that 'print' needs

(
	(show) = std/core,
	(Bytes) = std/data/bytes,
	(catch, raise) = std/failures,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Commands) = std/system/commands,
	(#Console, print_error) = std/system/console,
	(#Denied, #Files) = std/system/files,
	(#Log) = std/system/log,
	std/system/paths,
	(#Process) = std/system/process,
	(#Random) = std/system/random,
	(#Telemetry) = std/system/telemetry,
)

(
	#Network,
	run,
	expand,
)

// #Network is the permission to open network connections.
#Network = ()

describe : (Any) -> String = (message : String) { message } & (other) { show(other) }

// run provides the services of the process. A failure that reaches it sets the exit status to 1.
run = [E](
	main : () <- (#Console, #Clock, #Random, #Process, #Files, #Commands, #Log, #Telemetry, #Network, #Foreign, #Fail[E]) -> () | Int,
) <- (foreign : #Foreign) -> Int {
	(output, arguments) = (console.live(), process.live())

	catch(() <- (fail : #Fail[E]) {
		report = log.live() <- (output, arguments)
		main() <- (output, clock.live(), random.live(), arguments, files.live(), commands.live(), report, telemetry.live(), #Network(), foreign, fail)
	})
	|> (#Ok(status : Int)) { status }
	 & (#Ok(_)) { 0 }
	 & (#Error(failure)) {
		print_error("error: " <> describe(failure)) <- (output)
		1
	 }
}

// expand supplies only the read-only file service and a handler for failures.
expand = [A, E](call : () <- (#Files, #Fail[E], #Compiler) -> A) <- (_ : #Foreign) -> A {
	compiler = #Compiler(parse = parse, at = at, compile = compile)
	catch(() <- (fail : #Fail[E]) { call() <- (read_only(files.live(), ".", note_read), fail, compiler) })
	|> (#Ok(value)) { value }
	 & (#Error(failure)) { panic(describe(failure)) }
}

// Files that can only be read, below 'directory', and whose paths 'note' is told first.
read_only = (files : #Files, directory : String, note : (String) -> ()) -> #Files {
	resolve = (path : String) -> String {
		resolved = paths.join(directory, path)
		note(resolved)
		resolved
	}
	refuse = (path : String) -> Never { raise(#Denied(path = path)) }
	#Files(
		read                = (path : String) -> String { files.read(resolve(path)) },
		read_bytes          = (path : String) -> Bytes { files.read_bytes(resolve(path)) },
		read_chunks         = [N](path : String, action : (Bytes) <- (..N) -> ()) { files.read_chunks(resolve(path), action) },
		exists              = (path : String) -> Bool { files.exists(resolve(path)) },
		list                = (path : String) -> Array[String] { files.list(resolve(path)) },
		write               = (path : String, _text : String) { refuse(path) },
		write_bytes         = (path : String, _ : Bytes) { refuse(path) },
		write_chunks        = [N](path : String, _ : ((Bytes) -> ()) <- (..N) -> ()) { refuse(path) },
		append              = (path : String, _text : String) { refuse(path) },
		delete              = refuse,
		create_directory    = refuse,
		read_lines          = [N](path : String, action : (String) <- (..N) -> ()) { files.read_lines(resolve(path), action) },
		stat                = (path : String) -> files.#Stat { files.stat(resolve(path)) },
		copy                = (source : String, _target : String) { refuse(source) },
		rename              = (source : String, _target : String) { refuse(source) },
		delete_all          = refuse,
		temporary_directory = (prefix : String = "") { refuse(prefix) },
		watch               = refuse,
	)
}

--- c pure
note_read : (String) -> () = i_compiler_note
parse : (text : String, line : Int, column : Int) -> #Syntax = i_compiler_parse
at : (syntax : #Syntax, line : Int, column : Int) -> #Syntax = i_compiler_at
compile : (language : String, options : String, text : String) -> #Syntax = i_compiler_compile
