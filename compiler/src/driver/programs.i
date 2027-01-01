// SPDX-License-Identifier: GPL-3.0-or-later

// Prepare an executable while the module graph is available. Let go of
// that graph before starting Clang or a program that could run for days.

(
	(#Bindings) = compiler/bindings,
	(#Build) = compiler/driver/build,
	(#Cache) = compiler/driver/cache,
	compiler/driver/foreground,
	(#Options) = compiler/driver/requests,
	(#Toolchain) = compiler/driver/toolchain,
	(#Output) = compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Modules) = compiler/modules,
	(file) = compiler/packages,
	compiler/platform,
	(#Command, #Commands) = std/system/commands,
)

(
	#Program(..),
	prepare,
	execute,
	invoke,
)

// A #Program owns its private directory until it has run or been installed.
#Program = (dir = String, job = #Build, install = String, coverage = Bool, arguments = Array[String], directory = Option[String])

test_directory = (path : String) <- (files : #Files, _ : #Foreign, _ : #Fail[#Fault]) -> String {
	absolute = platform.absolute(path)
		|> (#Some(found)) { found }
		 & (#None()) { fail_here("", "Cannot open " <> path <> ".") }
	folder = paths.directory(absolute)
	find = (dir : String) -> String {
		@if(dir == "/" || dir == "", folder, @if(files.exists(paths.join(dir, "i.toml")), dir, find(paths.directory(dir))))
	}
	find(folder)
}

// prepare selects the output directory and the working directory of a test.
prepare = (o : #Options, code : #Output) <- (
	_     : #Bindings,
	_     : #Modules,
	files : #Files,
	_     : #Foreign,
	_     : #Process,
	_     : #Fail[#Fault],
) -> #Program {
	project = modules.layout().project
	test = o.mode == "test"
	run = o.mode == "run" || test
	publish = o.mode == "publish"
	name = project
		|> (#Some(pkg)) { pkg.name }
		 & (#None()) { @if(strings.ends_with(o.input, ".i"), paths.stem(o.input), paths.name(o.input)) }
	@if(name == "" || name == "." || name == ".." || strings.contains(name, "/"), fail_here("", "Invalid executable name."), ())
	out = project
		|> (_ ? run) { "" }
		 & (_ ? o.output != "") { o.output }
		 & (_ ? publish) { "publish" }
		 & (#Some(pkg)) { paths.join(pkg.root, "bin") }
		 & (#None()) { "out" }
	@if(run, (), file(() { files.create_directory(out) }))
	install = @if(run, "", paths.join(out, name))
	save = test && o.results && options.is_some(project) && not(o.custom)
	flags = @if(save, arrays.append(o.flags, arrays.of("--results=obj/test/results.json")), o.flags)
	args = arrays.append(flags, o.arguments)
	directory = @if(test, {
		root = project |> (#Some(pkg)) { pkg.root } & (#None()) { test_directory(o.input) }
		@if(o.coverage || save, file(() { files.create_directory(paths.join(root, "obj/test")) }), ())
		#Some(root)
	}, #None())
	mode = @if(publish, "published", @if(o.release, "optimized", "development"))
	dir = toolchain.work(out)
	catch(() { build.prepare(code, dir, mode) })
	|> (#Ok(job)) { #Program(dir = dir, job = job, install = install, coverage = o.coverage, arguments = args, directory = directory) }
	 & (#Error(fault)) {
		toolchain.remove(dir)
		raise(fault)
	 }
}

// invoke inherits the terminal and propagates the child's exit status.
invoke = (cmd : #Command) <- (_ : #Commands, _ : #Fail[#Fault]) -> Int {
	catch(() { commands.status(cmd) })
	|> (#Ok(status)) { status }
	 & (#Error(commands.#NotStarted(program = name, message = reason))) { fail_here("", "Cannot start " <> name <> ": " <> reason) }
}

run = (tc : #Toolchain, p : #Program) <- (entries : #Cache, files : #Files, _ : #Commands, _ : #Console, _ : #Fail[#Fault]) -> Int {
	binary = @if(p.install == "", cache.program(p.job, p.coverage), "")
	status = cache.compile(tc, p.job, binary)
	@if(status != 0, status, @if(p.install != "", {
		file(() { files.rename(p.job.executable, p.install) })
		print(p.install)
		0
	}, {
		file(() {
			files.delete(p.job.source)
			@if(arrays.is_empty(p.job.link.companions), (), files.delete(p.job.header))
		})
		cmd = #Command(..commands.command(p.job.executable), arguments = p.arguments, directory = p.directory)
		entries.watch
		|> (#None()) { foreground.run(cmd) }
		 & (#Some(w)) {
			w.ready()
			invoke(cmd)
		 }
	}))
}

// execute cleans up temporary files on both success and failure.
execute = (tc : #Toolchain, p : #Program) <- (_ : #Files, _ : #Commands, _ : #Console, _ : #Fail[#Fault]) -> Int {
	ensure(() { run(tc, p) }, () { toolchain.remove(p.dir) })
}
