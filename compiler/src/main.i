// SPDX-License-Identifier: GPL-3.0-or-later

// The command line owns one toolchain. Each invocation of the compiler
// uses a fresh graph, name environment and type checker.

(
	compiler/analysis,
	(#Bindings) = compiler/bindings,
	compiler/checking,
	compiler/core/write,
	compiler/coverage,
	(#Cache) = compiler/driver/cache,
	compiler/driver/diagnostics,
	compiler/driver/format,
	(#Program) = compiler/driver/programs,
	(#Options) = compiler/driver/requests,
	compiler/driver/test_keys,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/driver/watch,
	compiler/emission,
	compiler/expansion,
	(#Fault, fail_here) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/packages,
	compiler/platform,
	(#Typing) = compiler/typing,
	(#Command) = std/system/commands,
)

translate = (tc : #Toolchain, o : #Options) <- (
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
			known = @if(o.mode == "check", cache.store(), #None())
			scopes.run(() { analysis.analyze(o.input, all, test, expansion.evaluator(tc, points), points, known) })
		}, () { () })
	})
	@if(arrays.is_empty(errors), {
		@if(test && o.results && { o.custom || options.is_some(modules.layout().project) }, test_keys.identify(o.release), ())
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

compile = (tc : #Toolchain, o : #Options) <- (entries : #Cache) -> Int {
	layout = packages.open(o.input, paths.join(tc.root, "pkgs"))
	options.each(entries.watch, (w) { watch.dependencies(w, layout) })
	result = modules.run(layout, () {
		catch(() { translate(tc, o) <- (bindings.create(), typing.create()) })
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

report = [N](input : String, body : () <- (..N, #Fail[#Fault]) -> Int) <- (console : #Console) -> Int {
	catch(body)
	|> (#Ok(code)) { code }
	 & (#Error(fault)) {
		console.write_error(diagnostics.describe(arrays.of(fault), (_) { (input, "") }))
		1
	 }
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
	 & (requests.#Format(args)) { format.run(args) }
	 & (o : #Options ? o.watch) {
		watch.run(o.input, (w) {
			report(o.input, () { compile(tc, o) <- (cache.create(tc, #True(), #Some(w))) })
		})
	 }
	 & (o : #Options) { compile(tc, o) <- (cache.create(tc, o.mode == "test")) }
}

main = () <- (process : #Process) -> Int {
	args = process.arguments()
	ensure(() {
		report(options.default_value(arrays.get(args, 1), ""), () {
			request = catch(() { requests.parse(args) })
				|> (#Ok(r)) { r }
				 & (#Error(message)) { fail_here("", message) }
			dispatch(toolchain.find(), request)
		})
	}, platform.finish)
}
