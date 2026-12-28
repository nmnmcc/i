// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Other programs of the computer, which '#Commands' runs. A program receives its arguments as they are, without a
// shell.
//
//     version = commands.output(commands.command("git", "--version"))
//
// 'output' returns what a program writes, and fails when it ends with a status other than 0; 'run' returns its status
// and what it wrote; 'status' runs it with the console of this program; and 'start' lets this program talk to it while
// it runs. A name without '/' is looked for in the directories of the variable 'PATH', never in the current directory,
// and a path with '/' starts at the directory of the command.
//
// When a task that waits for a program is cancelled, or the scope of 'start' ends, the program is asked to end, and
// ended after five seconds if it has not. On systems other than Windows, a program that 'run' or 'start' runs has a
// group of its own, which is ended with it, so the programs that it has started end too. It has no terminal there to
// ask for a password; 'status' gives it the console. 'main' receives 'live'. A test provides 'fixed', which runs none.

(
	std/collections/arrays,
	std/concurrency/queues,
	(#Scope) = std/concurrency/scopes,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
)

(
	#Commands(..),
	#Command(..),
	#Finished(..),
	#Running(..),
	#NotStarted(..),
	#Exited(..),
	#Closed(..),
	CommandError,
	command,
	run,
	output,
	status,
	start,
	live,
	fixed,
)

// A #Command is a program to run, with its arguments, its directory, and variables of its environment.
#Command = (
	program   = String,
	arguments = Array[String],
	// The directory in which it runs. Without one, it runs in that of this program.
	directory = Option[String],
	// Variables of the environment that it has besides those of this program, or instead of them, as pairs of a name
	// and a value.
	variables = Array[(String, String)],
)

// A #Finished is a program that has ended: its status, and what it wrote to standard output and to standard error, as
// UTF-8.
#Finished = (status = Int, output = String, errors = String)

// A #Running is a program that runs, which this one talks to.
#Running = (
	// Writes to its standard input. It fails once the program reads no more.
	write = (String | Bytes) <- (#Fail[#Closed]) -> (),
	// Ends its standard input.
	close = () -> (),
	// The next part of its standard output, or '#None' at the end.
	read = () -> Option[Bytes],
	// The next line of its standard output, without its line break, or '#None' at the end.
	read_line = () -> Option[String],
	// What it has written to standard error, its last 64 KiB.
	errors = () -> String,
	// Waits until it has ended, and returns its status.
	wait = () -> Int,
	// Ends it at once, with the programs that it has started.
	kill = () -> (),
)

// #NotStarted says that a program could not be started: there is none of the name, or it may not be run.
#NotStarted = (program = String, message = String)

// #Exited says that a program has ended with a status other than 0.
#Exited = (command = #Command, status = Int, errors = String)

// #Closed says that a program reads no more input.
#Closed = ()

// CommandError is what running a program can raise.
CommandError = #NotStarted | #Exited | #Closed

// A #Commands runs other programs of the computer.
#Commands = (
	// Runs a program to its end with the text as its standard input.
	run = (#Command, String) <- (#Fail[#NotStarted]) -> #Finished,
	// Runs a program with the console of this program, and returns its status.
	status = (#Command) <- (#Fail[#NotStarted]) -> Int,
	// Starts a program that this one talks to, which is ended when the scope ends.
	start = (#Command) <- (#Scope, #Fail[#NotStarted]) -> #Running,
)

// command returns the command of a program with its arguments. Change what differs by spreading it:
//
//     log = commands.command("git", "log", "--oneline")
//     commands.output(commands.#Command(..log, directory = #Some("repository")))
command = (program : String, ..arguments : String) -> #Command {
	#Command(program = program, arguments = arrays.of(..arguments), directory = #None(), variables = arrays.of())
}

// run runs a program to its end with 'input' as its standard input, and returns its status and what it wrote.
run = (command : #Command, input : String = "") <- (runner : #Commands, _ : #Fail[#NotStarted]) -> #Finished {
	runner.run(command, input)
}

// output returns what a program writes to standard output. It raises '#Exited' when the program ends with a status
// other than 0.
output = (command : #Command, input : String = "") <- (runner : #Commands, _ : #Fail[#NotStarted | #Exited]) -> String {
	finished = runner.run(command, input)
	@if(
		finished.status == 0,
		finished.output,
		raise(#Exited(command = command, status = finished.status, errors = finished.errors)),
	)
}

// status runs a program with the console of this program, such as an editor, and returns its status.
status = (command : #Command) <- (runner : #Commands, _ : #Fail[#NotStarted]) -> Int { runner.status(command) }

// start starts a program that this one talks to. It is ended when the scope ends, if it has not ended.
start = (command : #Command) <- (runner : #Commands, _ : #Scope, _ : #Fail[#NotStarted]) -> #Running {
	runner.start(command)
}

--- csharp
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// How long a program has to end after it has been asked to, before it is ended.
private static readonly TimeSpan Grace = TimeSpan.FromSeconds(5);

private static readonly Encoding Text = new UTF8Encoding(false);

// Where the system can do so, a program whose input and output come here runs in a group of its own, so that it can be
// ended with the programs that it has started.
private static readonly bool Grouped = !OperatingSystem.IsWindows();

private delegate int SendSignal(int process, int signal);

private static readonly SendSignal kill = Grouped
    ? Marshal.GetDelegateForFunctionPointer<SendSignal>(NativeLibrary.GetExport(NativeLibrary.GetMainProgramHandle(), "kill"))
    : null;

// The groups that run.
private static readonly ConcurrentDictionary<int, bool> Groups = new();

// What the terminal sends to the programs in front, which those in groups of their own no longer are.
private static readonly PosixSignalRegistration[] Forwarded = Grouped
    ? new[] { (PosixSignal.SIGHUP, 1), (PosixSignal.SIGINT, 2), (PosixSignal.SIGQUIT, 3), (PosixSignal.SIGTERM, 15) }
        .Select(signal => PosixSignalRegistration.Create(signal.Item1, _ =>
        {
            foreach (var group in Groups.Keys) kill(-group, signal.Item2);
        }))
        .ToArray()
    : null;

// The file of a program, as Go finds it: a name with a '/' is a path, from 'directory', and another is looked for in
// PATH, never in the current directory, where a file could stand in for a program.
private static string Find(string program, string directory, out string failure)
{
    var windows = OperatingSystem.IsWindows();
    string found = null;
    if (program.Contains('/') || windows && program.Contains('\\'))
        found = Path.GetFullPath(program, Path.GetFullPath(directory == "" ? "." : directory));
    else
    {
        var names = windows && !Path.HasExtension(program) ? new[] { program + ".com", program + ".exe" } : new[] { program };
        var directories = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator);
        found = directories.Where(Path.IsPathFullyQualified)
            .SelectMany(entry => names.Select(name => Path.Combine(entry, name)))
            .FirstOrDefault(CanRun);
        if (found == null)
        {
            failure = $"'{program}' is not in a directory of PATH.";
            return null;
        }
    }
    // Windows runs a batch file with 'cmd', which would read the arguments as commands. It drops trailing dots and
    // spaces from names.
    var name = found.TrimEnd('.', ' ');
    if (windows && (name.EndsWith(".bat", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase)))
    {
        failure = "A batch file is run by 'cmd /c', which reads its arguments as commands.";
        return null;
    }
    failure = null;
    return found;
}

private static bool CanRun(string path) =>
    File.Exists(path)
    && (OperatingSystem.IsWindows()
        || (File.GetUnixFileMode(path) & (UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) != 0);

// The program that has started, or null and why it could not. 'piped' is whether its input and output come here.
private static Process Begin(
    string program,
    ImmutableArray<string> arguments,
    string directory,
    ImmutableArray<(string, string)> variables,
    bool piped,
    out string failure)
{
    var file = Find(program, directory, out failure);
    if (file == null) return null;
    var start = new ProcessStartInfo(file)
    {
        RedirectStandardInput = piped,
        RedirectStandardOutput = piped,
        RedirectStandardError = piped,
    };
    if (piped && Grouped) start.StartDetached = true;
    foreach (var argument in arguments) start.ArgumentList.Add(argument);
    if (directory != "") start.WorkingDirectory = directory;
    foreach (var (name, value) in variables) start.Environment[name] = value;
    try
    {
        var process = Process.Start(start)!;
        if (piped && Grouped) Groups[process.Id] = true;
        return process;
    }
    catch (Exception e) when (e is Win32Exception or InvalidOperationException or ArgumentException or IOException)
    {
        failure = e.Message;
        return null;
    }
}

// Asks a program to end, and ends it if it has not after a while: its group if it has one, and otherwise it with the
// programs that it has started.
private static async ValueTask Stop(Process process, bool grouped)
{
    try
    {
        if (grouped)
        {
            var group = -process.Id;
            if (kill(group, 15) == 0)
            {
                var waiting = Stopwatch.StartNew();
                while (kill(group, 0) == 0 && waiting.Elapsed < Grace) await Task.Delay(10);
                kill(group, 9);
            }
        }
        else if (!process.HasExited)
        {
            if (!OperatingSystem.IsWindows())
            {
                process.Signal(PosixSignal.SIGTERM);
                await Task.WhenAny(process.WaitForExitAsync(), Task.Delay(Grace));
            }
            if (!process.HasExited) process.Kill(true);
        }
        await process.WaitForExitAsync();
    }
    catch (InvalidOperationException)
    {
        // It has ended in the meantime.
    }
}

private static async Task Feed(Process process, string input, CancellationToken stop)
{
    try
    {
        await process.StandardInput.BaseStream.WriteAsync(Text.GetBytes(input), stop);
        process.StandardInput.Close();
    }
    catch (Exception e) when (e is IOException or ObjectDisposedException)
    {
        // It has stopped reading.
    }
}

public static async ValueTask<Result<global::Finished, global::NotStarted>> RunToEnd(
    string program, ImmutableArray<string> arguments, string directory, ImmutableArray<(string, string)> variables, string input)
{
    using var process = Begin(program, arguments, directory, variables, true, out var failure);
    if (process == null) return new Error<global::NotStarted>(new global::NotStarted(program, failure));
    var stop = Fiber.Cancellation;
    try
    {
        var fed = Feed(process, input, stop);
        var output = new MemoryStream();
        var errors = new MemoryStream();
        var read = process.StandardOutput.BaseStream.CopyToAsync(output, stop);
        var complained = process.StandardError.BaseStream.CopyToAsync(errors, stop);
        await process.WaitForExitAsync(stop);
        await Task.WhenAll(fed, read, complained).WaitAsync(stop);
        return new Ok<global::Finished>(
            new global::Finished(process.ExitCode, Text.GetString(output.ToArray()), Text.GetString(errors.ToArray())));
    }
    catch (OperationCanceledException)
    {
        await Stop(process, Grouped);
        throw;
    }
    finally
    {
        if (Grouped) Groups.TryRemove(process.Id, out _);
    }
}

public static async ValueTask<Result<long, global::NotStarted>> RunWithConsole(
    string program, ImmutableArray<string> arguments, string directory, ImmutableArray<(string, string)> variables)
{
    using var process = Begin(program, arguments, directory, variables, false, out var failure);
    if (process == null) return new Error<global::NotStarted>(new global::NotStarted(program, failure));
    try
    {
        await process.WaitForExitAsync(Fiber.Cancellation);
        return new Ok<long>(process.ExitCode);
    }
    catch (OperationCanceledException)
    {
        await Stop(process, false);
        throw;
    }
}

public static Result<object, global::NotStarted> StartRunning(
    string program, ImmutableArray<string> arguments, string directory, ImmutableArray<(string, string)> variables)
{
    var process = Begin(program, arguments, directory, variables, true, out var failure);
    if (process == null) return new Error<global::NotStarted>(new global::NotStarted(program, failure));
    return new Ok<object>(new Talking(process));
}

public static ValueTask<bool> WriteInput(object handle, Bytes data) => ((Talking)handle).Write(data);

public static void CloseInput(object handle) => ((Talking)handle).Close();

public static ValueTask<Option<Bytes>> ReadOutput(object handle) => ((Talking)handle).Read();

public static ValueTask<Option<string>> ReadOutputLine(object handle) => ((Talking)handle).ReadLine();

public static ValueTask<string> ErrorOutput(object handle) => ((Talking)handle).Errors();

public static ValueTask<long> WaitFor(object handle) => ((Talking)handle).Wait();

public static ValueTask KillProgram(object handle) => ((Talking)handle).Kill();

public static ValueTask End(object handle) => ((Talking)handle).End();

// A program that this one talks to.
private sealed class Talking
{
    // How much of standard error is kept.
    private const int Kept = 64 * 1024;

    private readonly Process process;
    private readonly Stream input, output, errors;
    private readonly Permits reading = new(1);
    private readonly Permits writing = new(1);
    // A write and a read that a cancelled task has begun, which end before the next one starts.
    private Task written = Task.CompletedTask;
    private Task<int> pending;
    // What has been read of standard output and not taken yet.
    private byte[] buffer = new byte[64 * 1024];
    private int start, end;
    // The last of standard error, which is read as it comes, so that the program never waits for this one to take it.
    private readonly Queue<byte[]> complaints = new();
    private int complained;
    private readonly Task draining;
    // The status of a program that has been ended with its scope.
    private int? status;

    public Talking(Process process)
    {
        this.process = process;
        input = process.StandardInput.BaseStream;
        output = process.StandardOutput.BaseStream;
        errors = process.StandardError.BaseStream;
        draining = Task.Run(Drain);
    }

    private async Task Drain()
    {
        var chunk = new byte[4096];
        try
        {
            int count;
            while ((count = await errors.ReadAsync(chunk)) > 0)
                lock (complaints)
                {
                    complaints.Enqueue(chunk[..count]);
                    complained += count;
                    while (complained - complaints.Peek().Length >= Kept) complained -= complaints.Dequeue().Length;
                }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException)
        {
        }
    }

    public async ValueTask<bool> Write(Bytes data)
    {
        await writing.Take();
        try
        {
            await written.WaitAsync(Fiber.Cancellation);
            written = Send(data);
            await written.WaitAsync(Fiber.Cancellation);
            return true;
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or NotSupportedException)
        {
            written = Task.CompletedTask;
            return false;
        }
        finally
        {
            writing.Give();
        }
    }

    private async Task Send(Bytes data)
    {
        await input.WriteAsync(data.Memory);
        await input.FlushAsync();
    }

    public void Close()
    {
        try
        {
            input.Dispose();
        }
        catch (IOException)
        {
        }
    }

    // Waits for more of standard output, and says whether there was any.
    private async ValueTask<bool> More()
    {
        int count;
        try
        {
            if (pending == null)
            {
                Array.Copy(buffer, start, buffer, 0, end - start);
                end -= start;
                start = 0;
                if (end == buffer.Length) Array.Resize(ref buffer, 2 * end);
                pending = output.ReadAsync(buffer, end, buffer.Length - end);
            }
            count = await pending.WaitAsync(Fiber.Cancellation);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException)
        {
            // The scope has ended, and the pipe is closed.
            count = 0;
        }
        pending = null;
        end += count;
        return count > 0;
    }

    public async ValueTask<Option<Bytes>> Read()
    {
        await reading.Take();
        try
        {
            if (start == end && !await More()) return new None();
            var part = buffer[start..end];
            start = end;
            return new Some<Bytes>(Bytes.Own(part));
        }
        finally
        {
            reading.Give();
        }
    }

    public async ValueTask<Option<string>> ReadLine()
    {
        await reading.Take();
        try
        {
            var searched = 0;
            while (true)
            {
                var at = Array.IndexOf(buffer, (byte)'\n', start + searched, end - start - searched);
                searched = end - start;
                if (at < 0 && await More()) continue;
                if (start == end) return new None();
                var stop = at < 0 ? end : at;
                var length = stop > start && buffer[stop - 1] == '\r' ? stop - start - 1 : stop - start;
                var line = Text.GetString(buffer, start, length);
                start = at < 0 ? end : at + 1;
                return new Some<string>(line);
            }
        }
        finally
        {
            reading.Give();
        }
    }

    public async ValueTask<string> Errors()
    {
        // All that a program that has ended wrote is soon here, unless one that it started still writes.
        if (status != null || process.HasExited) await Task.WhenAny(draining, Task.Delay(TimeSpan.FromSeconds(1), Fiber.Cancellation));
        lock (complaints) return Text.GetString(complaints.SelectMany(chunk => chunk).ToArray());
    }

    public async ValueTask<long> Wait()
    {
        if (status is { } known) return known;
        await process.WaitForExitAsync(Fiber.Cancellation);
        return process.ExitCode;
    }

    public async ValueTask Kill()
    {
        if (status != null) return;
        try
        {
            if (Grouped) kill(-process.Id, 9);
            else process.Kill(true);
            await process.WaitForExitAsync(Fiber.Cancellation);
        }
        catch (InvalidOperationException)
        {
            // It has ended.
        }
    }

    public async ValueTask End()
    {
        // Asked first and closed then, so that it does not end by reading the end of its input before it is asked. When
        // it has ended, its group may still hold programs that it has started.
        if (Grouped || !process.HasExited) await Stop(process, Grouped);
        Close();
        await process.WaitForExitAsync();
        status = process.ExitCode;
        if (Grouped) Groups.TryRemove(process.Id, out _);
        await Task.WhenAny(draining, Task.Delay(TimeSpan.FromSeconds(1)));
        output.Dispose();
        errors.Dispose();
        process.Dispose();
    }
}

--- i

// live returns the programs of the computer.
live = () <- (foreign : #Foreign) -> #Commands {
	#Commands(
		run = (command, input) {
			ran = run_to_end(command.program, command.arguments, directory_of(command), command.variables, input) <- (foreign)
			results.or_raise(ran)
		},
		status = (command) {
			ran = run_with_console(command.program, command.arguments, directory_of(command), command.variables) <- (foreign)
			results.or_raise(ran)
		},
		start = (command) <- (_ : #Scope) {
			handle = scopes.acquire(
				() {
					directory = directory_of(command)
					started = start_running(command.program, command.arguments, directory, command.variables) <- (foreign)
					results.or_raise(started)
				},
				(held) { end(held) <- (foreign) },
			)
			running(handle) <- (foreign)
		},
	)
}

// The directory of a command as the region takes it, where an empty one is that of this program.
directory_of = (command : #Command) -> String { options.default_value(command.directory, "") }

// The program that 'handle' stands for.
running = (handle : Any) <- (foreign : #Foreign) -> #Running {
	#Running(
		write = (data : String | Bytes) {
			sent = data |> (text : String) { encoding.to_utf8(text) } & (encoded : Bytes) { encoded }
			accepted = write_input(handle, sent) <- (foreign)
			@if(accepted, (), raise(#Closed()))
		},
		close     = () { close_input(handle) <- (foreign) },
		read      = () { read_output(handle) <- (foreign) },
		read_line = () { read_output_line(handle) <- (foreign) },
		errors    = () { error_output(handle) <- (foreign) },
		wait      = () { wait_for(handle) <- (foreign) },
		kill      = () { kill_program(handle) <- (foreign) },
	)
}

// fixed runs 'body' with commands that run no program: each gives what 'respond' returns for it and its input, such as
// in a test. 'start' calls 'respond' with no input, and ignores what is written to the program.
fixed = [A, N, M](
	respond : (#Command, String) <- (..N, #Fail[#NotStarted]) -> #Finished,
	body    : () <- (..M, #Commands) -> A,
) -> A {
	// The commands come from 'body', and the services of 'respond' from here.
	answer = core.bound(((command : #Command, input : String)) -> Result[#Finished, #NotStarted] {
		catch(() { respond(command, input) })
	})
	finished = (command : #Command, input : String) { results.or_raise(answer((command, input))) }
	body() <- (#Commands(
		run    = finished,
		status = (command) { finished(command, "").status },
		start = (command) <- (_ : #Scope) {
			ended = finished(command, "")
			lines = queues.unbounded[String]()
			arrays.each(strings.lines(ended.output), lines.offer)
			lines.close()
			#Running(
				write     = (_) { () },
				close     = () { () },
				read      = () { lines.take() |> options.map((line) { encoding.to_utf8(line <> "\n") }) },
				read_line = lines.take,
				errors    = () { ended.errors },
				wait      = () { ended.status },
				kill      = () { () },
			)
		},
	))
}
