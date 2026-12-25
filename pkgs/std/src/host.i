// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The host of a program. Running a program calls 'run(main)' [5.1], so what 'main' can need is what the parameter of
// 'run' lists: the services of the real world, and '#Fail' for a failure that nothing handled. This module is the only
// place where those services reach .NET. It is ordinary i: a test can provide the same services differently.

(
	(Bytes) = std/bytes,
	(#Clock) = std/clock,
	(#Console) = std/console,
	(catch) = std/failures,
	(#Denied, #Files, #IoError, #NotFound, FileError) = std/files,
	(#Log) = std/log,
	(#None, #Some, Option) = std/options,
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
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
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

public static async ValueTask<R> Line<R>(Func<string, ValueTask<R>> some, Func<ValueTask<R>> none)
{
    var line = await Input.Take(true);
    return line == null ? await none() : await some(line);
}

public static async ValueTask<string> ReadToEnd() => await Input.Take(false) ?? "";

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

// Standard input. Reading it blocks a thread, so one task reads at a time, on a thread that is not of the scheduler. A
// task that is cancelled stops waiting, and what arrives later is for the next one that asks.
private static class Input
{
    private static readonly Permits turn = new(1);
    private static readonly StreamReader stream =
        new(global::System.Console.OpenStandardInput(), global::System.Console.InputEncoding, false);
    private static char[] buffer = new char[4096];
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

// An operation on a file either succeeds or says what kind of failure stopped it: 0 for a path that does not exist,
// 1 for one that may not be accessed, and 2 for anything else.
public static async ValueTask<R> ReadFile<R>(
    string path, Func<string, ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    // 'File.ReadAllText' would take a file for UTF-16 if it starts as one does.
    byte[] data = null;
    var error = await Attempt(async () => data = await File.ReadAllBytesAsync(path, Fiber.Cancellation));
    return error.Kind < 0 ? await done(Encoding.UTF8.GetString(data)) : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> ReadBytes<R>(
    string path, Func<Bytes, ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    Bytes data = null;
    var error = await Attempt(async () => data = Bytes.Own(await File.ReadAllBytesAsync(path, Fiber.Cancellation)));
    return error.Kind < 0 ? await done(data) : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> WriteBytes<R>(
    string path, Bytes data, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(async () =>
    {
        using var file = File.Create(path);
        await file.WriteAsync(data.Memory, Fiber.Cancellation);
    });
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> ReadChunks<R>(
    string path, Func<Bytes, ValueTask> consume, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    FileStream file = null;
    var error = await Attempt(() =>
    {
        file = File.OpenRead(path);
        return Task.CompletedTask;
    });
    if (error.Kind >= 0) return await failed(error.Kind, error.Message);
    using (file)
    {
        var buffer = new byte[64 * 1024];
        while (true)
        {
            var count = 0;
            error = await Attempt(async () => count = await file.ReadAsync(buffer, Fiber.Cancellation));
            if (error.Kind >= 0) return await failed(error.Kind, error.Message);
            if (count == 0) return await done();
            // Outside 'Attempt', so that what 'consume' does is not taken for a failure of this file.
            await consume(Bytes.Own(buffer.AsSpan(0, count).ToArray()));
        }
    }
}

// The parts go to a file beside 'path', which takes its place when all of them have been written.
public static async ValueTask<R> WriteChunks<R>(
    string path,
    Func<Func<Bytes, ValueTask>, ValueTask> produce,
    Func<ValueTask<R>> done,
    Func<long, string, ValueTask<R>> failed)
{
    var temporary = path + "." + Path.GetRandomFileName() + ".part";
    FileStream file = null;
    var error = await Attempt(() =>
    {
        file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write);
        return Task.CompletedTask;
    });
    if (error.Kind >= 0) return await failed(error.Kind, error.Message);
    var moved = false;
    try
    {
        using (file)
        {
            await produce(async part =>
            {
                var written = await Attempt(async () => await file.WriteAsync(part.Memory, Fiber.Cancellation));
                if (written.Kind >= 0) await failed(written.Kind, written.Message);
            });
            error = await Attempt(() => file.FlushAsync(Fiber.Cancellation));
        }
        if (error.Kind < 0) error = await Attempt(() =>
        {
            File.Move(temporary, path, true);
            return Task.CompletedTask;
        });
        if (error.Kind >= 0) return await failed(error.Kind, error.Message);
        moved = true;
        return await done();
    }
    finally
    {
        if (!moved) Delete(temporary);
    }
}

public static async ValueTask<R> WriteFile<R>(
    string path, string text, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(() => File.WriteAllTextAsync(path, text, Fiber.Cancellation));
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> AppendFile<R>(
    string path, string text, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(() => File.AppendAllTextAsync(path, text, Fiber.Cancellation));
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> DeleteFile<R>(
    string path, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(() =>
    {
        File.Delete(path);
        return Task.CompletedTask;
    });
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> MakeDirectory<R>(
    string path, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(() =>
    {
        Directory.CreateDirectory(path);
        return Task.CompletedTask;
    });
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> ReadDirectory<R>(
    string path, Func<string[], ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    string[] names = null;
    var error = await Attempt(() =>
    {
        names = Directory.EnumerateFileSystemEntries(path)
            .Select(entry => Path.GetFileName(entry)).OrderBy(name => name, StringComparer.Ordinal).ToArray();
        return Task.CompletedTask;
    });
    return error.Kind < 0 ? await done(names) : await failed(error.Kind, error.Message);
}

public static bool IsFile(string path) => File.Exists(path);

public static long WallClock() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

public static long Monotonic() => global::System.Environment.TickCount64;

public static async Task Pause(long milliseconds)
{
    // 'Task.Delay' takes at most about 49 days at a time.
    const long Longest = 1_000_000_000;
    for (; milliseconds > Longest; milliseconds -= Longest)
        await Task.Delay(TimeSpan.FromMilliseconds(Longest), Fiber.Cancellation);
    if (milliseconds > 0) await Task.Delay(TimeSpan.FromMilliseconds(milliseconds), Fiber.Cancellation);
}

// The bound has 64 bits without a sign, and 0 stands for 2 to the power of 64.
public static long RandomBelow(long bound)
{
    var source = global::System.Random.Shared;
    if (bound > 0) return source.NextInt64(bound);
    var bits = (source.NextInt64(1L << 32) << 32) | source.NextInt64(1L << 32);
    return bound == 0 ? bits : (long)Math.BigMul((ulong)bits, (ulong)bound, out _);
}

public static string[] CommandLine() => global::I.Runtime.Runtime.Arguments;

public static ValueTask<R> EnvironmentValue<R>(string name, Func<string, ValueTask<R>> some, Func<ValueTask<R>> none)
{
    var value = global::System.Environment.GetEnvironmentVariable(name);
    return value == null ? none() : some(value);
}

public static void Terminate(long status) => global::System.Environment.Exit(checked((int)status));

// The text of a failure that nothing handled: a string is shown as it is, and another value as i source text.
public static string Describe<E>(E failure) => failure as string ?? global::I.Runtime.Runtime.Show(failure);

private static async ValueTask<(long Kind, string Message)> Attempt(Func<Task> operation)
{
    try
    {
        await operation();
        return (-1, "");
    }
    catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
    {
        return (0, e.Message);
    }
    catch (UnauthorizedAccessException e)
    {
        return (1, e.Message);
    }
    catch (Exception e) when (e is IOException or ArgumentException or NotSupportedException)
    {
        return (2, e.Message);
    }
}

// Removes a file that is no longer wanted, if that is possible.
private static void Delete(string path)
{
    try
    {
        File.Delete(path);
    }
    catch (Exception e) when (e is IOException or UnauthorizedAccessException)
    {
    }
}

--- i
// Permission to reach other computers, which only 'main' receives from here. 'http.online' and 'server' need it, so
// the type of a function shows whether it can use the network.
#Network = ()

// Runs 'main' with the services of the real world. The result is the exit status.
run = [E](main : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Network, #Fail[E]) -> () | Int) -> Int {
	console = #Console(
		write       = (text : String) { write(text) },
		write_error = (text : String) { write_error(text) },
		read_line = () -> Option[String] {
			line((text : String) -> Option[String] { #Some(text) }, () -> Option[String] { #None() })
		},
		read_all = () -> String { read_to_end() },
	)
	clock = #Clock(
		now   = () -> Int { wall_clock() },
		ticks = () -> Int { monotonic() },
		sleep = (milliseconds : Int) { pause(milliseconds) },
	)
	random = #Random(below = random_below)
	process = #Process(
		arguments = () -> Array[String] { command_line() },
		variable = (name : String) -> Option[String] {
			environment_value(name, (value : String) -> Option[String] { #Some(value) }, () -> Option[String] { #None() })
		},
		exit = (status : Int) -> Never {
			terminate(status)
			panic("process.exit: the program did not end.")
		},
	)
	verbose = process.variable("I_LOG") |> (#Some(level)) { level == "debug" } & (#None()) { #False() }
	report = (level : String) -> (String) -> () { (message : String) { write_error(level <> ": " <> message <> "\n") } }
	log = #Log(
		debug = verbose |> (#True()) { report("debug") } & (#False()) { (_ : String) { () } },
		info  = report("info"),
		warn  = report("warning"),
		error = report("error"),
	)
	stoppable(() -> Int {
		catch(() <- (fail : #Fail[E]) { main() <- (console, disk(), clock, random, process, log, #Network(), fail) })
		|> (#Ok(status : Int)) { status }
		 & (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			write_error("error: " <> describe(failure) <> "\n")
			1
		 }
	})
}

disk = () -> #Files {
	#Files(
		read = (path : String) <- (fail : #Fail[FileError]) -> String {
			read_file(path, (text : String) -> String { text }, (kind : Int, message : String) -> String {
				fail.raise(file_error(path, kind, message))
			})
		},
		read_bytes = (path : String) <- (fail : #Fail[FileError]) -> Bytes {
			read_bytes(path, (data : Bytes) -> Bytes { data }, (kind : Int, message : String) -> Bytes {
				fail.raise(file_error(path, kind, message))
			})
		},
		write_bytes = (path : String, data : Bytes) <- (fail : #Fail[FileError]) -> () {
			write_bytes(path, data, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		read_chunks = (path : String, consume : (Bytes) -> ()) <- (fail : #Fail[FileError]) -> () {
			read_chunks(path, consume, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		write_chunks = (path : String, producer : ((Bytes) -> ()) -> ()) <- (fail : #Fail[FileError]) -> () {
			write_chunks(path, producer, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		write = (path : String, text : String) <- (fail : #Fail[FileError]) -> () {
			write_file(path, text, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		append = (path : String, text : String) <- (fail : #Fail[FileError]) -> () {
			append_file(path, text, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		delete = (path : String) <- (fail : #Fail[FileError]) -> () {
			delete_file(path, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
		exists = (path : String) -> Bool { is_file(path) },
		list = (path : String) <- (fail : #Fail[FileError]) -> Array[String] {
			read_directory(path, (names : Array[String]) -> Array[String] { names }, (kind : Int, message : String) -> Array[String] {
				fail.raise(file_error(path, kind, message))
			})
		},
		create_directory = (path : String) <- (fail : #Fail[FileError]) -> () {
			make_directory(path, () -> () { () }, (kind : Int, message : String) -> () {
				fail.raise(file_error(path, kind, message))
			})
		},
	)
}

file_error = (path : String, kind : Int, message : String) -> FileError {
	kind |> (0) { #NotFound(path) } & (1) { #Denied(path) } & (_) { #IoError(path, message) }
}
