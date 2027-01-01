// SPDX-License-Identifier: GPL-3.0-or-later

// Keep each input a separate argument, including a path that looks like
// an option. Static glibc cannot use every host's name service modules.

(
	(#Build, arguments) = compiler/driver/build,
	(#Link, split) = compiler/driver/libraries,
	(#Toolchain) = compiler/driver/toolchain,
)

(
	quoted_arguments,
	static_libraries,
	companion_arguments,
)

quoted_arguments = () {
	testing.equal(
		split(" -Ia\\ b\t-L'c d' \"e f\" -DKEY=\\\"value\\\"\n-lone\r\n-ltwo "),
		arrays.of("-Ia b", "-Lc d", "e f", "-DKEY=\"value\"", "-lone", "-ltwo"),
	)
	testing.equal(split("'a\\b' '' \"\""), arrays.of("a\\b"))
	testing.equal(catch(() { split("-L'foo") }) |> (#Error(f)) { f.message } & (_) { "" }, "Unclosed quote in the output of pkg-config.")
}

host = #Toolchain(root = "/i", binary = "/i/bin/i", system = "glibc", version = "1", cc = "cc", static = #True(), libdir = "/static", expansion_seconds = 0)
empty = #Link(libraries = arrays.of(), companions = arrays.of(), header = "", resolver = #False())
job = #Build(mode = "development", link = empty, expansion = #False(), source = "a.c", header = "a.h", executable = "a")

static_libraries = () {
	args = arguments(host, job, arrays.of())
	testing.equal(arrays.contains(args, "-static"), #True())
	testing.equal(arrays.contains(args, "-L/static"), #True())
	testing.equal(arrays.contains(args, "-O2"), #False())
	testing.equal(arrays.contains(args, "/i/bin/libexpand.a"), #False())
	system = (tc : #Toolchain, link : #Link) {
		arrays.contains(arguments(tc, #Build(..job, link = link), arrays.of()), "-static")
	}
	musl = #Toolchain(..host, system = "musl")
	resolver = #Link(..empty, resolver = #True())
	testing.equal(system(host, resolver), #False())
	testing.equal(system(host, #Link(..empty, companions = arrays.of("x.c"))), #False())
	testing.equal(system(musl, resolver), #True())
	testing.equal(system(musl, #Link(..empty, libraries = arrays.of("pq"))), #False())
	testing.equal(system(#Toolchain(..host, static = #False()), empty), #False())
}

companion_arguments = () {
	link = #Link(..empty, companions = arrays.of("-name.c", "/my file.c"))
	published = #Build(..job, mode = "published", link = link, expansion = #True())
	args = arguments(#Toolchain(..host, system = "darwin"), published, arrays.of("-I/a b", "-lpq"))
	arrays.each(arrays.of("./-name.c", "/my file.c", "-include", "a.h", "/i/bin/libexpand.a", "-O2", "-Wl,-S,-x"), (arg) {
		testing.equal(arrays.contains(args, arg), #True())
	})
	testing.equal(arrays.contains(args, "-static"), #False())
	testing.equal(arrays.skip(args, arrays.length(args) - 4), arrays.of("-I/a b", "-lpq", "-o", "a"))
}
