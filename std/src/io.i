// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Input and output: the console, files, and the environment of the program. A file operation that cannot be done
// raises a message.

(
	(Option, #Some, #None) = std/options,
)
(print, write, print_error, read_line, read_all, read_file, write_file, append_file, file_exists, delete_file, arguments, environment, exit)

--- C#
using System;
using System.IO;

// Writes a line to standard output.
public static void Print(string text) => Console.WriteLine(text);

// Writes to standard output without a line break.
public static void Write(string text) => Console.Write(text);

// Writes a line to standard error.
public static void PrintError(string text) => Console.Error.WriteLine(text);

public static R Line<R>(Func<string, R> some, Func<R> none)
{
    var line = Console.ReadLine();
    return line == null ? none() : some(line);
}

// The rest of standard input.
public static string ReadAll() => Console.In.ReadToEnd();

public static R ReadText<R>(string path, Func<string, R> done, Func<string, R> failed)
{
    string text = null;
    var error = Attempt(() => text = File.ReadAllText(path));
    return error == null ? done(text) : failed(error);
}

public static R WriteText<R>(string path, string text, Func<R> done, Func<string, R> failed)
{
    var error = Attempt(() => File.WriteAllText(path, text));
    return error == null ? done() : failed(error);
}

public static R AppendText<R>(string path, string text, Func<R> done, Func<string, R> failed)
{
    var error = Attempt(() => File.AppendAllText(path, text));
    return error == null ? done() : failed(error);
}

public static R Remove<R>(string path, Func<R> done, Func<string, R> failed)
{
    var error = Attempt(() => File.Delete(path));
    return error == null ? done() : failed(error);
}

public static bool FileExists(string path) => File.Exists(path);

public static string[] Arguments() => global::I.Runtime.Runtime.Arguments;

public static R Variable<R>(string name, Func<string, R> some, Func<R> none)
{
    var value = Environment.GetEnvironmentVariable(name);
    return value == null ? none() : some(value);
}

public static void Terminate(long status) => Environment.Exit(checked((int)status));

// The message of the error that stopped a file operation, or null.
private static string Attempt(Action operation)
{
    try
    {
        operation();
        return null;
    }
    catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
    {
        return e.Message;
    }
}

--- i
// The next line of standard input, without its line break, or '#None' at the end of the input.
read_line = () -> Option(String) {
	line((text : String) -> Option(String) { #Some(text) }, () -> Option(String) { #None() })
}

// The text of a file, which is UTF-8.
read_file = (path : String) <- (fail : #Fail(String)) -> String {
	read_text(path, (text : String) -> String { text }, (message : String) -> String { fail.raise(message) })
}

// Replaces the contents of a file.
write_file = (path : String, text : String) <- (fail : #Fail(String)) -> () {
	write_text(path, text, () -> () { () }, (message : String) -> () { fail.raise(message) })
}

// Adds to the end of a file.
append_file = (path : String, text : String) <- (fail : #Fail(String)) -> () {
	append_text(path, text, () -> () { () }, (message : String) -> () { fail.raise(message) })
}

delete_file = (path : String) <- (fail : #Fail(String)) -> () {
	remove(path, () -> () { () }, (message : String) -> () { fail.raise(message) })
}

// The value of an environment variable, if it is set.
environment = (name : String) -> Option(String) {
	variable(name, (value : String) -> Option(String) { #Some(value) }, () -> Option(String) { #None() })
}

// Ends the program with an exit status.
exit = (status : Int) -> Never {
	terminate(status)
	panic("io.exit: the program did not end.")
}

// The region also defines 'print', 'write', 'print_error', 'read_all', 'file_exists', and 'arguments'. 'arguments'
// is the arguments of the program after its name; 'i run' passes those that follow '--'.
