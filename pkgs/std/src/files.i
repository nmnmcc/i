// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Files of text and of bytes. '#Files' is the service that has them. A function that uses files names it, and an
// operation that cannot be done raises a 'FileError':
//
//     settings = (path : String) <- (files : #Files) -> String {
//         catch(() { files.read(path) }) |> (#Ok(text)) { text } & (#Error(_)) { "" }
//     }
//
// 'main' receives 'live', the files of the computer. A test provides 'memory', or files of its own. Paths are separated
// by '/'.

(
	std/arrays,
	binary = (Bytes) = std/bytes,
	(if) = std/core,
	std/coroutines,
	std/encoding,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	std/paths,
	(cell) = std/states,
	std/strings,
)

(
	#Files(..),
	FileError,
	Contents,
	#NotFound(..),
	#Denied(..),
	#IoError(..),
	live,
	memory,
)

--- C#
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using I.Runtime;

// An operation on a file either succeeds or says what kind of failure stopped it: 0 for a path that does not exist,
// 1 for one that may not be accessed, and 2 for anything else.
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
        // As every other way to write a file says it, and before anything is produced.
        if (Directory.Exists(path)) throw new UnauthorizedAccessException($"Access to the path '{path}' is denied.");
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
        if (!moved) Discard(temporary);
    }
}

public static async ValueTask<R> Append<R>(
    string path, string text, Func<ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    var error = await Attempt(() => File.AppendAllTextAsync(path, text, Fiber.Cancellation));
    return error.Kind < 0 ? await done() : await failed(error.Kind, error.Message);
}

public static async ValueTask<R> Remove<R>(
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
        try { Directory.CreateDirectory(path); }
        // A directory that is missing is created, so a file is in the way. Windows says so, and other systems do not.
        catch (DirectoryNotFoundException e) { throw new IOException(e.Message, e); }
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
        // Systems name the failure differently if the path is that of a file.
        if (File.Exists(path)) throw new DirectoryNotFoundException($"'{path}' is not a directory.");
        names = Directory.EnumerateFileSystemEntries(path)
            .Select(entry => Path.GetFileName(entry)).OrderBy(name => name, StringComparer.Ordinal).ToArray();
        return Task.CompletedTask;
    });
    return error.Kind < 0 ? await done(names) : await failed(error.Kind, error.Message);
}

public static bool IsFile(string path) => File.Exists(path);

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
// There is no file or directory at the path.
#NotFound = (String)

// The program may not access the path.
#Denied = (String)

// Another failure: the path and what went wrong.
#IoError = (String, String)

FileError = #NotFound | #Denied | #IoError

// What a file holds: a text, or bytes.
Contents = String | Bytes

#Files = (
	// The text of a file, which is UTF-8. The mark with which some programs start such a file is not a part of the text.
	read       = (String) <- (#Fail[FileError]) -> String,
	read_bytes = (String) <- (#Fail[FileError]) -> Bytes,
	// Passes what a file holds to a function in parts, in order, so that a file of any size can be read.
	read_chunks = [N](String, (Bytes) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Replaces what a file holds.
	write       = (String, String) <- (#Fail[FileError]) -> (),
	write_bytes = (String, Bytes) <- (#Fail[FileError]) -> (),
	// Replaces what a file holds with the parts that a function passes to its argument. The file is replaced when the
	// function returns, and stays as it was if it does not:
	//
	//     files.write_chunks("upload.bin", (write) { http.each_chunk(request, write) })
	write_chunks = [N](String, ((Bytes) -> ()) <- (..N) -> ()) <- (..N, #Fail[FileError]) -> (),
	// Adds a text to the end of a file.
	append = (String, String) <- (#Fail[FileError]) -> (),
	// Removes a file. It is not a failure if there is none.
	delete = (String) <- (#Fail[FileError]) -> (),
	// Whether there is a file at the path.
	exists = (String) -> Bool,
	// The names of the files and directories in a directory, in order.
	list = (String) <- (#Fail[FileError]) -> Array[String],
	// Creates a directory and those above it. It is not a failure if it exists.
	create_directory = (String) <- (#Fail[FileError]) -> (),
)

// The files of the computer.
live = () <- (foreign : #Foreign) -> #Files {
	#Files(
		read       = (path : String) -> String { as_text(whole(path)) <- (foreign) },
		read_bytes = (path : String) -> Bytes { whole(path) <- (foreign) },
		read_chunks = [N](path : String, consume : (Bytes) <- (..N) -> ()) {
			read_chunks(path, consume, done, refused(path)) <- (foreign)
		},
		write       = (path : String, text : String) { write_bytes(path, encoding.to_utf8(text), done, refused(path)) <- (foreign) },
		write_bytes = (path : String, data : Bytes) { write_bytes(path, data, done, refused(path)) <- (foreign) },
		write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
			write_chunks(path, produce, done, refused(path)) <- (foreign)
		},
		append = (path : String, text : String) { append(path, text, done, refused(path)) <- (foreign) },
		delete = (path : String) { remove(path, done, refused(path)) <- (foreign) },
		exists = (path : String) -> Bool { is_file(path) <- (foreign) },
		list = (path : String) -> Array[String] {
			read_directory(path, (names : Array[String]) -> Array[String] { names }, refused(path)) <- (foreign)
		},
		create_directory = (path : String) { make_directory(path, done, refused(path)) <- (foreign) },
	)
}

whole = (path : String) -> Bytes { read_bytes(path, (data : Bytes) -> Bytes { data }, refused(path)) }

done = () -> () { () }

// Raises what an operation on a path reports.
refused = (path : String) <- (fail : #Fail[FileError]) -> (Int, String) -> Never {
	(kind : Int, message : String) {
		fail.raise(kind |> (0) { #NotFound(path) } & (1) { #Denied(path) } & (_) { #IoError(path, message) })
	}
}

// Runs 'body' with files that are kept in memory, starting with 'initial' as pairs of a path and what it holds, in
// directories that exist. The result has the files that are left, in the order of their paths, which are normalized. Every
// operation does what it does with real files.
memory = [A, N](initial : Array[(String, Contents)], body : () <- (..N, #Files) -> A) -> (value = A, files = Array[(String, Contents)]) {
	started = arrays.fold(initial, maps.empty(), (entries : Entries, (path : String, contents : Contents)) -> Entries {
		key = paths.normalize(path)
		maps.insert(with_directory(entries, paths.directory(key)), key, contents)
	})
	cell(started, (get : () -> Entries, _ : (Entries) -> (), update : ((Entries) -> Entries) -> Entries) {
		found = (path : String) -> Contents | #Directory | #Nothing { entry(get(), paths.normalize(path)) }
		contents = (path : String) <- (fail : #Fail[FileError]) -> Contents {
			found(path)
			|> (held : Contents) { held }
			 & (#Directory()) { fail.raise(#Denied(path)) }
			 & (#Nothing()) { fail.raise(#NotFound(path)) }
		}
		// Changes what a path holds, if a file can be there.
		change = (path : String, next : (Entries, String) -> Entries) <- (fail : #Fail[FileError]) -> () {
			key = paths.normalize(path)
			(found(path), found(paths.directory(key)))
			|> ((#Directory(), _)) { fail.raise(#Denied(path)) }
			 & ((_, #Directory())) {
				_ = update((entries : Entries) -> Entries { next(entries, key) })
				()
			 }
			 & (_) { fail.raise(#NotFound(path)) }
		}
		put = (path : String, held : Contents) {
			change(path, (entries : Entries, key : String) -> Entries { maps.insert(entries, key, held) })
		}
		value = body() <- (#Files(
			read        = (path : String) -> String { as_text(contents(path)) },
			read_bytes  = (path : String) -> Bytes { as_bytes(contents(path)) },
			write       = put,
			write_bytes = put,
			read_chunks = [N](path : String, consume : (Bytes) <- (..N) -> ()) {
				data = as_bytes(contents(path))
				@if(binary.is_empty(data), (), consume(data))
			},
			write_chunks = [N](path : String, produce : ((Bytes) -> ()) <- (..N) -> ()) {
				// Before anything is produced, as with a real file.
				change(path, (entries : Entries, _ : String) -> Entries { entries })
				put(path, binary.concat(coroutines.collect(produce)))
			},
			append = (path : String, text : String) {
				change(path, (entries : Entries, key : String) -> Entries {
					maps.insert(entries, key, joined(entry(entries, key), text))
				})
			},
			delete = (path : String) { change(path, (entries : Entries, key : String) -> Entries { maps.remove(entries, key) }) },
			exists = (path : String) -> Bool { found(path) |> (_ : Contents) { #True() } & (_) { #False() } },
			list = (path : String) <- (fail : #Fail[FileError]) -> Array[String] {
				found(path)
				|> (#Directory()) { names_in(get(), paths.normalize(path)) }
				 & (_) { fail.raise(#NotFound(path)) }
			},
			create_directory = (path : String) <- (fail : #Fail[FileError]) -> () {
				key = paths.normalize(path)
				@if(under_file(get(), key), fail.raise(#IoError(path, "A file is in the way.")), ())
				_ = update((entries : Entries) -> Entries { with_directory(entries, key) })
				()
			},
		))
		(value = value, files = arrays.choose(maps.to_array(get()), ((path : String, held : Contents | #Directory)) -> Option[(String, Contents)] {
			held |> (contents : Contents) { #Some((path, contents)) } & (#Directory()) { #None() }
		}))
	})
}

#Directory = ()
#Nothing = ()

// What is at each normalized path. The directories that are always there are not among them.
Entries = #Map[String, Contents | #Directory]

entry = (entries : Entries, path : String) -> Contents | #Directory | #Nothing {
	always = arrays.forall(paths.segments(path), (part : String) { part == "." || part == ".." || strings.ends_with(part, ":") })
	always |> (#True()) { #Directory() } & (#False()) {
		maps.get(entries, path) |> (#Some(found)) { found } & (#None()) { #Nothing() }
	}
}

// Whether the path or one above it is that of a file.
under_file = (entries : Entries, path : String) -> Bool {
	entry(entries, path)
	|> (_ : Contents) { #True() }
	 & (#Directory()) { #False() }
	 & (#Nothing()) { under_file(entries, paths.directory(path)) }
}

// The entries with a directory at the path, and with those above it.
with_directory = (entries : Entries, path : String) -> Entries {
	entry(entries, path)
	|> (#Nothing()) { maps.insert(with_directory(entries, paths.directory(path)), path, #Directory()) }
	 & (_) { entries }
}

// The text that a file holds, without the mark at its start.
as_text =
	  (text : String) -> String { strings.starts_with(text, "\u{feff}") |> (#True()) { strings.skip(text, 1) } & (#False()) { text } }
	& (data : Bytes) -> String { as_text(encoding.from_utf8_lossy(data)) }

as_bytes =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

// What a file holds after a text is added to what it held, if anything.
joined = (before : Contents | #Directory | #Nothing, text : String) -> Contents {
	before
	|> (old : String) { old <> text }
	 & (old : Bytes) { binary.concat(arrays.of(old, encoding.to_utf8(text))) }
	 & (_) { text }
}

// The names of what is directly in a directory, in order.
names_in = (entries : Entries, directory : String) -> Array[String] {
	parent = @if(directory == ".", "", directory)
	maps.keys(entries)
	|> arrays.filter((path : String) { paths.directory(path) == parent })
	|> arrays.map(paths.name)
}
