// SPDX-License-Identifier: GPL-3.0-or-later

// Check or format each source independently. A failure in one file
// must leave it untouched and still allow the next file to be checked.

(
	compiler/driver/diagnostics,
	compiler/driver/toolchain,
	(#Fault, fail_here) = compiler/faults,
	compiler/formatting,
	(file) = compiler/packages,
	compiler/platform,
	compiler/source,
)

(
	run,
)

input = (path : String) <- (files : #Files, _ : #Foreign, _ : #Fail[#Fault]) -> Bytes {
	@if(path == "-", {
		platform.input()
		|> (#Some(data)) { data }
		 & (#None()) { fail_here("", "Cannot read standard input.") }
	}, {
		@if(files.exists(path), file(() { files.read_bytes(path) }), fail_here("", "Cannot find '" <> path <> "'."))
	})
}

replace = (path : String, text : String) <- (files : #Files, _ : #Process, _ : #Foreign, _ : #Fail[#Fault]) -> () {
	parent = paths.directory(path)
	dir = toolchain.work(@if(parent == "", ".", parent))
	ensure(() {
		copy = paths.join(dir, "formatted")
		file(() { files.write(copy, text) })
		@if(platform.permissions(path, copy), file(() { files.rename(copy, path) }), fail_here("", "Cannot replace '" <> path <> "'."))
	}, () { toolchain.remove(dir) })
}

one = (path : String, check : Bool) <- (console : #Console, _ : #Fail[#Fault]) -> Int {
	text = source.decode(0, input(path))
	result = formatting.format(text)
	@if(path == "-", {
		@if(check, @if(result == text, 0, 1), {
			console.write(result)
			0
		})
	}, @if(result == text, 0, {
		@if(check, (), replace(path, result))
		print(path)
		@if(check, 1, 0)
	}))
}

report = [N](path : String, work : () <- (..N, #Fail[#Fault]) -> Int) <- (console : #Console) -> Int {
	catch(work)
	|> (#Ok(code)) { code }
	 & (#Error(fault)) {
		name = @if(path == "-", "<stdin>", path)
		console.write_error(diagnostics.describe(arrays.of(fault), (_) { (name, "") }))
		2
	 }
}

paths_in = (inputs : Array[String], check : Bool) -> Int {
	arrays.fold(inputs, 0, (state, path) {
		status = report(path, () {
			files = @if(packages.is_directory(path), packages.sources(path, #True()), arrays.of(path))
			arrays.fold(files, 0, (before, item) {
				math.max(before, report(item, () { one(item, check) }))
			})
		})
		math.max(state, status)
	})
}

// run returns 1 for a difference in check mode and 2 for a file error.
run = (args : Array[String]) <- (_ : #Console, _ : #Fail[#Fault]) -> Int {
	parse = (i : Int, check : Bool, inputs : List[String]) -> Int {
		arrays.get(args, i)
		|> (#None()) {
			names = inputs |> (#Nil()) { arrays.of(".") } & (_) { lists.to_array(lists.reverse(inputs)) }
			paths_in(names, check)
		}
		 & (#Some("--check")) { parse(i + 1, #True(), inputs) }
		 & (#Some(_ : "--help" | "-h")) {
			print("Usage: i fmt [--check] [file | directory | -]...")
			0
		 }
		 & (#Some(arg) ? arg != "-" && strings.starts_with(arg, "-")) { fail_here("", "Unknown option '" <> arg <> "'.") }
		 & (#Some(arg)) { parse(i + 1, check, #Cons(arg, inputs)) }
	}
	parse(0, #False(), #Nil())
}
