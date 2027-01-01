// SPDX-License-Identifier: GPL-3.0-or-later

// Resolve C libraries declared by reachable @extern bindings [6.1].
// Interpret pkg-config's quoting without passing an argument to a shell.

(
	(#Bindings) = compiler/bindings,
	(#Output) = compiler/emission,
	(#Fault, fail_here) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/tables,
	(#Commands) = std/system/commands,
)

(
	#Link(..),
	inputs,
	split,
	flags,
)

// A #Link includes a module's declared libraries only if it contributes
// an external function. The header has just the prototypes of companions.
#Link = (libraries = Array[String], companions = Array[String], header = String, resolver = Bool)

network : (String) -> Bool =
	  (_ : "i_p_http_client" | "i_p_http_request" | "i_p_http_dial" | "i_p_http_wrap" | "i_p_http_serve" | "i_p_http_wait") { #True() }
	& (_) { #False() }

// inputs gathers the C companions and declarations in order of first use.
inputs = (output : #Output) <- (defs : #Bindings, _ : #Modules, files : #Files) -> #Link {
	ids = arrays.distinct(arrays.map(output.externals, (e) { e.0 }))
	libraries = arrays.distinct(arrays.flat_map(ids, (id) { defs.units.get(id).libraries }))
	found = tables.table[Int, ()]()
	companions = arrays.choose(ids, (id) {
		file = modules.module(id).file
		target = paths.with_extension(file, ".c")
		@if(strings.ends_with(file, ".i") && files.exists(target), {
			found.put(id, ())
			#Some(target)
		}, #None())
	})
	lines = arrays.choose(output.externals, ((file, _, prototype)) { @if(found.has(file), #Some(prototype), #None()) })
	header = "#include \"native.h\"\n" <> strings.concat(lines)
	resolver = arrays.exists(output.externals, (e) { network(e.1) })
	#Link(libraries = libraries, companions = arrays.distinct(companions), header = header, resolver = resolver)
}

// split accepts quoted paths, spaces escaped with a backslash and multiple lines.
split = (value : String) <- (_ : #Fail[#Fault]) -> Array[String] {
	end = strings.length(value)
	coroutines.collect((emit : (String) -> ()) {
		next = (i : Int, quote : Int, before : List[Int]) -> () {
			c = @if(i == end, -1, strings.code_at(value, i))
			c
			|> (_ ? c == -1 || c == 10 || { quote == 0 && { c == 32 || c == 9 || c == 13 } }) {
				@if(quote != 0, fail_here("", "Unclosed quote in the output of pkg-config."), ())
				@if(lists.is_empty(before), (), emit(strings.from_codes(lists.to_array(lists.reverse(before)))))
				@if(i == end, (), next(i + 1, 0, #Nil()))
			}
			 & (_ ? c == quote) { next(i + 1, 0, before) }
			 & (_ : 34 | 39 ? quote == 0) { next(i + 1, c, before) }
			 & (92 ? quote != 39 && i + 1 < end) { next(i + 2, quote, #Cons(strings.code_at(value, i + 1), before)) }
			 & (_) { next(i + 1, quote, #Cons(c, before)) }
		}
		next(0, 0, #Nil())
	})
}

// flags queries pkg-config with one argument per library.
flags = (names : Array[String]) <- (_ : #Commands, console : #Console, _ : #Fail[#Fault]) -> Array[String] {
	@if(arrays.is_empty(names), arrays.of(), {
		program = commands.command("pkg-config", "--cflags", "--libs")
		args = commands.#Command(..program, arguments = arrays.append(program.arguments, names))
		catch(() { commands.run(args) })
		|> (#Ok(result)) {
			console.write_error(result.errors)
			@if(result.status == 0, split(result.output), fail_here("", "Cannot locate the C libraries with pkg-config."))
		}
		 & (#Error(_)) { fail_here("", "Cannot locate the C libraries with pkg-config.") }
	})
}
