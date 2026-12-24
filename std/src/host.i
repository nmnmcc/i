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
using System.Threading;
using I.Runtime;

public static void Write(string text) => global::System.Console.Out.Write(text);

public static void WriteError(string text) => global::System.Console.Error.Write(text);

public static R Line<R>(Func<string, R> some, Func<R> none)
{
    var line = global::System.Console.In.ReadLine();
    return line == null ? none() : some(line);
}

public static string ReadToEnd() => global::System.Console.In.ReadToEnd();

// An operation on a file either succeeds or says what kind of failure stopped it: 0 for a path that does not exist,
// 1 for one that may not be accessed, and 2 for anything else.
public static R ReadFile<R>(string path, Func<string, R> done, Func<long, string, R> failed)
{
    string text = null;
    var error = Attempt(() => text = File.ReadAllText(path));
    return error.Kind < 0 ? done(text) : failed(error.Kind, error.Message);
}

public static R ReadBytes<R>(string path, Func<Bytes, R> done, Func<long, string, R> failed)
{
    Bytes data = null;
    var error = Attempt(() => data = Bytes.Own(File.ReadAllBytes(path)));
    return error.Kind < 0 ? done(data) : failed(error.Kind, error.Message);
}

public static R WriteBytes<R>(string path, Bytes data, Func<R> done, Func<long, string, R> failed)
{
    var error = Attempt(() =>
    {
        using var file = File.Create(path);
        file.Write(data.Memory.Span);
    });
    return error.Kind < 0 ? done() : failed(error.Kind, error.Message);
}

public static R ReadChunks<R>(string path, Action<Bytes> consume, Func<R> done, Func<long, string, R> failed)
{
    FileStream file = null;
    var error = Attempt(() => file = File.OpenRead(path));
    if (error.Kind >= 0) return failed(error.Kind, error.Message);
    using (file)
    {
        var buffer = new byte[64 * 1024];
        while (true)
        {
            var count = 0;
            error = Attempt(() => count = file.Read(buffer));
            if (error.Kind >= 0) return failed(error.Kind, error.Message);
            if (count == 0) return done();
            // Outside 'Attempt', so that what 'consume' does is not taken for a failure of this file.
            consume(Bytes.Own(buffer.AsSpan(0, count).ToArray()));
        }
    }
}

// The parts go to a file beside 'path', which takes its place when all of them have been written.
public static R WriteChunks<R>(string path, Action<Action<Bytes>> produce, Func<R> done, Func<long, string, R> failed)
{
    var temporary = path + "." + Path.GetRandomFileName() + ".part";
    FileStream file = null;
    var error = Attempt(() => file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write));
    if (error.Kind >= 0) return failed(error.Kind, error.Message);
    var moved = false;
    try
    {
        using (file)
        {
            produce(part =>
            {
                var written = Attempt(() => file.Write(part.Memory.Span));
                if (written.Kind >= 0) failed(written.Kind, written.Message);
            });
            error = Attempt(file.Flush);
        }
        if (error.Kind < 0) error = Attempt(() => File.Move(temporary, path, true));
        if (error.Kind >= 0) return failed(error.Kind, error.Message);
        moved = true;
        return done();
    }
    finally
    {
        if (!moved) Attempt(() => File.Delete(temporary));
    }
}

public static R WriteFile<R>(string path, string text, Func<R> done, Func<long, string, R> failed)
{
    var error = Attempt(() => File.WriteAllText(path, text));
    return error.Kind < 0 ? done() : failed(error.Kind, error.Message);
}

public static R AppendFile<R>(string path, string text, Func<R> done, Func<long, string, R> failed)
{
    var error = Attempt(() => File.AppendAllText(path, text));
    return error.Kind < 0 ? done() : failed(error.Kind, error.Message);
}

public static R DeleteFile<R>(string path, Func<R> done, Func<long, string, R> failed)
{
    var error = Attempt(() => File.Delete(path));
    return error.Kind < 0 ? done() : failed(error.Kind, error.Message);
}

public static R MakeDirectory<R>(string path, Func<R> done, Func<long, string, R> failed)
{
    var error = Attempt(() => Directory.CreateDirectory(path));
    return error.Kind < 0 ? done() : failed(error.Kind, error.Message);
}

public static R ReadDirectory<R>(string path, Func<string[], R> done, Func<long, string, R> failed)
{
    string[] names = null;
    var error = Attempt(() => names = Directory.EnumerateFileSystemEntries(path)
        .Select(entry => Path.GetFileName(entry)).OrderBy(name => name, StringComparer.Ordinal).ToArray());
    return error.Kind < 0 ? done(names) : failed(error.Kind, error.Message);
}

public static bool IsFile(string path) => File.Exists(path);

public static long WallClock() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

public static long Monotonic() => global::System.Environment.TickCount64;

public static void Pause(long milliseconds) => global::I.Runtime.Cancellation.Sleep(milliseconds);

public static long RandomBits() => global::System.Random.Shared.NextInt64(long.MinValue, long.MaxValue);

public static string[] CommandLine() => global::I.Runtime.Runtime.Arguments;

public static R EnvironmentValue<R>(string name, Func<string, R> some, Func<R> none)
{
    var value = global::System.Environment.GetEnvironmentVariable(name);
    return value == null ? none() : some(value);
}

public static void Terminate(long status) => global::System.Environment.Exit(checked((int)status));

// The text of a failure that nothing handled: a string is shown as it is, and another value as i source text.
public static string Describe<E>(E failure) => failure as string ?? global::I.Runtime.Runtime.Show(failure);

private static (long Kind, string Message) Attempt(Action operation)
{
    try
    {
        operation();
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
	random = #Random(next = () -> Int { random_bits() })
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
	catch(() <- (fail : #Fail[E]) { main() <- (console, disk(), clock, random, process, log, #Network(), fail) })
	|> (#Ok(status : Int)) { status }
	 & (#Ok(_)) { 0 }
	 & (#Error(failure)) {
		write_error("error: " <> describe(failure) <> "\n")
		1
	 }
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
