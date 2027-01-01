// SPDX-License-Identifier: GPL-3.0-or-later

// A program is a file, a directory, or the manifest of a directory [3.13]. The package
// manager supplies the same dependency graph that it uses for 'i list' and 'i why'.

(
	(#Place) = compiler/core,
	(#Fault, fail, fail_here) = compiler/faults,
	compiler/platform,
	pm/commands/listing/graphs,
	pm/commands/locking,
	(#Refused) = pm/refusals,
	(#Commands) = std/system/commands,
	(FileError) = std/system/files,
)

(
	#Package(..),
	#Layout(..),
	open,
	package,
	locate,
	sources,
	is_directory,
	file,
)

// A #Package lists only the dependencies a module in it can import directly.
#Package = (name = String, root = String, cached = Bool, dependencies = Array[String])

// A #Layout maps package names to their source directories. A single file has no project.
#Layout = (library = String, project = Option[#Package], packages = #Map[String, #Package])

// file converts a failed file operation to a compiler diagnostic.
file = [A, N](body : () <- (..N, #Fail[FileError]) -> A) <- (_ : #Fail[#Fault]) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(error)) { fail_here("3.13", refusals.explained(error)) }
}

// is_directory distinguishes a directory argument from a path to a source file.
is_directory = (path : String) <- (files : #Files) -> Bool {
	catch(() { files.stat(path) }) |> (#Ok(info)) { info.is_directory } & (#Error(_)) { #False() }
}

local = (name : String, directory : String) -> #Package {
	#Package(name = name, root = directory, cached = #False(), dependencies = arrays.of())
}

graph = (root : String, library : String) <- (
	_ : #Files,
	_ : #Process,
	_ : #Commands,
	_ : #Console,
	_ : #Foreign,
	_ : #Random,
	_ : #Fail[#Refused],
) -> (#Package, #Map[String, #Package]) {
	manifest = locking.manifest_in(root)
	// Building a project without dependencies must work before there is a package cache.
	@if(arrays.is_empty(manifest.dependencies) && arrays.is_empty(manifest.overrides), {
		project = local(manifest.name, root)
		(project, maps.insert(maps.empty(), project.name, project))
	}, {
		build = graphs.graph(root, locking.cache(), library, (_) { locking.fetch(root) })
		packages = maps.map(build.nodes, (node) {
			#Package(name = node.name, root = node.directory, cached = node.cached, dependencies = node.dependencies)
		})
		(options.or_panic(maps.get(packages, build.root)), packages)
	})
}

// open selects the project and makes the standard library available.
open = (input : String, library : String) -> #Layout {
	bundled = local("std", library <> "/std")
	@if(is_directory(input) || paths.name(input) == "i.toml", {
		root = locking.directory_of(input)
		catch(() { graph(root, library) })
		|> (#Ok((project, packages))) {
			all = @if(maps.contains_key(packages, "std"), packages, maps.insert(packages, "std", bundled))
			#Layout(library = library, project = #Some(project), packages = all)
		}
		 & (#Error(#Refused(message))) { fail("3.13", #Place(file = -1, line = 1, column = 1), message) }
	}, #Layout(library = library, project = #None(), packages = maps.insert(maps.empty(), "std", bundled)))
}

prefix = (path : String) -> String {
	strings.index_of(path, "/") |> (#Some(n)) { strings.take(path, n) } & (#None()) { path }
}

// package finds the owner of a module by the first part of its path.
package = (layout : #Layout, path : String) -> Option[#Package] { maps.get(layout.packages, prefix(path)) }

// locate checks the edge from 'from' to 'path' even when the target was loaded earlier.
locate = (layout : #Layout, from : String, path : String, at : #Place) <- (files : #Files, _ : #Fail[#Fault]) -> String {
	key = prefix(path)
	owner = prefix(from)
	target = package(layout, path) |> (#Some(found)) { found } & (#None()) { fail("3.13", at, "Unknown package '" <> key <> "'.") }
	allowed = owner == key || key == "std" || {
		package(layout, from)
		|> (#None()) { #False() }
		 & (#Some(source)) { arrays.contains(source.dependencies, key) }
	}
	@if(allowed, (), fail("3.13", at, "'" <> key <> "' is not a direct dependency of '" <> owner <> "'."))
	file = target.root <> "/src" <> strings.skip(path, strings.length(key)) <> ".i"
	@if(files.exists(file), file, fail("3.13", at, "Missing module '" <> path <> "'."))
}

ignored = (name : String, formatting : Bool) -> Bool {
	strings.starts_with(name, ".") || { formatting && { name == "bin" || name == "obj" || name == "node_modules" } }
}

// sources lists regular source files without descending into hidden directories or symlinks.
sources = (root : String, formatting : Bool) <- (files : #Files, _ : #Foreign, _ : #Fail[#Fault]) -> Array[String] {
	visit = (dir : String, emit : (String) -> ()) -> () {
		arrays.each(file(() { files.list(dir) }), (name) {
			path = paths.join(dir, name)
			@if(ignored(name, formatting) || platform.is_link(path), (), {
				status = file(() { files.stat(path) })
				@if(status.is_directory, visit(path, emit), {
					@if(strings.ends_with(path, ".i") && files.exists(path), emit(path), ())
				})
			})
		})
	}
	arrays.sort(coroutines.collect((emit : (String) -> ()) { visit(root, emit) }))
}
