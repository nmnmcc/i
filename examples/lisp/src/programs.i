// SPDX-License-Identifier: GPL-3.0-or-later

// The Scheme programs that the interpreter runs: the files of the directory 'programs'. '@' reads them while this
// module is compiled, so the interpreter needs none of them when it runs.

(
	#Program(..),
	sources,
)

// A #Program is a Scheme program: the name of its file, and its text.
#Program = (name = String, source = String)

// sources are the programs, in the order of their names.
sources = @read("programs")

read = (directory : String) <- (files : #Files) -> Array[#Program] {
	arrays.map(files.list(directory), (name) {
		#Program(name = name, source = files.read(paths.join(directory, name)))
	})
}
