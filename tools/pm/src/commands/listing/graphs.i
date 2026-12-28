// SPDX-License-Identifier: GPL-3.0-or-later

// The packages of a build as a graph, from the manifests of its packages, 'i.lock', and what NuGet has restored: each
// with its version, where it comes from, and what it takes.

(
	pm/commands/locking,
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	pm/repositories,
)

(
	#Graph(..),
	#Node(..),
	graph,
	listed,
	chains,
)

// A #Node is a package of a build: its version and where it comes from, if it has them, and the keys of the packages
// that it takes.
#Node = (name = String, version = Option[String], source = Option[String], dependencies = Array[String])

// A #Graph is the packages of a build by key, which tells those of i from those of NuGet and assemblies, and the key of
// the program.
#Graph = (root = String, nodes = #Map[String, #Node])

// What a walk over the manifests needs besides the graph so far.
#Walk = (
	root      = String,
	overrides = #Map[String, manifests.Source],
	lock      = Array[locks.#Entry],
	cache     = String,
	toolchain = String,
)

// graph returns the packages of the build of the project in 'directory', whose packages of repositories are in 'cache',
// and those of the toolchain in 'toolchain'. It raises '#Refused' where a manifest, the lock, or what NuGet restored
// cannot be read, or the cache lacks a package.
graph = (directory : String, cache : String, toolchain : String) <- (_ : #Files, _ : #Fail[#Refused]) -> #Graph {
	root = locking.manifest_in(directory)
	walk = #Walk(
		root      = directory,
		overrides = maps.from_array(root.overrides),
		lock      = locking.read_lock(paths.join(directory, "i.lock")),
		cache     = cache,
		toolchain = toolchain,
	)
	key = "i:" <> root.name
	nodes = visit(walk, directory, key, root, maps.empty())
	#Graph(root = key, nodes = restored(nodes, paths.join(directory, "obj", "project.assets.json")))
}

// Adds the package in 'directory', with what it takes, unless it is there.
visit = (
	walk      : #Walk,
	directory : String,
	key       : String,
	manifest  : manifests.#Manifest,
	nodes     : #Map[String, #Node],
	version   : Option[String] = #None(),
	source    : Option[String] = #None(),
) <- (_ : #Files, _ : #Fail[#Refused]) -> #Map[String, #Node] {
	@if(maps.contains_key(nodes, key), nodes, {
		// Before what it takes, so that a cycle of directories ends here.
		node = #Node(name = manifest.name, version = version, source = source, dependencies = arrays.of())
		(walked, taken) = arrays.fold(manifest.dependencies, (maps.insert(nodes, key, node), arrays.of()), (
			(nodes : #Map[String, #Node], keys : Array[String]),
			(name, declared),
		) {
			(base, asked) = maps.get(walk.overrides, name)
				|> (#Some(replacement)) { (walk.root, replacement) }
				 & (#None()) { (directory, declared) }
			(next, added) = follow(walk, base, name, asked, nodes)
			(added, arrays.append(keys, arrays.of(next)))
		})
		maps.insert(walked, key, #Node(..node, dependencies = taken))
	})
}

// Adds what a dependency of a package in 'directory' names, and gives its key.
follow = (walk : #Walk, directory : String, name : String, asked : manifests.Source, nodes : #Map[String, #Node]) <- (
	files : #Files,
	_     : #Fail[#Refused],
) -> (String, #Map[String, #Node]) {
	key = "i:" <> name
	asked
	|> (manifests.#NuGet(range = range)) { leaf(nodes, "n:" <> strings.to_lower(name), name, "NuGet", version = #Some(range)) }
	 & (manifests.#Assembly(path = path)) { leaf(nodes, "a:" <> name, name, "assembly " <> path) }
	 & (manifests.#Toolchain()) {
		child = walk.toolchain <> "/" <> name
		(key, visit(walk, child, key, locking.manifest_in(child), nodes, source = #Some("toolchain")))
	 }
	 & (manifests.#Directory(path = path)) {
		child = paths.normalize(paths.join(directory, path))
		source = "directory " <> paths.relative(walk.root, child)
		(key, visit(walk, child, key, locking.manifest_in(child), nodes, source = #Some(source)))
	 }
	 & (git : manifests.#Git) {
		entry = arrays.find(walk.lock, (entry) { entry.name == name })
			|> (#Some(entry)) { entry }
			 & (#None()) { refusals.refuse("'i.lock' does not record '" <> name <> "'. Run 'i lock'.") }
		child = repositories.directory_in_cache(walk.cache, name, entry.hash)
		@if(files.exists(child <> "/i.toml"), (), refusals.refuse("'" <> name <> "' is not in the cache. Run 'i fetch'."))
		version = options.default_value(entry.version, "commit " <> strings.take(entry.commit, 12))
		package = locking.manifest_in(child)
		(key, visit(walk, child, key, package, nodes, version = #Some(version), source = #Some("git " <> git.url)))
	 }
}

leaf = (nodes : #Map[String, #Node], key : String, name : String, source : String, version : Option[String] = #None()) -> (
	String,
	#Map[String, #Node],
) {
	node = #Node(name = name, version = version, source = #Some(source), dependencies = arrays.of())
	(key, @if(maps.contains_key(nodes, key), nodes, maps.insert(nodes, key, node)))
}

// The graph with what NuGet restored: the versions of its packages, and what they take themselves.
restored = (nodes : #Map[String, #Node], assets : String) <- (files : #Files, _ : #Fail[#Refused]) -> #Map[String, #Node] {
	@if(files.exists(assets), {
		text = refusals.or_refuse(() { files.read(assets) })
		value = catch(() { json.parse(text) })
			|> (#Ok(value)) { value }
			 & (#Error(json.#InvalidJson(message = message, ..))) {
				refusals.refuse("'" <> assets <> "' is not valid JSON: " <> message)
			 }
		targets = json.get(value, "targets")
			|> (#Some(targets : #Map[String, Json])) { maps.to_array(targets) }
			 & (_) { arrays.of() }
		libraries = arrays.first(targets)
			|> (#Some((_, libraries : #Map[String, Json]))) { maps.to_array(libraries) }
			 & (_) { arrays.of() }
		arrays.fold(libraries, nodes, (nodes : #Map[String, #Node], (written, library)) {
			(json.get(library, "type"), strings.split(written, "/"))
			|> ((#Some("package"), parts)) {
				id = arrays.at(parts, 0)
				version = arrays.at(parts, arrays.length(parts) - 1)
				taken = json.get(library, "dependencies")
					|> (#Some(dependencies : #Map[String, Json])) {
						arrays.map(maps.keys(dependencies), (dependency) { "n:" <> strings.to_lower(dependency) })
					}
					 & (_) { arrays.of() }
				key = "n:" <> strings.to_lower(id)
				name = maps.get(nodes, key) |> (#Some(node)) { node.name } & (#None()) { id }
				node = #Node(name = name, version = #Some(version), source = #Some("NuGet"), dependencies = taken)
				maps.insert(nodes, key, node)
			}
			 & (_) { nodes }
		})
	}, nodes)
}

// listed returns a line for each package that the program takes, in the order of their names, with what brings it in,
// if not the program itself.
listed = (graph : #Graph) -> Array[String] {
	parents = paths_from(graph, graph.root)
	keys = arrays.filter(maps.keys(parents), (key) { key != graph.root && key != "i:std" })
	rows = arrays.map(keys, (key) {
		node = node_of(graph, key)
		parent = maps.get_or(parents, key, graph.root)
		through = @if(parent == graph.root, "", " (through " <> node_of(graph, parent).name <> ")")
		(node.name, label(node), options.default_value(node.source, "") <> through)
	})
	sorted = arrays.sort_by(rows, ((name, _, _)) { strings.to_lower(name) })
	width = options.default_value(arrays.max(arrays.map(sorted, ((_, text, _)) { strings.length(text) })), 0)
	arrays.map(sorted, ((_, text, source)) { strings.pad_end(text, width + 2, " ") <> source })
}

// chains returns, for each direct dependency that leads to a package of the name, the shortest way there, such as
// "app -> colors 1.2.0 -> Base 1.0.0".
chains = (graph : #Graph, name : String) -> Array[String] {
	targets = arrays.filter(maps.keys(graph.nodes), (key) {
		node = node_of(graph, key)
		node.name == name || strings.starts_with(key, "n:") && strings.to_lower(node.name) == strings.to_lower(name)
	})
	root = node_of(graph, graph.root)
	direct = arrays.sort_by(root.dependencies, (key) { strings.to_lower(node_of(graph, key).name) })
	arrays.flat_map(direct, (first) {
		parents = paths_from(graph, first)
		arrays.choose(targets, (target) {
			@if(maps.contains_key(parents, target), {
				steps = arrays.map(way_to(parents, first, target), (key) { label(node_of(graph, key)) })
				#Some(strings.join(arrays.append(arrays.of(root.name), steps), " -> "))
			}, #None())
		})
	})
}

// The name of a package with its version, if it has one.
label = (node : #Node) -> String {
	node.version |> (#Some(version)) { node.name <> " " <> version } & (#None()) { node.name }
}

node_of = (build : #Graph, key : String) -> #Node {
	maps.get(build.nodes, key)
	|> (#Some(node)) { node }
	 & (#None()) { #Node(name = strings.skip(key, 2), version = #None(), source = #None(), dependencies = arrays.of()) }
}

// The packages that 'from' leads to, each with the one before it on a shortest way, and 'from' with itself.
paths_from = (build : #Graph, from : String) -> #Map[String, String] {
	search(build, arrays.of(from), maps.from_array(arrays.of((from, from))))
}

// Searches the packages that those of 'level' take, the closest first, and adds what leads to each of them to
// 'parents'.
search = (build : #Graph, level : Array[String], parents : #Map[String, String]) -> #Map[String, String] {
	@if(arrays.is_empty(level), parents, {
		steps = arrays.flat_map(level, (key) {
			unseen = arrays.filter(node_of(build, key).dependencies, (dependency) { not(maps.contains_key(parents, dependency)) })
			arrays.map(unseen, (dependency) { (dependency, key) })
		})
		next = arrays.distinct(arrays.map(steps, ((dependency, _)) { dependency }))
		// A later pair replaces an earlier one, so the first package of the level that leads to one comes last.
		search(build, next, maps.union(parents, maps.from_array(arrays.reverse(steps))))
	})
}

// The way from 'from' to 'to', before what 'after' holds, by the packages before each on a shortest way.
way_to = (parents : #Map[String, String], from : String, to : String, after : List[String] = #Nil()) -> Array[String] {
	way = #Cons(to, after)
	@if(to == from, lists.to_array(way), way_to(parents, from, maps.get_or(parents, to, from), after = way))
}
