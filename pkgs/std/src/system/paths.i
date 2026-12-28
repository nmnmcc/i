// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Paths of files, as text. Nothing here reads the file system; 'std/system/files' does. The separator is '/' on every
// platform. Windows, which accepts it, also has '\', and a path that has it is given back with '/'.
//
//     source = paths.join("src", "main.i")                        // "src/main.i"
//     compiled = paths.name(paths.with_extension(source, ".dll")) // "main.dll"

(
	std/collections/arrays,
	(csharp) = std/languages,
)

(
	join,
	directory,
	name,
	stem,
	extension,
	with_extension,
	is_absolute,
	normalize,
	relative,
	segments,
)

// join returns the parts joined with separators, such as 'paths.join("src", "main.i")'. A part that is absolute
// replaces what is before it.
join = (..parts : String) -> String { combined(arrays.of(..parts)) }

// directory returns the path without its last part, or "" if it has one part only.
directory = (path : String) -> String { parent(path) }

--- csharp pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.IO;

public static string Combined(ImmutableArray<string> parts) => parts.Length == 0 ? "" : Plain(Path.Combine([.. parts]));

public static string Parent(string path) => Plain(Path.GetDirectoryName(path) ?? "");

// name returns the last part of a path, such as "main.i".
public static string Name(string path) => Path.GetFileName(path);

// stem returns the name of a path without its extension, such as "main".
public static string Stem(string path) => Path.GetFileNameWithoutExtension(path);

// extension returns the extension of a path with its '.', such as ".i", or "" if it has none.
public static string Extension(string path) => Path.GetExtension(path);

// with_extension returns the path with the extension 'extension', with or without its '.', in place of its own.
public static string WithExtension(string path, string extension) => Plain(Path.ChangeExtension(path, extension));

// is_absolute reports whether the path starts at a root.
public static bool IsAbsolute(string path) => Path.IsPathRooted(path);

// normalize returns the path without '.', without '..' where a directory comes before it, and without repeated
// separators. A path of which nothing is left is ".".
public static string Normalize(string path)
{
    path = Plain(path);
    var root = Plain(Path.GetPathRoot(path) ?? "");
    var kept = new List<string>();
    foreach (var segment in Segments(path.Substring(root.Length)))
    {
        if (segment == ".") continue;
        if (segment == ".." && kept.Count > 0 && kept[^1] != "..") kept.RemoveAt(kept.Count - 1);
        else if (segment != ".." || root.Length == 0) kept.Add(segment);
    }
    var joined = root + string.Join('/', kept);
    return joined.Length == 0 ? "." : joined;
}

// relative returns the path that leads from the directory 'from' to the path 'to'. An empty path is the current
// directory.
public static string Relative(string from, string to) =>
    Plain(Path.GetRelativePath(from.Length == 0 ? "." : from, to.Length == 0 ? "." : to));

// segments returns the parts of a path between its separators.
public static string[] Segments(string path) => Plain(path).Split('/', StringSplitOptions.RemoveEmptyEntries);

// The path with '/' as its only separator. Where '\' is not a separator, it is a part of a name.
private static string Plain(string path) => path.Replace(Path.DirectorySeparatorChar, '/');
