// SPDX-License-Identifier: GPL-3.0-or-later

// The Scheme programs that the interpreter runs: the files of the directory 'programs', each with its name. '@' reads them
// while this module is compiled, so the interpreter needs none of them when it runs.

(
	(#Files) = std/system/files,
	std/system/paths,
)

(
	all,
)

read = (directory : String) <- (files : #Files) -> Array[(String, String)] {
	arrays.map(files.list(directory), (name : String) { (name, files.read(paths.join(directory, name))) })
}

all = @read("programs")
