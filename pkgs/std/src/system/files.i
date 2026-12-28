// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Files of text and of bytes. '#Files' is the service that has them. A function that uses files names it, and an
// operation that cannot be done raises a 'FileError':
//
//     settings = (path : String) <- (files : #Files) -> String {
//         catch(() { files.read(path) })
//         |> (#Ok(text)) { text }
//          & (#Error(files.#NotFound(..))) { "" }
//          & (#Error(other)) { raise(other) }
//     }
//
// 'main' receives 'live', the files of the computer. A test provides 'memory', or files of its own. Paths are separated
// by '/'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/coroutines,
	std/concurrency/queues,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	std/system/paths,
	std/system/time/time,
)

(
	#Files(..),
	FileError,
	Contents,
	#NotFound(..),
	#Denied(..),
	#IoFailed(..),
	#Stat(..),
	Change,
	#Created(..),
	#Changed(..),
	#Removed(..),
	live,
	memory,
)

// #NotFound says that no file or directory is at the path.
#NotFound = (path = String)

// #Denied says that the program may not access the path.
#Denied = (path = String)

// #IoFailed says that an operation on the path failed for another reason, which 'message' tells.
#IoFailed = (path = String, message = String)

// FileError is what an operation on files can raise.
FileError = #NotFound | #Denied | #IoFailed

// A #Stat is what is at a path: a file of this many bytes, or a directory, and when it was changed last.
#Stat = (is_directory = Bool, size = Int, modified = time.#Instant)

// Change is what has happened at a path, which each case holds. One change can be reported more than once.
Change = #Created | #Changed | #Removed

// #Created says that something has appeared at the path: it was made, or moved there.
#Created = (String)

// #Changed says that what is at the path has changed. It is reported for the watched path itself when changes were
// lost, so that a program looks at all of it again.
#Changed = (String)

// #Removed says that what was at the path is gone: it was deleted, or moved away.
#Removed = (String)

--- csharp
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Channels;
using System.Threading.Tasks;
using I.Runtime;

// What an operation on a path makes, or why it is not possible.
public static async ValueTask<Result<Bytes, FileError>> ReadBytes(string path)
{
    try
    {
        return new Ok<Bytes>(Bytes.Own(await File.ReadAllBytesAsync(path, Fiber.Cancellation)));
    }
    catch (Exception e) when (IsFailure(path, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

public static ValueTask<Result<ValueTuple, FileError>> WriteBytes(string path, Bytes data) => Attempt(path, async () =>
{
    using var file = File.Create(path);
    await file.WriteAsync(data.Memory, Fiber.Cancellation);
});

public static async ValueTask<Result<ValueTuple, FileError>> ReadChunks(string path, Func<Bytes, ValueTask> action)
{
    FileStream file = null;
    var opened = await Attempt(path, () =>
    {
        file = File.OpenRead(path);
        return Task.CompletedTask;
    });
    if (opened is Error<FileError>) return opened;
    using (file)
    {
        var buffer = new byte[64 * 1024];
        while (true)
        {
            var count = 0;
            var read = await Attempt(path, async () => count = await file.ReadAsync(buffer, Fiber.Cancellation));
            if (read is Error<FileError> || count == 0) return read;
            // Outside 'Attempt', so that what 'action' does is not taken for a failure of this file.
            await action(Bytes.Own(buffer.AsSpan(0, count).ToArray()));
        }
    }
}

// The lines of a file, without their line breaks, '\n' or '\r\n', and without the mark that can start a file.
public static async ValueTask<Result<ValueTuple, FileError>> ReadLines(string path, Func<string, ValueTask> action)
{
    StreamReader reader = null;
    var opened = await Attempt(path, () =>
    {
        reader = new StreamReader(File.OpenRead(path), new UTF8Encoding(false), false, 64 * 1024);
        return Task.CompletedTask;
    });
    if (opened is Error<FileError>) return opened;
    using (reader)
    {
        var buffer = new char[64 * 1024];
        var line = new StringBuilder();
        var first = true;
        while (true)
        {
            var count = 0;
            var read = await Attempt(path, async () => count = await reader.ReadAsync(buffer, Fiber.Cancellation));
            if (read is Error<FileError>) return read;
            var start = first && count > 0 && buffer[0] == '\uFEFF' ? 1 : 0;
            first = false;
            if (count == 0) break;
            for (int at; (at = Array.IndexOf(buffer, '\n', start, count - start)) >= 0; start = at + 1)
            {
                line.Append(buffer, start, at - start);
                // Outside 'Attempt', so that what 'action' does is not taken for a failure of this file.
                await action(Line(line));
                if (Scheduler.Preempting && Scheduler.Preempt()) await Turn.Next;
            }
            line.Append(buffer, start, count - start);
        }
        if (line.Length > 0) await action(Line(line));
        return new Ok<ValueTuple>(default);
    }
}

private static string Line(StringBuilder parts)
{
    if (parts.Length > 0 && parts[^1] == '\r') parts.Length--;
    var line = parts.ToString();
    parts.Clear();
    return line;
}

// The parts go to a file beside 'path', which takes its place when all of them have been written. 'refuse' ends the
// function that produces the parts when one cannot be written.
public static async ValueTask<Result<ValueTuple, FileError>> WriteChunks(
    string path, Func<Func<Bytes, ValueTask>, ValueTask> produce, Func<FileError, ValueTask> refuse)
{
    var temporary = path + "." + Path.GetRandomFileName() + ".part";
    FileStream file = null;
    var done = await Attempt(path, () =>
    {
        // As every other way to write a file says it, and before anything is produced.
        if (Directory.Exists(path)) throw new UnauthorizedAccessException($"Access to the path '{path}' is denied.");
        file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write);
        return Task.CompletedTask;
    });
    if (done is Error<FileError>) return done;
    var moved = false;
    try
    {
        using (file)
        {
            await produce(async part =>
            {
                var written = await Attempt(path, async () => await file.WriteAsync(part.Memory, Fiber.Cancellation));
                if (written is Error<FileError>(var error)) await refuse(error);
            });
            done = await Attempt(path, () => file.FlushAsync(Fiber.Cancellation));
        }
        if (done is Error<FileError>) return done;
        done = await Attempt(path, () =>
        {
            File.Move(temporary, path, true);
            return Task.CompletedTask;
        });
        moved = done is Ok<ValueTuple>;
        return done;
    }
    finally
    {
        if (!moved) Discard(temporary);
    }
}

public static ValueTask<Result<ValueTuple, FileError>> Append(string path, string text) =>
    Attempt(path, () => File.AppendAllTextAsync(path, text, Fiber.Cancellation));

public static ValueTask<Result<ValueTuple, FileError>> Remove(string path) => Attempt(path, () =>
{
    DeleteFile(path);
    return Task.CompletedTask;
});

// Windows removes no file that is read-only, such as the objects of git. As in Go, removing one takes its protection
// away first. A link is removed, and what it leads to stays as it is.
private static void DeleteFile(string path)
{
    try { File.Delete(path); }
    catch (UnauthorizedAccessException) when (IsReadOnly(path))
    {
        File.SetAttributes(path, File.GetAttributes(path) & ~FileAttributes.ReadOnly);
        File.Delete(path);
    }
}

private static void DeleteTree(string path)
{
    try { Directory.Delete(path, true); }
    catch (UnauthorizedAccessException) when (OperatingSystem.IsWindows())
    {
        var inside = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint };
        foreach (var file in Directory.EnumerateFiles(path, "*", inside))
            if (IsReadOnly(file)) File.SetAttributes(file, File.GetAttributes(file) & ~FileAttributes.ReadOnly);
        Directory.Delete(path, true);
    }
}

private static bool IsReadOnly(string path) =>
    OperatingSystem.IsWindows() && File.Exists(path) && File.GetAttributes(path).HasFlag(FileAttributes.ReadOnly);

public static ValueTask<Result<ValueTuple, FileError>> MakeDirectory(string path) => Attempt(path, () =>
{
    try { Directory.CreateDirectory(path); }
    // A directory that is missing is created, so a file is in the way. Windows says so, and other systems do not.
    catch (DirectoryNotFoundException e) { throw new IOException(e.Message, e); }
    return Task.CompletedTask;
});

public static Result<string[], FileError> ReadDirectory(string path)
{
    try
    {
        // Systems name the failure differently if the path is that of a file.
        if (File.Exists(path)) return new Error<FileError>(new IoFailed(path, $"'{path}' is not a directory."));
        return new Ok<string[]>(Directory.EnumerateFileSystemEntries(path)
            .Select(entry => Path.GetFileName(entry)).OrderBy(name => name, StringComparer.Ordinal).ToArray());
    }
    catch (Exception e) when (IsFailure(path, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

public static bool IsFile(string path)
{
    try
    {
        return Followed(path) is FileInfo;
    }
    catch (Exception e) when (IsFailure(path, e, out _))
    {
        return false;
    }
}

// What a path leads to, through symbolic links, as for Go's 'os.Stat', or null if nothing is there.
private static FileSystemInfo Followed(string path)
{
    FileSystemInfo found = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
    if (found.LinkTarget != null) found = found.ResolveLinkTarget(true);
    return found is { Exists: true } ? found : null;
}

// The copy goes to a file beside 'to', which takes its place when it is whole.
public static async ValueTask<Result<ValueTuple, FileError>> CopyFile(string from, string to)
{
    if (Directory.Exists(from)) return new Error<FileError>(new IoFailed(from, $"'{from}' is a directory."));
    if (!File.Exists(from)) return new Error<FileError>(new NotFound(from));
    if (Directory.Exists(to)) return new Error<FileError>(new IoFailed(to, $"'{to}' is a directory."));
    var temporary = to + "." + Path.GetRandomFileName() + ".part";
    try
    {
        return await Attempt(to, async () =>
        {
            using (var source = File.OpenRead(from))
            using (var target = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write))
                await source.CopyToAsync(target, Fiber.Cancellation);
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(temporary, File.GetUnixFileMode(from));
            File.Move(temporary, to, true);
        });
    }
    finally
    {
        Discard(temporary);
    }
}

public static ValueTask<Result<ValueTuple, FileError>> Move(string from, string to)
{
    if (Directory.Exists(from))
    {
        if (Directory.Exists(to) || File.Exists(to)) return Refused(to, $"'{to}' exists.");
        return Attempt(from, () =>
        {
            Directory.Move(from, to);
            return Task.CompletedTask;
        });
    }
    if (!File.Exists(from))
        return ValueTask.FromResult<Result<ValueTuple, FileError>>(new Error<FileError>(new NotFound(from)));
    if (Directory.Exists(to)) return Refused(to, $"'{to}' is a directory.");
    return Attempt(to, () =>
    {
        File.Move(from, to, true);
        return Task.CompletedTask;
    });
}

public static Result<(bool, long, long), FileError> Status(string path)
{
    try
    {
        var found = Followed(path);
        if (found == null) return new Error<FileError>(new NotFound(path));
        var size = found is FileInfo file ? file.Length : 0;
        return new Ok<(bool, long, long)>((found is DirectoryInfo, size, Milliseconds(found.LastWriteTimeUtc)));
    }
    catch (Exception e) when (IsFailure(path, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

private static long Milliseconds(DateTime time) => new DateTimeOffset(time, TimeSpan.Zero).ToUnixTimeMilliseconds();

public static ValueTask<Result<ValueTuple, FileError>> RemoveAll(string path)
{
    // What the program stands on, or all of a disk, is not removed.
    var full = Path.GetFullPath(path);
    var current = Path.GetFullPath(".") + Path.DirectorySeparatorChar;
    var above = Path.TrimEndingDirectorySeparator(full) + Path.DirectorySeparatorChar;
    // Windows and macOS do not tell names apart by case.
    var cases = OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
    if (path == "" || full == Path.GetPathRoot(full) || current.StartsWith(above, cases))
        return Refused(path, $"'{path}' is not removed: it is a root, or the current directory, or one above it.");
    return Attempt(path, () =>
    {
        if (Directory.Exists(path)) DeleteTree(path);
        else if (File.Exists(path)) DeleteFile(path);
        return Task.CompletedTask;
    });
}

public static Result<string, FileError> TemporaryDirectoryOf(string prefix)
{
    try
    {
        return new Ok<string>(Directory.CreateTempSubdirectory(prefix).FullName.Replace('\\', '/'));
    }
    catch (Exception e) when (IsFailure(prefix, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

// What watches the file at 'path', or the directory and below it, from now on.
public static Result<object, FileError> StartWatching(string path)
{
    var isFile = File.Exists(path);
    if (!isFile && !Directory.Exists(path)) return new Error<FileError>(new NotFound(path));
    try
    {
        return new Ok<object>(new Watching(path, isFile));
    }
    catch (Exception e) when (IsFailure(path, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

// The next change, or '#None' once the watching has ended.
public static async ValueTask<Option<Change>> NextChange(object watching)
{
    var changes = ((Watching)watching).Changes.Reader;
    while (await changes.WaitToReadAsync(Fiber.Cancellation))
        if (changes.TryRead(out var change)) return new Some<Change>(change);
    return new None();
}

public static void StopWatching(object watching) => ((Watching)watching).Dispose();

private sealed class Watching : IDisposable
{
    public readonly Channel<Change> Changes = Channel.CreateUnbounded<Change>();
    private readonly FileSystemWatcher watcher;

    public Watching(string path, bool isFile)
    {
        var full = Path.GetFullPath(path);
        watcher = isFile
            ? new FileSystemWatcher(Path.GetDirectoryName(full)!, Path.GetFileName(full))
            : new FileSystemWatcher(full) { IncludeSubdirectories = true };
        watcher.InternalBufferSize = 64 * 1024;
        // The path as it was given, with what it has below it.
        void Report(Func<string, Change> change, string changed)
        {
            var below = isFile ? "." : Path.GetRelativePath(full, changed).Replace('\\', '/');
            Changes.Writer.TryWrite(change(below == "." ? path : Path.TrimEndingDirectorySeparator(path) + "/" + below));
        }
        watcher.Created += (_, e) => Report(at => new Created(at), e.FullPath);
        watcher.Changed += (_, e) => Report(at => new Changed(at), e.FullPath);
        watcher.Deleted += (_, e) => Report(at => new Removed(at), e.FullPath);
        watcher.Renamed += (_, e) =>
        {
            Report(at => new Removed(at), e.OldFullPath);
            Report(at => new Created(at), e.FullPath);
        };
        // Changes were lost, so all of it may have changed.
        watcher.Error += (_, _) => Report(at => new Changed(at), full);
        watcher.EnableRaisingEvents = true;
    }

    public void Dispose()
    {
        watcher.Dispose();
        Changes.Writer.TryComplete();
    }
}

private static ValueTask<Result<ValueTuple, FileError>> Refused(string path, string message) =>
    ValueTask.FromResult<Result<ValueTuple, FileError>>(new Error<FileError>(new IoFailed(path, message)));

private static async ValueTask<Result<ValueTuple, FileError>> Attempt(string path, Func<Task> operation)
{
    try
    {
        await operation();
        return new Ok<ValueTuple>(default);
    }
    catch (Exception e) when (IsFailure(path, e, out var error))
    {
        return new Error<FileError>(error);
    }
}

// Whether an exception is about the file, and the failure that it stands for.
private static bool IsFailure(string path, Exception exception, out FileError error)
{
    error = exception switch
    {
        FileNotFoundException or DirectoryNotFoundException => new NotFound(path),
        // Reading or writing a directory as a file is denied, which does not say what is wrong.
        UnauthorizedAccessException when Directory.Exists(path) => new IoFailed(path, $"'{path}' is a directory."),
        UnauthorizedAccessException => new Denied(path),
        _ => new IoFailed(path, exception.Message),
    };
    return exception is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException;
}

// Removes a file that is no longer wanted, if that is possible.
private static void Discard(string path)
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
// Contents is what a file holds: a text, or bytes.
Contents = String | Bytes

// A #Files reads and writes files and directories.
#Files = (
	// The text of a file, which is UTF-8. The mark with which some programs start such a file is not a part of the
	// text.
	read = (String) <- (#Fail[FileError]) -> String,
	// The bytes of a file.
	read_bytes = (String) <- (#Fail[FileError]) -> Bytes,
	// Passes what a file holds to a function in parts, in order, so that a file of any size can be read.
	read_chunks = [N](String, (Bytes) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Passes each line of a text file to a function, without its line break, as the lines are read.
	read_lines = [N](String, (String) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Replaces what a file holds.
	write = (path : String, text : String) <- (#Fail[FileError]) -> (),
	// Replaces what a file holds with bytes.
	write_bytes = (String, Bytes) <- (#Fail[FileError]) -> (),
	// Replaces what a file holds with the parts that a function passes to its argument. The file is replaced when the
	// function returns, and stays as it was if it does not:
	//
	//     files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) })
	write_chunks = [N](String, ((Bytes) -> ()) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Adds a text to the end of a file.
	append = (path : String, text : String) <- (#Fail[FileError]) -> (),
	// Removes a file. It is not a failure if there is none.
	delete = (String) <- (#Fail[FileError]) -> (),
	// Whether there is a file at the path.
	exists = (String) -> Bool,
	// The names of the files and directories in a directory, in order.
	list = (String) <- (#Fail[FileError]) -> Array[String],
	// Creates a directory and those above it. It is not a failure if it exists.
	create_directory = (String) <- (#Fail[FileError]) -> (),
	// Copies the file at 'source' to 'target', whose file it replaces at once.
	copy = (source : String, target : String) <- (#Fail[FileError]) -> (),
	// Moves the file or directory at 'source' to 'target'. A file there is replaced, and a directory is not.
	rename = (source : String, target : String) <- (#Fail[FileError]) -> (),
	// What is at a path. A symbolic link stands for what it points to.
	stat = (String) <- (#Fail[FileError]) -> #Stat,
	// Removes a file, or a directory with all that it contains. It is not a failure if there is nothing there. A root,
	// the current directory, and those above it are not removed.
	delete_all = (String) <- (#Fail[FileError]) -> (),
	// A new directory among the temporary files, whose name starts with 'prefix', which is removed with all that it
	// contains when the scope ends.
	temporary_directory = (prefix : String = _) <- (#Scope, #Fail[FileError]) -> String,
	// The changes of the file at a path, or in the directory and below it, from now until the scope ends, when the
	// queue is closed. A change can be reported more than once:
	//
	//     queues.each(files.watch("src"), (_) { build() })
	watch = (String) <- (#Scope, #Fail[FileError]) -> queues.#Queue[Change],
)

// live returns the files of the computer.
live = () <- (foreign : #Foreign) -> #Files {
	#Files(
		read        = (path) { to_text(results.or_raise(read_bytes(path))) <- (foreign) },
		read_bytes  = (path) { results.or_raise(read_bytes(path)) <- (foreign) },
		read_chunks = [N](path : String, action : (Bytes) <- (..N) -> ()) { results.or_raise(read_chunks(path, action)) <- (foreign) },
		write       = (path, text) { results.or_raise(write_bytes(path, encoding.to_utf8(text))) <- (foreign) },
		write_bytes = (path, data) { results.or_raise(write_bytes(path, data)) <- (foreign) },
		write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
			results.or_raise(write_chunks(path, produce, (error) { raise(error) })) <- (foreign)
		},
		append           = (path, text) { results.or_raise(append(path, text)) <- (foreign) },
		delete           = (path) { results.or_raise(remove(path)) <- (foreign) },
		exists           = (path) { is_file(path) <- (foreign) },
		list             = (path) { results.or_raise(read_directory(path)) <- (foreign) },
		create_directory = (path) { results.or_raise(make_directory(path)) <- (foreign) },
		read_lines       = [N](path : String, action : (String) <- (..N) -> ()) { results.or_raise(read_lines(path, action)) <- (foreign) },
		copy             = (source, target) { results.or_raise(copy_file(source, target)) <- (foreign) },
		rename           = (source, target) { results.or_raise(move(source, target)) <- (foreign) },
		stat = (path) {
			(is_directory, size, modified) = results.or_raise(status(path)) <- (foreign)
			#Stat(is_directory = is_directory, size = size, modified = time.#Instant(milliseconds = modified))
		},
		delete_all = (path) { results.or_raise(remove_all(path)) <- (foreign) },
		temporary_directory = (prefix : String = "i-") <- (_ : #Scope) {
			scopes.acquire(() { results.or_raise(temporary_directory_of(prefix)) <- (foreign) }, (path) {
				// A directory that cannot be removed stays among the temporary files.
				_ = remove_all(path) <- (foreign)
				()
			})
		},
		watch = (path) <- (_ : #Scope) {
			watching = scopes.acquire(() { results.or_raise(start_watching(path)) <- (foreign) }, (held) { stop_watching(held) <- (foreign) })
			changes = queues.unbounded[Change]()
			scopes.defer(changes.close)
			_ = tasks.start(() { pass_on(watching, changes) <- (foreign) })
			changes
		},
	)
}

// Puts each change that the watching reports into the queue, until it ends.
pass_on = (watching : Any, changes : queues.#Queue[Change]) <- (foreign : #Foreign) -> () {
	next = next_change(watching) <- (foreign)
	next
	|> (#Some(change)) {
		changes.offer(change)
		pass_on(watching, changes)
	}
	 & (#None()) { () }
}

// memory runs 'body' with files that are kept in memory, which start as 'initial', pairs of a path and what the file
// holds, in directories that exist. It returns the result of 'body' with the files that are left, in the order of their
// paths, which are normalized. Every operation does what it does with the files of the computer.
memory = [A, N](initial : Array[(String, Contents)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, Contents)]) {
	tree = arrays.fold(initial, maps.empty(), (tree : Tree, (path : String, contents : Contents)) -> Tree {
		key = paths.normalize(path)
		maps.insert(with_directory(tree, paths.directory(key)), key, contents)
	})
	start : State = (tree = tree, times = maps.empty(), count = 0, watchers = maps.empty())
	states.cell(start, (get, _, update) {
		lookup = (path : String) -> Contents | #Directory | #Nothing { entry(get().tree, paths.normalize(path)) }
		is_file = (path : String) -> Bool { lookup(path) |> (_ : Contents) { #True() } & (_) { #False() } }
		is_nothing = (path : String) -> Bool { lookup(path) == #Nothing() }
		read_contents = (path : String) <- (_ : #Fail[FileError]) -> Contents {
			lookup(path)
			|> (contents : Contents) { contents }
			 & (#Directory()) { raise(directory_failure(path)) }
			 & (#Nothing()) { raise(#NotFound(path = path)) }
		}
		edit = (change : (Tree) -> Tree) {
			_ = update((state) { (..state, tree = change(state.tree)) })
			()
		}
		// Notes the order of a change, which stands for its time, and reports it to those that watch the path.
		report = (path : String, to_change : (String) -> Change) {
			key = paths.normalize(path)
			state = update((state) {
				(..state, count = state.count + 1, times = maps.insert(state.times, key, state.count + 1))
			})
			arrays.each(maps.values(state.watchers), (watcher) {
				@if(is_within(key, watcher.key), watcher.changes.offer(to_change(reported_path(watcher, key))), ())
			})
		}
		// Changes what a path holds, if a file can be there.
		change_file = (path : String, change : (Tree, String) -> Tree) <- (_ : #Fail[FileError]) -> () {
			key = paths.normalize(path)
			(lookup(path), lookup(paths.directory(key)))
			|> ((#Directory(), _)) { raise(directory_failure(path)) }
			 & ((_, #Directory())) { edit((tree) { change(tree, key) }) }
			 & ((_ : Contents | #Nothing, _ : Contents | #Nothing)) { raise(#NotFound(path = path)) }
		}
		put = (path : String, contents : Contents) {
			existed = is_file(path)
			change_file(path, (tree, key) { maps.insert(tree, key, contents) })
			report(path, @if(existed, #Changed, #Created))
		}
		value = body() <- (#Files(
			read        = (path) { to_text(read_contents(path)) },
			read_bytes  = (path) { to_bytes(read_contents(path)) },
			write       = (path, text) { put(path, text) },
			write_bytes = put,
			read_chunks = [N](path : String, action : (Bytes) <- (..N) -> ()) {
				data = to_bytes(read_contents(path))
				@if(bytes.is_empty(data), (), action(data))
			},
			write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
				// Before anything is produced, as with a real file.
				change_file(path, (tree, _) { tree })
				put(path, bytes.concat(coroutines.collect(produce)))
			},
			append = (path, text) { put(path, appended(lookup(path), text)) },
			delete = (path) {
				existed = is_file(path)
				change_file(path, (tree, key) { maps.remove(tree, key) })
				@if(existed, report(path, #Removed), ())
			},
			exists = is_file,
			list = (path) {
				lookup(path)
				|> (#Directory()) { names(get().tree, paths.normalize(path)) }
				 & (#Nothing()) { raise(#NotFound(path = path)) }
				 & (_ : Contents) { raise(#IoFailed(path = path, message = "'" <> path <> "' is not a directory.")) }
			},
			create_directory = (path) {
				key = paths.normalize(path)
				@if(is_under_file(get().tree, key), raise(#IoFailed(path = path, message = "A file is in the way.")), ())
				existed = not(is_nothing(path))
				edit((tree) { with_directory(tree, key) })
				@if(existed, (), report(path, #Created))
			},
			read_lines = [N](path : String, action : (String) <- (..N) -> ()) {
				arrays.each(split_lines(to_text(read_contents(path))), action)
			},
			copy = (source, target) { put(target, read_contents(source)) },
			rename = (source, target) {
				(old, new) = (paths.normalize(source), paths.normalize(target))
				lookup(source)
				|> (#Nothing()) { raise(#NotFound(path = source)) }
				 & (contents : Contents) {
					@if(old == new, (), {
						put(target, contents)
						edit((tree) { maps.remove(tree, old) })
						report(source, #Removed)
					})
				 }
				 & (#Directory()) {
					@if(is_nothing(target), (), raise(#IoFailed(path = target, message = "'" <> target <> "' exists.")))
					@if(is_within(new, old), raise(#IoFailed(path = source, message = "A directory cannot move into itself.")), ())
					@if(lookup(paths.directory(new)) == #Directory(), (), raise(#NotFound(path = target)))
					edit((tree) { moved(tree, old, new) })
					report(source, #Removed)
					report(target, #Created)
				 }
			},
			stat = (path) {
				modified = time.#Instant(milliseconds = maps.get_or(get().times, paths.normalize(path), 0))
				lookup(path)
				|> (contents : Contents) {
					#Stat(is_directory = #False(), size = bytes.length(to_bytes(contents)), modified = modified)
				}
				 & (#Directory()) { #Stat(is_directory = #True(), size = 0, modified = modified) }
				 & (#Nothing()) { raise(#NotFound(path = path)) }
			},
			delete_all = (path) {
				key = paths.normalize(path)
				is_protected = arrays.all(paths.segments(key), (part) { part == "." || part == ".." })
				@if(
					is_protected,
					raise(#IoFailed(
						path    = path,
						message = "'" <> path <> "' is not removed: it is a root, or the current directory, or one above it.",
					)),
					(),
				)
				existed = not(is_nothing(path))
				edit((tree) { maps.filter(tree, (other, _) { not(is_within(other, key)) }) })
				@if(existed, report(path, #Removed), ())
			},
			temporary_directory = (prefix : String = "i-") <- (_ : #Scope) {
				@if(
					strings.contains(prefix, "/"),
					raise(#IoFailed(path = prefix, message = "The prefix of a name cannot contain '/'.")),
					(),
				)
				count = update((state) { (..state, count = state.count + 1) }).count
				path = "/tmp/" <> prefix <> show(count)
				edit((tree) { with_directory(tree, path) })
				scopes.defer(() {
					edit((tree) { maps.filter(tree, (other, _) { not(is_within(other, path)) }) })
				})
				path
			},
			watch = (path) <- (_ : #Scope) {
				@if(is_nothing(path), raise(#NotFound(path = path)), ())
				changes = queues.unbounded[Change]()
				id = update((state) {
					watcher = (path = path, key = paths.normalize(path), changes = changes)
					(..state, count = state.count + 1, watchers = maps.insert(state.watchers, state.count + 1, watcher))
				}).count
				scopes.defer(() {
					_ = update((state) { (..state, watchers = maps.remove(state.watchers, id)) })
					changes.close()
				})
				changes
			},
		))
		(value = value, files = arrays.choose(maps.to_array(get().tree), ((path, node)) {
			node |> (contents : Contents) { #Some((path, contents)) } & (#Directory()) { #None() }
		}))
	})
}

// The files in memory, the order of the changes of each path, and those that watch.
State = (tree = Tree, times = #Map[String, Int], count = Int, watchers = #Map[Int, Watcher])

// What is at each normalized path. The directories that are always there are not among them.
Tree = #Map[String, Contents | #Directory]

// One that watches a path, which it gave, and the changes that it has not received yet.
Watcher = (path = String, key = String, changes = queues.#Queue[Change])

#Directory = ()
#Nothing = ()

// Whether a normalized path is the other one or below it.
is_within = (path : String, directory : String) -> Bool {
	path == directory
		|| strings.starts_with(path, without_slash(directory) <> "/")
		|| { directory == "." && not(strings.starts_with(path, "/")) }
}

// The path below what a watcher watches, as it gave the latter.
reported_path = (watcher : Watcher, key : String) -> String {
	@if(key == watcher.key, watcher.path, {
		below = @if(watcher.key == ".", key, strings.skip(key, strings.length(watcher.key) + 1))
		without_slash(watcher.path) <> "/" <> below
	})
}

// A path without a '/' at its end.
without_slash = (path : String) -> String {
	@if(strings.ends_with(path, "/"), strings.slice(path, 0, strings.length(path) - 1), path)
}

// The tree with what is at 'from' and below it moved to 'to'.
moved = (tree : Tree, from : String, to : String) -> Tree {
	arrays.fold(maps.to_array(tree), tree, (after : Tree, (path, node)) -> Tree {
		@if(
			is_within(path, from),
			maps.insert(maps.remove(after, path), to <> strings.skip(path, strings.length(from)), node),
			after,
		)
	})
}

// The lines of a text, without their line breaks, '\n' or '\r\n'.
split_lines = (text : String) -> Array[String] {
	parts = strings.split(text, "\n")
	count = arrays.length(parts)
	lines = @if(arrays.at(parts, count - 1) == "", arrays.take(parts, count - 1), parts)
	arrays.map(lines, (line) { @if(strings.ends_with(line, "\r"), strings.slice(line, 0, strings.length(line) - 1), line) })
}

// The failure of what is done with a file at the path of a directory, with the words of the system for it.
directory_failure = (path : String) -> FileError { #IoFailed(path = path, message = "'" <> path <> "' is a directory.") }

entry = (tree : Tree, path : String) -> Contents | #Directory | #Nothing {
	is_always_there = arrays.all(paths.segments(path), (part) { part == "." || part == ".." || strings.ends_with(part, ":") })
	@if(is_always_there, #Directory(), maps.get_or(tree, path, #Nothing()))
}

// Whether the path or one above it is that of a file.
is_under_file = (tree : Tree, path : String) -> Bool {
	entry(tree, path)
	|> (_ : Contents) { #True() }
	 & (#Directory()) { #False() }
	 & (#Nothing()) { is_under_file(tree, paths.directory(path)) }
}

// The tree with a directory at the path, and with those above it.
with_directory = (tree : Tree, path : String) -> Tree {
	@if(entry(tree, path) == #Nothing(), maps.insert(with_directory(tree, paths.directory(path)), path, #Directory()), tree)
}

// The text that a file holds, without the mark at its start.
to_text =
	  (text : String) -> String { @if(strings.starts_with(text, "\u{feff}"), strings.skip(text, 1), text) }
	& (data : Bytes) -> String { to_text(encoding.from_utf8_lossy(data)) }

to_bytes =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

// What a file holds after a text is added to what it held, if anything.
appended = (before : Contents | #Directory | #Nothing, text : String) -> Contents {
	before
	|> (old : String) { old <> text }
	 & (old : Bytes) { bytes.concat(arrays.of(old, encoding.to_utf8(text))) }
	 & (_ : #Directory | #Nothing) { text }
}

// The names of what is directly in a directory, in order.
names = (tree : Tree, directory : String) -> Array[String] {
	parent = @if(directory == ".", "", directory)
	maps.keys(tree)
	|> arrays.filter((path) { paths.directory(path) == parent })
	|> arrays.map(paths.name)
}
