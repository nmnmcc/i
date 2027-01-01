// SPDX-License-Identifier: GPL-3.0-or-later

// A compiler installation moves as a unit. Resolve the running binary
// before looking for the standard library, the headers or the archives.

(
	(#Fault, fail_here) = compiler/faults,
	compiler/platform,
)

(
	#Toolchain(..),
	find,
	archives,
	work,
	remove,
)

// A #Toolchain carries the build settings of the native host.
#Toolchain = (
	root              = String,
	binary            = String,
	system            = "darwin" | "glibc" | "musl",
	version           = String,
	cc                = String,
	static            = Bool,
	libdir            = String,
	expansion_seconds = Int,
)

// archives lists the runtime libraries in link order.
archives = arrays.of("libi.a", "libpcre2-16.a", "libmpdec.a", "libnghttp2.a", "libssl.a", "libcrypto.a")

// find uses CC when set, then the compiler chosen when building the toolchain.
find = () <- (process : #Process, files : #Files, _ : #Foreign, _ : #Fail[#Fault]) -> #Toolchain {
	binary = platform.executable()
		|> (#Some(path)) { path }
		 & (#None()) { fail_here("", "Cannot locate the compiler.") }
	root = paths.directory(paths.directory(binary))
	(system, version, configured, static, libdir) = platform.settings()
	requested = options.default_value(process.variable("CC"), "")
	cc = requested
		|> ("" ? configured != "") { configured }
		 & (_ : "" | "clang" ? configured == "" && system == "darwin" && files.exists("/usr/bin/clang")) { "/usr/bin/clang" }
		 & ("") { "clang" }
		 & (other) { other }
	#Toolchain(root = root, binary = binary, system = system, version = version, cc = cc, static = static, libdir = libdir, expansion_seconds = 0)
}

// work creates a directory on the same file system as the destination.
// A run or a macro has no destination and uses the temporary directory.
work = (destination : String = "") <- (process : #Process, _ : #Foreign, _ : #Fail[#Fault]) -> String {
	tmp = process.variable("TMPDIR") |> (#Some(value) ? value != "") { value } & (_) { "/tmp" }
	dir = @if(destination == "", tmp, destination)
	platform.temporary(dir)
	|> (#Some(path)) { options.default_value(platform.absolute(path), path) }
	 & (#None()) { fail_here("", "Cannot create a build directory in " <> dir <> ".") }
}

// remove discards a private build directory, including a partially written executable.
remove = (dir : String) <- (files : #Files) -> () {
	_ = catch(() { files.delete_all(dir) })
	()
}
