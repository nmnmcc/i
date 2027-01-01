// SPDX-License-Identifier: GPL-3.0-or-later

// The command line owns one toolchain. Each invocation of the compiler
// uses a fresh graph, name environment and type checker.

(
	compiler/analysis,
	(#Bindings) = compiler/bindings,
	compiler/checking,
	compiler/core/write,
	compiler/coverage,
	compiler/driver/diagnostics,
	(#Program) = compiler/driver/programs,
	(#Options) = compiler/driver/requests,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/packages,
	compiler/platform,
	(#Typing) = compiler/typing,
	(#Command) = std/system/commands,
)

translate = (o : #Options) <- (
	_       : #Bindings,
	_       : #Modules,
	_       : #Typing,
	console : #Console,
	_       : #Fail[#Fault],
) -> Int | #Program {
	test = o.mode == "test"
	all = test || o.mode == "types" || o.mode == "check"
	points = @if(o.coverage, #Some(coverage.create()), #None())
	(_, errors) = faults.run(() {
		faults.attempt(() {
			analysis.analyze(o.input, all, test, ((_, x, _)) {
				#Error(#Fault(rule = "7.1", message = "Cannot evaluate @" <> x.name <> ".", at = #Some(x.token.at)))
			}, points)
		}, () { () })
	})
	@if(arrays.is_empty(errors), {
		o.mode
		|> ("check") { 0 }
		 & ("types") {
			arrays.each(checking.types_of(), print)
			0
		 }
		 & ("core") {
			print(write.program())
			0
		 }
		 & ("emit") {
			console.write(emission.emit().source)
			0
		 }
		 & (_) { programs.prepare(o, emission.emit(points = points)) }
	}, {
		diagnostics.report(o.input, errors)
		1
	})
}

compile = (tc : #Toolchain, o : #Options) -> Int {
	layout = packages.open(o.input, paths.join(tc.root, "pkgs"))
	result = modules.run(layout, () {
		catch(() { translate(o) <- (bindings.create(), typing.create()) })
		|> (#Ok(outcome)) { outcome }
		 & (#Error(fault)) {
			diagnostics.report(o.input, arrays.of(fault))
			1
		 }
	})
	result
	|> (code : Int) { code }
	 & (program : #Program) { programs.execute(tc, program) }
}

dispatch = (tc : #Toolchain, request : requests.Request) -> Int {
	request
	|> (requests.#Help(status)) {
		print(requests.usage)
		status
	}
	 & (requests.#Version()) {
		print(tc.version)
		0
	 }
	 & (requests.#Editor()) { programs.invoke(commands.command(paths.join(tc.root, "bin/ilsp"), tc.version)) }
	 & (requests.#Packages(args)) {
		pm = commands.command(paths.join(tc.root, "bin/pm"))
		programs.invoke(#Command(..pm, arguments = args, variables = arrays.of(("I_TOOLCHAIN", tc.root))))
	 }
	 & (requests.#Format(_)) { fail_here("", "Cannot format source files.") }
	 & (o : #Options) { compile(tc, o) }
}

main = () <- (process : #Process, console : #Console) -> Int {
	args = process.arguments()
	result = catch(() {
		request = catch(() { requests.parse(args) })
			|> (#Ok(r)) { r }
			 & (#Error(message)) { fail_here("", message) }
		dispatch(toolchain.find(), request)
	})
	status = result
		|> (#Ok(code)) { code }
		 & (#Error(fault)) {
			console.write_error(diagnostics.describe(arrays.of(fault), (_) { (options.default_value(arrays.get(args, 1), ""), "") }))
			1
		 }
	platform.finish()
	status
}
