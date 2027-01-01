// SPDX-License-Identifier: GPL-3.0-or-later

// Each macro runs in a private process rooted at the invoking package.
// Keep the result and any recorded reads outside the package [7.1].

(
	(#Bindings) = compiler/bindings,
	(#Coverage) = compiler/coverage,
	(#Build) = compiler/driver/build,
	compiler/driver/cache,
	(#Toolchain) = compiler/driver/toolchain,
	(#Output) = compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(file) = compiler/packages,
	compiler/tables,
	(#Command, #Commands) = std/system/commands,
)

(
	#Program,
	prepare,
	run,
)

// A #Program holds the executable for one argument layout. The first
// result can be in the disk cache before this build needs an executable.
#Program = (job = #Build, binary = String, ready = #State[Bool])

// prepare writes the source once. The scope owns the build directory.
prepare = (output : #Output, coverage : Bool) <- (_ : #Scope, _ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Program {
	dir = scopes.acquire(() { toolchain.work() }, toolchain.remove)
	job = build.prepare(output, dir, "development", expansion = #True())
	#Program(job = job, binary = cache.program(job, coverage), ready = tables.cell(#False()))
}

hits = (text : String, points : #Coverage) <- (_ : #Fail[#Fault]) -> () {
	count = arrays.length(coverage.points(points))
	@if(count == 0, (), {
		tail = strings.skip(text, strings.length(text) - count - 4)
		@if(strings.length(tail) == count + 4 && strings.starts_with(tail, "\n// "), (), fail_here("", "Missing coverage data from expansion."))
		arrays.each(arrays.range(0, count), (i) { @if(strings.code_at(tail, i + 4) == 49, points.reached.put(i + 1, ()), ()) })
	})
}

evaluate = (m : #Module, p : #Program, dir : String, inputs : String, tc : #Toolchain, name : String) <- (
	files   : #Files,
	_       : #Modules,
	_       : #Commands,
	console : #Console,
	_       : #Fail[#Fault],
) -> String {
	value = paths.join(dir, "value.i")
	reads = paths.join(dir, "inputs")
	args = paths.join(dir, "arguments")
	(folder, cached) = packages.package(modules.layout(), m.path)
		|> (#Some(pkg)) { (pkg.root, pkg.cached) }
		 & (#None()) { (paths.directory(m.file), #False()) }
	key = cache.expansion(p.binary, inputs)
	hit = cache.reuse(key, value)
	ended = @if(hit, commands.#Finished(status = 0, output = "", errors = ""), {
		@if(inputs == "", (), file(() { files.write(args, inputs) }))
		@if(p.ready.get(), (), {
			status = cache.compile(tc, p.job, p.binary)
			@if(status == 0, p.ready.put(#True()), fail_here("", "Cannot build the compile-time call."))
		})
		cmd = #Command(
			program   = p.job.executable,
			arguments = @if(cached, arrays.of(value, reads, args, "cached"), arrays.of(value, reads, args)),
			directory = @if(folder == "", #None(), #Some(folder)),
			variables = arrays.of(("I_LEAKS", "0")),
		)
		catch(() {
			@if(tc.expansion_seconds == 0, commands.run(cmd), {
				tasks.timeout(time.seconds(tc.expansion_seconds), () { commands.run(cmd) })
				|> (#Some(outcome)) { outcome }
				 & (#None()) { commands.#Finished(status = 1, output = "", errors = "The compile-time call exceeded " <> show(tc.expansion_seconds) <> " seconds.") }
			})
		})
		|> (#Ok(result)) { result }
		 & (#Error(commands.#NotStarted(message = reason, ..))) { fail_here("", reason) }
	})
	console.write(ended.output)
	ok = ended.status == 0 && files.exists(value)
	text = @if(ok, file(() { files.read(value) }), "")
	read = files.exists(reads)
	names = @if(read, {
		log = file(() { files.read(reads) })
		arrays.filter(strings.split(log, "\u{0}"), (name) { name != "" })
	}, arrays.of())
	cache.record(m.id, folder, names, text)
	@if(ok, (), fail_here("", strings.trim_end(ended.errors)))
	console.write_error(ended.errors)
	@if(hit || read, (), {
		_ = cache.reuse(value, key)
		()
	})
	// The name covers the sources of the program only. A call that reads files or links other code always runs again.
	@if(name == "" || key == "" || read, (), options.each(cache.store(), (store) { store.keep(name, text) }))
	text
}

// run uses a fresh result directory and a fresh process for each miss.
// A previous invocation cannot leave arguments, file reads or a result.
// The store can keep the result under 'name'.
run = (tc : #Toolchain, m : #Module, p : #Program, inputs : String, points : Option[#Coverage], name : String) <- (_ : #Modules, _ : #Fail[#Fault]) -> String {
	dir = toolchain.work()
	ensure(() {
		text = evaluate(m, p, dir, inputs, tc, name)
		options.each(points, (c) { hits(text, c) })
		text
	}, () { toolchain.remove(dir) })
}
