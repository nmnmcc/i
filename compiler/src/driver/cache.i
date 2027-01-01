// SPDX-License-Identifier: GPL-3.0-or-later

// Executables and expansion results have separate keys. A build never
// depends on the availability of cache space or on a previous invocation.

(
	(#Build) = compiler/driver/build,
	compiler/driver/identity,
	compiler/driver/storage,
	(#Toolchain) = compiler/driver/toolchain,
	(#Watch) = compiler/driver/watch,
	(#Fault) = compiler/faults,
	(#Store) = compiler/interfaces,
	(#Table, cell, table) = compiler/tables,
	(#Commands) = std/system/commands,
)

(
	#Cache(..),
	create,
	fingerprint,
	program,
	expansion,
	reuse,
	store,
	compile,
	record,
)

// A #Cache belongs to one compilation. Test results also depend on
// the files that each module read during expansion.
#Cache = (
	toolchain = #Toolchain,
	folder    = #State[Option[String]],
	identity  = #State[Option[String]],
	trimmed   = #State[Bool],
	testing   = Bool,
	watch     = Option[#Watch],
	reads     = #Table[Int, List[String]],
)

// create defers file access until a command first needs a key.
create = (tc : #Toolchain, testing : Bool = #False(), watch : Option[#Watch] = #None()) -> #Cache {
	#Cache(toolchain = tc, folder = cell(#None()), identity = cell(#None()), trimmed = cell(#False()), testing = testing, watch = watch, reads = table())
}

once = [N](slot : #State[Option[String]], read : () <- (..N) -> String) -> String {
	slot.get()
	|> (#Some(value)) { value }
	 & (#None()) {
		value = read()
		slot.put(#Some(value))
		value
	 }
}

// fingerprint reads the toolchain identity only once.
fingerprint = () <- (cache : #Cache, _ : #Process, _ : #Foreign) -> String {
	once(cache.identity, () { identity.fingerprint(cache.toolchain) })
}

// program excludes coverage and separate C inputs. The latter may
// depend on headers or libraries outside the compiler's view.
program = (job : #Build, coverage : Bool) <- (cache : #Cache, _ : #Process, _ : #Foreign) -> String {
	skip = coverage || not(arrays.is_empty(job.link.companions)) || not(arrays.is_empty(job.link.libraries))
	dir = @if(skip, "", once(cache.folder, () { identity.folder(cache.toolchain) }))
	@if(dir == "", "", {
		key = fingerprint()
		source = storage.contents(job.source)
		mode = @if(job.mode == "development", "debug", "release")
		@if(key == "" || source == "", "", paths.join(dir, "programs", storage.digest(arrays.of(key, mode, source))))
	})
}

// expansion distinguishes different closed syntax arguments to one binary.
expansion = (binary : String, inputs : String) -> String {
	@if(binary == "", "", {
		name = paths.name(binary)
		key = storage.digest(@if(inputs == "", arrays.of(name), arrays.of(name, inputs)))
		paths.join(paths.directory(paths.directory(binary)), "expansions", key)
	})
}

// reuse publishes a file or retrieves a complete entry. An empty path
// means that this build cannot use the cache.
reuse = (from : String, to : String) <- (_ : #Foreign) -> Bool {
	from != "" && to != "" && storage.link(from, to)
}

Entry = (path = String, size = Int, time = Int)

trim = (dir : String) <- (files : #Files, _ : #Foreign) -> () {
	names = catch(() { files.list(dir) }) |> (#Ok(found)) { found } & (#Error(_)) { arrays.of() }
	entries = arrays.choose(names, (name) {
		@if(strings.length(name) != 32 || not(regex.is_match(name, "^[0-9A-F]{32}\\z")), #None(), {
			path = paths.join(dir, name)
			options.map(storage.entry(path), ((size, time)) { (path = path, size = size, time = time) })
		})
	})
	total = arrays.fold(entries, 0, (bytes, entry) { bytes + entry.size })
	budget = 256 * 1024 * 1024
	@if(total <= budget, (), {
		sorted = arrays.sort_by(entries, (entry) { entry.time })
		remove = (left : List[Entry], size : Int) -> () {
			left
			|> (#Cons(entry, rest) ? size > budget * 3 / 4) {
				after = catch(() { files.delete(entry.path) }) |> (#Ok(_)) { size - entry.size } & (#Error(_)) { size }
				remove(rest, after)
			}
			 & (_) { () }
		}
		remove(lists.from_array(sorted), total)
	})
}

// One compilation can write hundreds of facts. Look for old ones only once.
write = (path : String, text : String) <- (cache : #Cache, files : #Files, _ : #Process, _ : #Foreign) -> () {
	_ = catch(() {
		work = toolchain.work()
		ensure(() {
			file = paths.join(work, "fact")
			files.write(file, text)
			@if(not(reuse(file, path)) || cache.trimmed.get(), (), {
				cache.trimmed.put(#True())
				trim(paths.directory(path))
			})
		}, () { toolchain.remove(work) })
	})
	()
}

// store keeps what is known about sources: the results of compile-time calls and the types of checked modules. The
// toolchain is a part of every name.
store = () <- (cache : #Cache, files : #Files, process : #Process, native : #Foreign) -> Option[#Store] {
	folder = once(cache.folder, () { identity.folder(cache.toolchain) })
	version = @if(folder == "", "", fingerprint())
	@if(version == "", #None(), {
		dir = paths.join(folder, "facts")
		place = (name : String) { paths.join(dir, storage.digest(arrays.of(version, name))) }
		#Some(#Store(
			find = (name) { results.to_option(catch(() { files.read(place(name)) })) },
			// Without space for a new fact, the next compilation finds it again.
			keep = (name, text) { write(place(name), text) <- (cache, files, process, native) },
		))
	})
}

// compile builds on a miss and publishes only after a successful link.
compile = (tc : #Toolchain, job : #Build, binary : String) <- (
	_ : #Files,
	_ : #Foreign,
	_ : #Commands,
	_ : #Console,
	_ : #Fail[#Fault],
) -> Int {
	hit = binary != "" && storage.stamp(binary, #True()) != "" && reuse(binary, job.executable)
	@if(hit, 0, {
		status = build.compile(tc, job)
		@if(status == 0 && reuse(job.executable, binary), trim(paths.directory(binary)), ())
		status
	})
}

// record includes failed file queries, metadata and the contents of
// regular files. The result itself is an input to the module's tests.
record = (id : Int, dir : String, names : Array[String], value : String) <- (cache : #Cache, _ : #Foreign) -> () {
	@if(cache.testing, {
		inputs = arrays.flat_map(names, (name) {
			path = paths.join(dir, name)
			options.each(cache.watch, (w) { w.input(path) })
			arrays.of(name, storage.stamp(path, #False()), storage.contents(path))
		})
		key = storage.digest(arrays.append(arrays.of(value), inputs))
		before = options.default_value(cache.reads.find(id), #Nil())
		cache.reads.put(id, #Cons(key, before))
	}, ())
}
