// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The host of a program. Running a program calls 'run(main)' [5.1], so what 'main' can need is what the parameter of
// 'run' lists: services, for which it provides 'live' of their modules, and '#Fail' for a failure that nothing handled.
// It is ordinary i: any function can provide the same services, or others. 'expand' does the same for a call of '@',
// which runs while the program compiles [7.1].

(
	(Bytes) = std/data/bytes,
	(catch) = std/failures,
	(csharp) = std/languages,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Commands) = std/system/commands,
	(#Console, print_error) = std/system/console,
	(#Denied, #Files, FileError) = std/system/files,
	(#Log) = std/system/log,
	std/system/paths,
	(#Process) = std/system/process,
	(#Random) = std/system/random,
	telemetry = (#Telemetry) = std/system/telemetry,
)

(
	#Network,
	run,
	expand,
)

--- csharp
using System;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// Runs the program. Ctrl+C or a signal to terminate cancels it, so that it cleans up, and gives it the status that is
// usual for this. Who asks a second time does not want to wait, and ends the program at once.
public static async ValueTask<long> Stoppable(Func<ValueTask<long>> body)
{
    var main = Fiber.Current;
    long status = 0;
    void Stop(PosixSignalContext context)
    {
        var usual = context.Signal == PosixSignal.SIGINT ? 130 : 143;
        if (Interlocked.CompareExchange(ref status, usual, 0) != 0) return;
        context.Cancel = true;
        main.Cancel();
    }
    using var interrupt = PosixSignalRegistration.Create(PosixSignal.SIGINT, Stop);
    using var terminate = PosixSignalRegistration.Create(PosixSignal.SIGTERM, Stop);
    try
    {
        return await body();
    }
    catch (OperationCanceledException) when (Interlocked.Read(ref status) != 0)
    {
        return status;
    }
}

// The text of a failure that nothing handled: a string is shown as it is, and another value as i source text.
public static string Describe<E>(E failure) => failure as string ?? global::I.Runtime.Runtime.Show(failure);

--- i
// Permission to reach other computers, which only 'main' receives from here. 'http.live' and 'server' need it, so
// the type of a function shows whether it can use the network.
#Network = ()

// Runs 'main' with the services of the real world. The result is the exit status.
run = [E](
	main : () <- (#Console, #Files, #Clock, #Random, #Process, #Commands, #Log, #Telemetry, #Network, #Foreign, #Fail[E]) -> () | Int,
) <- (foreign : #Foreign) -> Int {
	(output, arguments) = (console.live(), process.live())
	messages = log.live() <- (output, arguments)
	stoppable(() -> Int {
		catch(() <- (fail : #Fail[E]) {
			(started, recorded, network) = (commands.live(), telemetry.live(), #Network())
			main() <- (output, files.live(), clock.live(), random.live(), arguments, started, messages, recorded, network, foreign, fail)
		})
		|> (#Ok(status : Int)) { status }
		 & (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			print_error("error: " <> describe(failure)) <- (output)
			1
		 }
	})
}

// Makes 'call' while a program compiles. It can read the files of the computer, and a relative path starts at
// 'directory'. 'note' is told each path before it is read, because what is there is now a part of the program.
expand = [A, E](
	directory : String,
	note      : (String) -> (),
	call      : () <- (#Files, #Fail[E]) -> A,
) <- (_ : #Foreign) -> A {
	catch(() <- (fail : #Fail[E]) { call() <- (noted(files.live(), directory, note), fail) })
	|> (#Ok(value)) { value }
	 & (#Error(failure)) { panic(describe(failure)) }
}

// Files that can only be read.
noted = (files : #Files, directory : String, note : (String) -> ()) -> #Files {
	at = (path : String) -> String {
		found = paths.join(directory, path)
		note(found)
		found
	}
	refused = (path : String) <- (fail : #Fail[FileError]) -> Never { fail.raise(#Denied(path = path)) }
	#Files(
		read                = (path : String) -> String { files.read(at(path)) },
		read_bytes          = (path : String) -> Bytes { files.read_bytes(at(path)) },
		read_chunks         = [N](path : String, action : (Bytes) <- (..N) -> ()) { files.read_chunks(at(path), action) },
		exists              = (path : String) -> Bool { files.exists(at(path)) },
		list                = (path : String) -> Array[String] { files.list(at(path)) },
		write               = (path : String, _ : String) { refused(path) },
		write_bytes         = (path : String, _ : Bytes) { refused(path) },
		write_chunks        = [N](path : String, _ : ((Bytes) -> ()) <- (..N) -> ()) { refused(path) },
		append              = (path : String, _ : String) { refused(path) },
		delete              = refused,
		create_directory    = refused,
		read_lines          = [N](path : String, action : (String) <- (..N) -> ()) { files.read_lines(at(path), action) },
		stat                = (path : String) -> files.#Stat { files.stat(at(path)) },
		copy                = (from : String, _ : String) { refused(from) },
		rename              = (from : String, _ : String) { refused(from) },
		delete_all          = refused,
		temporary_directory = (prefix : String = "") { refused(prefix) },
		watch               = refused,
	)
}
