// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The host of a program. Running a program calls 'run(main)' [5.1], so what 'main' can need is what the parameter of
// 'run' lists: services, for which it provides 'live' of their modules, and '#Fail' for a failure that nothing handled.
// It is ordinary i: any function can provide the same services, or others. 'expand' does the same for a call of '@',
// which runs while the program compiles [7.1].
//
//     main = () { print("Hello") } // 'run' provides the console that 'print' needs

(
	(Bytes) = std/data/bytes,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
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
// #Network is the permission to reach other computers, which only 'main' receives from here. 'http.live' and 'server'
// need it, so the type of a function shows whether it can use the network.
#Network = ()

// run runs 'main' with the services of the real world, and returns the exit status. A failure that nothing handled is
// written to standard error, and the status is then 1. Ctrl+C or a signal to terminate cancels 'main', so that it
// cleans up.
run = [E](
	main : () <- (#Console, #Files, #Clock, #Random, #Process, #Commands, #Log, #Telemetry, #Network, #Foreign, #Fail[E]) -> () | Int,
) <- (foreign : #Foreign) -> Int {
	(output, arguments) = (console.live(), process.live())
	messages = log.live() <- (output, arguments)
	stoppable(() -> Int {
		catch(() <- (fail : #Fail[E]) {
			(disk, timer, chance) = (files.live(), clock.live(), random.live())
			(runner, recorded, network) = (commands.live(), telemetry.live(), #Network())
			main() <- (output, disk, timer, chance, arguments, runner, messages, recorded, network, foreign, fail)
		})
		|> (#Ok(status : Int)) { status }
		 & (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			print_error("error: " <> describe(failure)) <- (output)
			1
		 }
	})
}

// expand makes 'call' while a program compiles. It can read the files of the computer, and a relative path starts at
// 'directory'. 'action' is called with each path before it is read, because what is there is now a part of the program.
// A failure that 'call' raises stops the program.
expand = [A, E](
	directory : String,
	action    : (String) -> (),
	call      : () <- (#Files, #Fail[E]) -> A,
) <- (_ : #Foreign) -> A {
	catch(() <- (fail : #Fail[E]) { call() <- (read_only(files.live(), directory, action), fail) })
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
