// SPDX-License-Identifier: GPL-3.0-or-later

// Each macro runs in a private process rooted at the invoking package.
// Keep the result and any recorded reads outside the package [7.1].

(
	(#Bindings) = compiler/bindings,
	(#Coverage) = compiler/coverage,
	compiler/driver/build,
	(#Toolchain) = compiler/driver/toolchain,
	(#Output) = compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(file) = compiler/packages,
	(#Command, #Commands) = std/system/commands,
)

(
	run,
)

hits = (text : String, points : #Coverage) <- (_ : #Fail[#Fault]) -> () {
	count = arrays.length(coverage.points(points))
	@if(count == 0, (), {
		tail = strings.skip(text, strings.length(text) - count - 4)
		@if(strings.length(tail) == count + 4 && strings.starts_with(tail, "\n// "), (), fail_here("", "Missing coverage data from expansion."))
		arrays.each(arrays.range(0, count), (i) { @if(strings.code_at(tail, i + 4) == 49, points.reached.put(i + 1, ()), ()) })
	})
}

evaluate = (m : #Module, dir : String, program : String, inputs : String) <- (
	files   : #Files,
	_       : #Modules,
	_       : #Commands,
	console : #Console,
	_       : #Fail[#Fault],
) -> String {
	value = paths.join(dir, "value.i")
	reads = paths.join(dir, "inputs")
	args = paths.join(dir, "arguments")
	@if(inputs == "", (), file(() { files.write(args, inputs) }))
	(folder, cached) = packages.package(modules.layout(), m.path)
		|> (#Some(pkg)) { (pkg.root, pkg.cached) }
		 & (#None()) { (paths.directory(m.file), #False()) }
	cmd = #Command(
		program   = program,
		arguments = @if(cached, arrays.of(value, reads, args, "cached"), arrays.of(value, reads, args)),
		directory = @if(folder == "", #None(), #Some(folder)),
		variables = arrays.of(("I_LEAKS", "0")),
	)
	ended = catch(() { commands.run(cmd) })
		|> (#Ok(result)) { result }
		 & (#Error(commands.#NotStarted(message = reason, ..))) { fail_here("", reason) }
	console.write(ended.output)
	@if(ended.status != 0 || not(files.exists(value)), fail_here("", strings.trim_end(ended.errors)), ())
	console.write_error(ended.errors)
	file(() { files.read(value) })
}

// run builds and executes an evaluator. Combine coverage hits before
// emitting another call or the main program.
run = (tc : #Toolchain, m : #Module, output : #Output, inputs : String, points : Option[#Coverage]) <- (
	_ : #Bindings,
	_ : #Modules,
	_ : #Files,
	_ : #Commands,
	_ : #Console,
	_ : #Process,
	_ : #Foreign,
	_ : #Fail[#Fault],
) -> String {
	dir = toolchain.work()
	ensure(() {
		job = build.prepare(output, dir, "development", expansion = #True())
		status = build.compile(tc, job)
		@if(status == 0, (), fail_here("", "Cannot build the compile-time call."))
		text = evaluate(m, dir, job.executable, inputs)
		options.each(points, (c) { hits(text, c) })
		text
	}, () { toolchain.remove(dir) })
}
