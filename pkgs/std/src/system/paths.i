// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Paths of files, as text. Nothing here reads the file system; 'std/system/files' does. The separator is '/' on every
// platform. Windows, which accepts it, also has '\', and a path that has it is given back with '/'.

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

--- csharp pure
using System;
using System.Collections.Generic;
using System.IO;

// The parts, one after the other. A part that is absolute replaces what is before it.
public static string Combined(string[] parts) => parts.Length == 0 ? "" : Plain(Path.Combine(parts));

public static string Parent(string path) => Plain(Path.GetDirectoryName(path) ?? "");

public static string Name(string path) => Path.GetFileName(path);

public static string Stem(string path) => Path.GetFileNameWithoutExtension(path);

public static string Extension(string path) => Path.GetExtension(path);

public static string WithExtension(string path, string extension) => Plain(Path.ChangeExtension(path, extension));

public static bool IsAbsolute(string path) => Path.IsPathRooted(path);

public static string Relative(string from, string to) =>
    Plain(Path.GetRelativePath(from.Length == 0 ? "." : from, to.Length == 0 ? "." : to));

public static string[] Segments(string path) => Plain(path).Split('/', StringSplitOptions.RemoveEmptyEntries);

// The path with '/' as its only separator. Where '\' is not a separator, it is a part of a name.
private static string Plain(string path) => path.Replace(Path.DirectorySeparatorChar, '/');

// The same path without '.', without '..' where a directory comes before it, and without repeated separators.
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

--- i
// The parts joined with a separator, such as 'paths.join("src", "main.i")'.
join = (..parts : String) -> String { combined(arrays.of(..parts)) }

// The path without its last part, or "" if it has one part only.
directory = (path : String) -> String { parent(path) }

// The region also defines:
// name(path) - the last part of a path, such as "main.i".
// stem(path) - the name without its extension, such as "main".
// extension(path) - the extension with its '.', such as ".i", or "".
// with_extension(path, extension) - the path with another extension.
// is_absolute(path) - whether the path starts at a root.
// relative(from, to) - the path that leads from one directory to another path.
// segments(path) - the parts of a path between separators.
// normalize(path) - the path without '.' and unneeded '..' and separators.
