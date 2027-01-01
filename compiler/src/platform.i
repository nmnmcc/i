// SPDX-License-Identifier: GPL-3.0-or-later

// Operating system queries used by the command line. A recursive directory walk must
// distinguish a symbolic link from its target, even when the target is a directory.

(
	is_link,
	absolute,
)

// is_link checks the entry itself. The file service reports errors on inaccessible entries.
is_link : (String) <- (#Foreign) -> Bool = @extern("i_tool_is_link")

// absolute returns the path of an existing file after resolving symbolic links.
absolute = (path : String) <- (_ : #Foreign) -> Option[String] { arrays.first(real(path)) }

real : (String) <- (#Foreign) -> Array[String] = @extern("i_tool_absolute")
