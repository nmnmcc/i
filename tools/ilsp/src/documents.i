// SPDX-License-Identifier: GPL-3.0-or-later

// Open documents shadow the files on disk. The compiler reads this
// snapshot through its ordinary file service. An edit never saves a file.

(
	(#Stat) = std/system/files,
)

(
	#Document(..),
	Documents,
	path,
	uri,
	project,
	overlay,
)

// A #Document holds the URI chosen by the client and its current contents.
#Document = (uri = String, version = Int, text = String)

// Documents is keyed by normalized absolute path.
Documents = #Map[String, #Document]

// path accepts local file URIs, including the localhost authority.
path = (uri : String) -> Option[String] {
	location = uri
		|> (_ ? strings.starts_with(uri, "file:///")) { strings.skip(uri, 7) }
		 & (_ ? strings.starts_with(uri, "file://localhost/")) { strings.skip(uri, 16) }
		 & (_) { "" }
	encoding.from_url(location)
	|> options.filter((name) { strings.starts_with(name, "/") && not(strings.contains(name, "\u{0}")) })
	|> options.map(paths.normalize)
}

// uri preserves an open document's exact URI, including the case of escapes.
uri = (docs : Documents, file : String) -> String {
	maps.get(docs, paths.normalize(file))
	|> (#Some(doc)) { doc.uri }
	 & (#None()) { "file://" <> strings.join(arrays.map(strings.split(file, "/"), encoding.to_url), "/") }
}

// project recognizes a source root by the manifest next to its src folder.
project = (file : String) <- (disk : #Files) -> String {
	find = (dir : String) -> String {
		parent = paths.directory(dir)
		dir
		|> (_ ? parent == dir || dir == "") { file }
		 & (_ ? paths.name(dir) == "src" && disk.exists(paths.join(parent, "i.toml"))) { parent }
		 & (_) { find(parent) }
	}
	find(paths.directory(file))
}

Directories = #Map[String, Array[String]]

include = (before : Directories, path : String) -> Directories {
	dir = paths.directory(path)
	@if(dir == path || dir == "", before, {
		names = maps.get_or(before, dir, arrays.of())
		after = maps.insert(before, dir, arrays.append(names, arrays.of(paths.name(path))))
		@if(arrays.is_empty(names), include(after, dir), after)
	})
}

// overlay adds new files to their parent directories as well as replacing
// saved contents. It also represents folders that have no saved files yet.
overlay = (docs : Documents) <- (disk : #Files) -> #Files {
	dirs = arrays.fold(maps.keys(docs), maps.empty[String, Array[String]](), include)
	find = (path : String) { maps.get(docs, paths.normalize(path)) }
	#Files(
		..disk,
		read       = (path) { find(path) |> (#Some(doc)) { doc.text } & (#None()) { disk.read(path) } },
		read_bytes = (path) { find(path) |> (#Some(doc)) { encoding.to_utf8(doc.text) } & (#None()) { disk.read_bytes(path) } },
		exists     = (path) { options.is_some(find(path)) || disk.exists(path) },
		stat = (path) {
			find(path)
			|> (#Some(doc)) { #Stat(is_directory = #False(), size = bytes.length(encoding.to_utf8(doc.text)), modified = time.#Instant(milliseconds = doc.version)) }
			 & (#None() ? maps.contains_key(dirs, paths.normalize(path))) { #Stat(is_directory = #True(), size = 0, modified = time.#Instant(milliseconds = 0)) }
			 & (#None()) { disk.stat(path) }
		},
		list = (dir) {
			maps.get(dirs, paths.normalize(dir))
			|> (#None()) { disk.list(dir) }
			 & (#Some(extra)) {
				others = catch(() { disk.list(dir) }) |> (#Ok(saved)) { saved } & (#Error(files.#NotFound(..))) { arrays.of() } & (#Error(cause)) { raise(cause) }
				arrays.sort(arrays.distinct(arrays.append(others, extra)))
			 }
		},
	)
}
