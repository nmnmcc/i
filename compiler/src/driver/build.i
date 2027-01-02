// SPDX-License-Identifier: GPL-3.0-or-later

// Build in a private directory. Clang sees the same C prototypes in the
// generated program and in every companion. The linker extracts just the
// objects reached from this program.

(
	(#Bindings) = compiler/bindings,
	(#Link) = compiler/driver/libraries,
	(#Toolchain) = compiler/driver/toolchain,
	(#Output) = compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Modules) = compiler/modules,
	(file) = compiler/packages,
	(#Command, #Commands) = std/system/commands,
)

(
	Mode,
	#Build(..),
	prepare,
	arguments,
	compile,
)

// Mode determines optimization and removal of local symbols.
Mode = "development" | "optimized" | "published"

// A #Build describes one translation unit, its link inputs and its output.
#Build = (
	mode       = Mode,
	link       = #Link,
	expansion  = Bool,
	source     = String,
	header     = String,
	executable = String,
)

// prepare writes the source and any companion prototypes.
prepare = (output : #Output, dir : String, mode : Mode, expansion : Bool = #False()) <- (
	_     : #Bindings,
	_     : #Modules,
	files : #Files,
	_     : #Fail[#Fault],
) -> #Build {
	link = libraries.inputs(output)
	source = paths.join(dir, "program.c")
	header = paths.join(dir, "declarations.h")
	file(() {
		files.write(source, output.source)
		@if(arrays.is_empty(link.companions), (), files.write(header, link.header))
	})
	#Build(
		mode       = mode,
		link       = link,
		expansion  = expansion,
		source     = source,
		header     = header,
		executable = paths.join(dir, "program"),
	)
}

linker = (tc : #Toolchain, job : #Build, add : (String) -> ()) -> () {
	publish = job.mode == "published"
	@if(tc.system == "darwin", {
		add("-Wl,-dead_strip,-dead_strip_dylibs,-adhoc_codesign")
		@if(publish, add("-Wl,-S,-x"), ())
	}, {
		link = job.link
		resolver = tc.system == "glibc" && { link.resolver || not(arrays.is_empty(link.companions)) }
		@if(tc.static && arrays.is_empty(link.libraries) && not(resolver), {
			add("-static")
			@if(tc.libdir == "", (), add("-L" <> tc.libdir))
		}, ())
		add("-Wl,--as-needed,--gc-sections,--exclude-libs,ALL")
		@if(publish, add("-Wl,-s"), ())
		add("-ldl")
		add("-pthread")
	})
	add("-lm")
}

// arguments builds the argument vector without a shell. A relative path
// that begins with a dash must remain a file name.
arguments = (tc : #Toolchain, job : #Build, flags : Array[String]) -> Array[String] {
	release = job.mode != "development"
	coroutines.collect((add : (String) -> ()) {
		add("-std=gnu11")
		add("-ffp-contract=off")
		add("-D_GNU_SOURCE")
		add("-D_DARWIN_C_SOURCE")
		add(@if(release, "-DNDEBUG", "-UNDEBUG"))
		add("-Wall")
		add("-Werror")
		add("-Wno-unused-label")
		add("-I")
		add(paths.join(tc.root, "runtime"))
		// A short function that calls itself can take a tenth longer if it does not begin at a multiple of 32. Go does the same.
		@if(release, arrays.each(arrays.of("-O2", "-falign-functions=32"), add), ())
		@if(arrays.is_empty(job.link.companions), (), {
			add("-I")
			add(paths.join(tc.root, "bin/openssl/include"))
			add("-I")
			add(paths.join(tc.root, "bin/toml/src"))
			add("-include")
			add(job.header)
			arrays.each(job.link.companions, (path) { add(@if(paths.is_absolute(path), path, "./" <> path)) })
		})
		add(job.source)
		@if(job.expansion, add(paths.join(tc.root, "bin/libexpand.a")), ())
		arrays.each(toolchain.archives, (archive) { add(paths.join(tc.root, "bin", archive)) })
		linker(tc, job, add)
		arrays.each(flags, add)
		add("-o")
		add(job.executable)
	})
}

// compile returns the driver's exit status. Capture the output of a macro
// build to include the reason for a failure in the invocation's diagnostic.
compile = (tc : #Toolchain, job : #Build) <- (_ : #Commands, console : #Console, _ : #Fail[#Fault]) -> Int {
	flags = libraries.flags(job.link.libraries)
	cmd = #Command(..commands.command(tc.cc), arguments = arguments(tc, job, flags))
	result = catch(() {
		@if(job.expansion, commands.run(cmd), {
			commands.#Finished(status = commands.status(cmd), output = "", errors = "")
		})
	})
	result
	|> (#Error(commands.#NotStarted(program = name, message = reason))) { fail_here("", "Cannot start " <> name <> ": " <> reason) }
	 & (#Ok(finished)) {
		@if(job.expansion && finished.status != 0, fail_here("", strings.trim_end(finished.errors)), ())
		console.write_error(finished.errors)
		finished.status
	 }
}
