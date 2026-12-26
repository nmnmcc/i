// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The host of a program. Running a program calls 'run(main)' [5.1], so what 'main' can need is what the parameter of
// 'run' lists: services, for which it provides 'live' of their modules, and '#Fail' for a failure that nothing handled.
// It is ordinary i: any function can provide the same services, or others.

(
	(#Clock) = std/clock,
	(#Console, print_error) = std/console,
	(catch) = std/failures,
	(#Files) = std/files,
	(#Log) = std/log,
	(#Process) = std/process,
	(#Random) = std/random,
	(#Error, #Ok) = std/results,
)

(
	#Network,
	run,
)

--- C#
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
// Permission to reach other computers, which only 'main' receives from here. 'http.online' and 'server' need it, so
// the type of a function shows whether it can use the network.
#Network = ()

// Runs 'main' with the services of the real world. The result is the exit status.
run = [E](
	main : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Network, #Foreign, #Fail[E]) -> () | Int,
) <- (foreign : #Foreign) -> Int {
	(output, arguments) = (console.live(), process.live())
	messages = log.live() <- (output, arguments)
	stoppable(() -> Int {
		catch(() <- (fail : #Fail[E]) {
			main() <- (output, files.live(), clock.live(), random.live(), arguments, messages, #Network(), foreign, fail)
		})
		|> (#Ok(status : Int)) { status }
		 & (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			print_error("error: " <> describe(failure)) <- (output)
			1
		 }
	})
}
