// SPDX-License-Identifier: GPL-3.0-or-later

// Observe the inputs of one build, even when the build fails. A change
// ends the scope of the current test before the next build starts.

(
	compiler/driver/storage,
	(#Layout) = compiler/packages,
	compiler/platform,
	(#Table, table) = compiler/tables,
	pm/commands/locking,
)

(
	#Watch(..),
	dependencies,
	run,
)

// A #Watch records files as the compiler discovers them. Call 'ready'
// just before starting the test process or after a failed compilation.
#Watch = (
	input   = (String) <- (#Foreign) -> (),
	package = (String) <- (#Files, #Foreign) -> (),
	ready   = () -> (),
)

// dependencies adds local packages. The project was registered before
// looking up its dependencies, so an invalid manifest can be repaired.
dependencies = (w : #Watch, layout : #Layout) <- (_ : #Files, _ : #Foreign) -> () {
	arrays.each(maps.values(layout.packages), (p) {
		@if(p.cached || p.name == "std", (), w.package(p.root))
	})
}

Stamps = #Table[String, String]

record = (seen : Stamps, path : String) <- (_ : #Foreign) -> () {
	@if(seen.has(path), (), seen.put(path, storage.stamp(path, #False())))
}

sources = (seen : Stamps, dir : String) <- (files : #Files, _ : #Foreign) -> () {
	names = catch(() { files.list(dir) }) |> (#Ok(found)) { found } & (#Error(_)) { arrays.of() }
	arrays.each(names, (name) {
		path = paths.join(dir, name)
		@if(strings.starts_with(name, "."), (), {
			directory = not(platform.is_link(path)) && packages.is_directory(path)
			@if(directory, sources(seen, path), {
				source = strings.ends_with(name, ".i") || strings.ends_with(name, ".c") || strings.ends_with(name, ".h")
				@if(source, record(seen, path), ())
			})
		})
	})
}

project = (seen : Stamps, root : String) <- (_ : #Files, _ : #Foreign) -> () {
	record(seen, paths.join(root, "i.toml"))
	record(seen, paths.join(root, "i.lock"))
	sources(seen, paths.join(root, "src"))
}

// Compare file identities as well as times. An editor can replace a file
// with one of the same size and modification time.
changed = (before : Stamps, roots : Array[String], reads : Array[String]) <- (_ : #Files, _ : #Foreign) -> Array[String] {
	after = table[String, String]()
	arrays.each(roots, (root) { project(after, root) })
	arrays.each(reads, (path) { record(after, path) })
	old = arrays.filter(maps.keys(before.read()), (path) { before.find(path) != after.find(path) })
	added = arrays.filter(maps.keys(after.read()), (path) { not(before.has(path)) })
	arrays.sort(arrays.append(old, added))
}

wait = (before : Stamps, roots : Array[String], reads : Array[String]) <- (
	clock : #Clock,
	_     : #Files,
	_     : #Foreign,
	out   : #Console,
) -> () {
	poll = () -> () {
		clock.sleep(100)
		names = @if(arrays.is_empty(changed(before, roots, reads)), arrays.of(), {
			clock.sleep(50)
			changed(before, roots, reads)
		})
		@if(arrays.is_empty(names), poll(), out.write_error("\nChanged: " <> strings.join(names, ", ") <> "\n"))
	}
	poll()
}

relative = (path : String, cwd : String) -> String {
	@if(strings.starts_with(path, "./"), relative(strings.skip(path, 2), cwd), {
		@if(cwd != "" && strings.starts_with(path, cwd <> "/"), strings.skip(path, strings.length(cwd) + 1), path)
	})
}

// run gives each iteration a private set of inputs. Closing the queue
// transfers them to the observer while the tests can still be running.
run = [N](input : String, test : (#Watch) <- (..N) -> Int) <- (
	_   : #Clock,
	_   : #Files,
	_   : #Foreign,
	out : #Console,
) -> Never {
	build = core.bound(test)
	cwd = options.default_value(platform.absolute("."), "")
	loop = () -> Never {
		scopes.run(() {
			roots = table[String, ()]()
			reads = table[String, ()]()
			before = table[String, String]()
			ready = queues.bounded[()](1)
			w = #Watch(
				input = (path) {
					name = relative(path, cwd)
					reads.put(name, ())
					record(before, name)
				},
				package = (dir) {
					root = @if(dir == "." || dir == cwd, "", relative(dir, cwd))
					@if(roots.has(root), (), {
						roots.put(root, ())
						project(before, root)
					})
				},
				ready = ready.close,
			)
			@if(
				packages.is_directory(input) || paths.name(input) == "i.toml",
				w.package(locking.directory_of(input)),
				w.input(input),
			)
			_ = tasks.start(() {
				_ = build(w)
				w.ready()
				out.write_error("Waiting for a change.\n")
			})
			_ = ready.take()
			wait(before, maps.keys(roots.read()), maps.keys(reads.read()))
		})
		loop()
	}
	loop()
}
