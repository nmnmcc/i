// SPDX-License-Identifier: GPL-3.0-or-later

// Operating system queries used by the command line. A recursive directory walk must
// distinguish a symbolic link from its target, even when the target is a directory.

(
	is_link,
	absolute,
	executable,
	settings,
	temporary,
	input,
	permissions,
	finish,
)

// is_link checks the entry itself. The file service reports errors on inaccessible entries.
is_link : (String) <- (#Foreign) -> Bool = @extern("i_tool_is_link")

// absolute returns the path of an existing file after resolving symbolic links.
absolute = (path : String) <- (_ : #Foreign) -> Option[String] { arrays.first(real(path)) }

real : (String) <- (#Foreign) -> Array[String] = @extern("i_tool_absolute")

// executable resolves the compiler itself, including a symbolic link on PATH.
executable = () <- (_ : #Foreign) -> Option[String] { arrays.first(self()) }

self : () <- (#Foreign) -> Array[String] = @extern("i_tool_executable", pure = #True())

// settings returns the build target, version, configured Clang path, availability
// of static libc and any extra library directory. The seed uses the same settings.
settings : () -> ("darwin" | "glibc" | "musl", String, String, Bool, String) = @extern("i_tool_settings", pure = #True())

// temporary creates a private directory next to a build's final destination.
temporary = (dir : String) <- (_ : #Foreign) -> Option[String] { arrays.first(make(dir)) }

make : (String) -> Array[String] = @extern("i_tool_temporary")

// finish selects the compiler's own leak report after the last child exits.
finish : () <- (#Foreign) -> () = @extern("i_tool_finish", pure = #True())

// input reads bytes so the formatter can reject malformed UTF-8 on a pipe.
input = () <- (_ : #Foreign) -> Option[Bytes] { arrays.first(standard_input()) }

standard_input : () -> Array[Bytes] = @extern("i_tool_input")

// permissions copies the mode of a regular file before replacing it.
permissions : (String, String) -> Bool = @extern("i_tool_permissions")
