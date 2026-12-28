// SPDX-License-Identifier: GPL-3.0-or-later

// 'i list' and 'i why': the packages that a build takes, and why it takes them, from the manifests of its packages,
// i.lock, and what NuGet has restored.

(
	pm/commands/locking,
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = pm/repositories,
	std/collections/arrays,
	maps = (#Map) = std/collections/maps,
	(if, not) = std/core,
	json = (#InvalidJson, Json) = std/data/json,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Console) = std/system/console,
	(#Files) = std/system/files,
	std/system/paths,
	(#Process) = std/system/process,
)

(
	#Graph(..),
	#Node(..),
	graph,
	listed,
	chains,
	run_list,
	run_why,
)

// A package of a build: its version and where it comes from, and the packages that it takes, by their keys.
#Node = (name = String, version = String, source = String, dependencies = Array[String])

// The packages of a build by key, which tells those of i from those of NuGet and assemblies, and the key of the program.
#Graph = (root = String, nodes = #Map[String, #Node])

// What a walk over the manifests needs besides the graph so far.
#Given = (
	root      = String,
	overrides = Array[(String, manifests.Source)],
	lock      = Array[locks.#Locked],
	cache     = String,
	toolchain = String,
)

--- csharp pure
// The packages of the toolchain lie beside the directory 'pm' of the package manager.
public static string Bundled() => System.IO.Path.GetFullPath(System.IO.Path.Combine(System.AppContext.BaseDirectory, "..", "pkgs"));

--- i
run_list = (path : String) <- (
	disk    : #Files,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	found = graph(locking.directory_of(path), locking.cache() <- (host), bundled() <- (foreign)) <- (disk)
	arrays.each(listed(found), (line : String) { screen.write(line <> "\n") })
}

run_why = (path : String, name : String) <- (
	disk    : #Files,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	found = graph(locking.directory_of(path), locking.cache() <- (host), bundled() <- (foreign)) <- (disk)
	lines = chains(found, name)
	@if(arrays.is_empty(lines), refusals.refuse("The build takes no package '" <> name <> "'."), ())
	arrays.each(lines, (line : String) { screen.write(line <> "\n") })
}

// The packages of the build of the project in 'directory', whose packages of repositories are in 'cache', and those of the
// toolchain in 'toolchain'.
graph = (directory : String, cache : String, toolchain : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Graph {
	root = manifest_in(directory) <- (disk)
	context = #Given(
		root      = directory,
		overrides = root.overrides,
		lock      = locking.read_lock(paths.join(directory, "i.lock")) <- (disk),
		cache     = cache,
		toolchain = toolchain,
	)
	key = "i:" <> root.name
	walked = visit(context, directory, key, root, "", "", maps.empty()) <- (disk)
	#Graph(root = key, nodes = restored(walked, paths.join(directory, "obj", "project.assets.json")) <- (disk))
}

manifest_in = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> manifests.#Manifest {
	locking.manifest_in(directory) <- (disk)
}

// Adds the package in 'directory', with what it takes, unless it is there.
visit = (
	context   : #Given,
	directory : String,
	key       : String,
	manifest  : manifests.#Manifest,
	version   : String,
	source    : String,
	nodes     : #Map[String, #Node],
) <- (_ : #Files, _ : #Fail[#Refused]) -> #Map[String, #Node] {
	@if(maps.contains_key(nodes, key), nodes, {
		// Before what it takes, so that a cycle of directories ends here.
		started = maps.insert(nodes, key, #Node(name = manifest.name, version = version, source = source, dependencies = arrays.of()))
		(walked, taken) = arrays.fold(manifest.dependencies, (started, arrays.of()), (
			(so_far : #Map[String, #Node], keys : Array[String]),
			(name : String, declared : manifests.Source),
		) -> (#Map[String, #Node], Array[String]) {
			replaced = arrays.find(context.overrides, (entry : (String, manifests.Source)) -> Bool { entry.0 == name })
			(base, asked) = replaced |> (#Some(entry)) { (context.root, entry.1) } & (#None()) { (directory, declared) }
			(next, added) = follow(context, base, name, asked, so_far)
			(added, arrays.append(keys, arrays.of(next)))
		})
		node = #Node(name = manifest.name, version = version, source = source, dependencies = taken)
		maps.insert(walked, key, node)
	})
}

// Adds what a dependency of a package in 'directory' names, and gives its key.
follow = (context : #Given, directory : String, name : String, asked : manifests.Source, nodes : #Map[String, #Node]) <- (
	disk : #Files,
	_    : #Fail[#Refused],
) -> (String, #Map[String, #Node]) {
	asked
	|> (manifests.#NuGet(range = range)) { leaf(nodes, "n:" <> strings.to_lower(name), name, range, "NuGet") }
	 & (manifests.#Assembly(path = path)) { leaf(nodes, "a:" <> name, name, "", "assembly " <> path) }
	 & (manifests.#Toolchain()) {
		child = context.toolchain <> "/" <> name
		found = manifest_in(child) <- (disk)
		("i:" <> name, visit(context, child, "i:" <> name, found, "", "toolchain", nodes) <- (disk))
	 }
	 & (manifests.#Local(path = path)) {
		child = paths.normalize(paths.join(directory, path))
		found = manifest_in(child) <- (disk)
		source = "directory " <> paths.relative(context.root, child)
		("i:" <> name, visit(context, child, "i:" <> name, found, "", source, nodes) <- (disk))
	 }
	 & (git : manifests.#Git) {
		entry = arrays.find(context.lock, (entry : locks.#Locked) -> Bool { entry.name == name })
			|> (#Some(entry)) { entry }
			 & (#None()) { refusals.refuse("i.lock does not record '" <> name <> "'. Run 'i lock'.") }
		child = repositories.directory_in_cache(context.cache, name, entry.hash)
		@if(disk.exists(child <> "/i.toml"), (), refusals.refuse("'" <> name <> "' is not in the cache. Run 'i fetch'."))
		found = manifest_in(child) <- (disk)
		version = @if(entry.version == "", "commit " <> strings.take(entry.commit, 12), entry.version)
		("i:" <> name, visit(context, child, "i:" <> name, found, version, "git " <> git.url, nodes) <- (disk))
	 }
}

leaf = (nodes : #Map[String, #Node], key : String, name : String, version : String, source : String) -> (String, #Map[String, #Node]) {
	node = #Node(name = name, version = version, source = source, dependencies = arrays.of())
	(key, @if(maps.contains_key(nodes, key), nodes, maps.insert(nodes, key, node)))
}

// The graph with what NuGet restored: the versions of its packages, and what they take themselves.
restored = (nodes : #Map[String, #Node], assets : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Map[String, #Node] {
	@if(not(disk.exists(assets)), nodes, {
		text = refusals.of_files(() { disk.read(assets) })
		value = catch(() { json.parse(text) })
			|> (#Ok(value)) { value }
			 & (#Error(#InvalidJson(message = message, ..))) { refusals.refuse(assets <> ": " <> message) }
		targets = json.get(value, "targets")
			|> (#Some(found : #Map[String, Json])) { maps.to_array(found) }
			 & (_) { arrays.of() }
		libraries = arrays.first(targets)
			|> (#Some((_, found : #Map[String, Json]))) { maps.to_array(found) }
			 & (_) { arrays.of() }
		arrays.fold(libraries, nodes, (so_far : #Map[String, #Node], (written : String, library : Json)) -> #Map[String, #Node] {
			(json.get(library, "type"), strings.split(written, "/"))
			|> ((#Some("package"), parts)) {
				id = arrays.at(parts, 0)
				version = arrays.at(parts, arrays.length(parts) - 1)
				taken = json.get(library, "dependencies")
					|> (#Some(found : #Map[String, Json])) {
						arrays.map(maps.keys(found), (dependency : String) -> String { "n:" <> strings.to_lower(dependency) })
					}
					 & (_) { arrays.of() }
				key = "n:" <> strings.to_lower(id)
				name = maps.get(so_far, key) |> (#Some(node)) { node.name } & (#None()) { id }
				maps.insert(so_far, key, #Node(name = name, version = version, source = "NuGet", dependencies = taken))
			}
			 & (_) { so_far }
		})
	})
}

// A line for each package that the program takes, in the order of their names, with what brings it in, if not the program
// itself.
listed = (found : #Graph) -> Array[String] {
	parents = paths_from(found, found.root)
	keys = arrays.filter(maps.keys(parents), (key : String) -> Bool { key != found.root && key != "i:std" })
	rows = arrays.map(keys, (key : String) -> (String, String, String) {
		node = node_of(found, key)
		parent = maps.get(parents, key) |> (#Some(parent)) { parent } & (#None()) { found.root }
		through = @if(parent == found.root, "", " (through " <> node_of(found, parent).name <> ")")
		(node.name, named(node), node.source <> through)
	})
	sorted = arrays.sort_by(rows, (row : (String, String, String)) -> String { strings.to_lower(row.0) })
	width = arrays.fold(sorted, 0, (width : Int, row : (String, String, String)) -> Int {
		@if(strings.length(row.1) > width, strings.length(row.1), width)
	})
	arrays.map(sorted, (row : (String, String, String)) -> String {
		row.1 <> strings.repeat(" ", width - strings.length(row.1) + 2) <> row.2
	})
}

// For each direct dependency that leads to a package of the name, the shortest way there.
chains = (found : #Graph, name : String) -> Array[String] {
	targets = arrays.filter(maps.keys(found.nodes), (key : String) -> Bool {
		node = node_of(found, key)
		node.name == name || strings.starts_with(key, "n:") && strings.to_lower(node.name) == strings.to_lower(name)
	})
	root = node_of(found, found.root)
	direct = arrays.sort_by(root.dependencies, (key : String) -> String { strings.to_lower(node_of(found, key).name) })
	arrays.flat_map(direct, (first : String) -> Array[String] {
		parents = paths_from(found, first)
		arrays.flat_map(targets, (target : String) -> Array[String] {
			@if(maps.contains_key(parents, target), {
				way = way_to(parents, first, target)
				steps = arrays.map(way, (key : String) -> String { named(node_of(found, key)) })
				arrays.of(strings.join(arrays.append(arrays.of(root.name), steps), " -> "))
			}, arrays.of())
		})
	})
}

named = (node : #Node) -> String {
	@if(node.version == "", node.name, node.name <> " " <> node.version)
}

node_of = (found : #Graph, key : String) -> #Node {
	maps.get(found.nodes, key)
	|> (#Some(node)) { node }
	 & (#None()) { #Node(name = strings.skip(key, 2), version = "", source = "", dependencies = arrays.of()) }
}

// The packages that 'from' leads to, each with the one before it on a shortest way, and 'from' with itself.
paths_from = (found : #Graph, from : String) -> #Map[String, String] {
	search(found, arrays.of(from), maps.insert(maps.empty(), from, from))
}

search = (found : #Graph, level : Array[String], parents : #Map[String, String]) -> #Map[String, String] {
	@if(arrays.is_empty(level), parents, {
		(next, after) = arrays.fold(level, (arrays.of(), parents), (
			(next : Array[String], so_far : #Map[String, String]),
			key : String,
		) -> (Array[String], #Map[String, String]) {
			arrays.fold(node_of(found, key).dependencies, (next, so_far), (
				(next : Array[String], so_far : #Map[String, String]),
				dependency : String,
			) -> (Array[String], #Map[String, String]) {
				@if(
					maps.contains_key(so_far, dependency),
					(next, so_far),
					(arrays.append(next, arrays.of(dependency)), maps.insert(so_far, dependency, key)),
				)
			})
		})
		search(found, next, after)
	})
}

way_to = (parents : #Map[String, String], from : String, to : String) -> Array[String] {
	@if(to == from, arrays.of(to), {
		before = maps.get(parents, to) |> (#Some(parent)) { parent } & (#None()) { from }
		arrays.append(way_to(parents, from, before), arrays.of(to))
	})
}
