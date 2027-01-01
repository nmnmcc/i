// SPDX-License-Identifier: GPL-3.0-or-later

// Unsaved text has the same identity in file-system and protocol operations.

(
	(#Document, path, uri) = ilsp/documents,
)

(
	local_paths,
	original_uri,
	new_directory,
)

local_paths = () {
	testing.equal(path("file://localhost/a/../b%20c.i"), #Some("/b c.i"))
	testing.equal(path("file:///a+b.i"), #Some("/a+b.i"))
	testing.equal(path("file://remote/root.i"), #None())
	testing.equal(path("file:///no%00name.i"), #None())
	testing.equal(path("file:///bad%ff.i"), #None())
	testing.equal(path("untitled:file.i"), #None())
}

original_uri = () {
	original = "file:///a%20%2b.i"
	docs = maps.from_array(arrays.of(("/a +.i", #Document(uri = original, version = 3, text = "x"))))
	testing.equal(uri(docs, "/a +.i"), original)
	file = "/目录/50% + #1.i"
	testing.equal(path(uri(docs, file)), #Some(file))
}

new_directory = () {
	source = "/project/src/dir/new.i"
	doc = #Document(uri = "file://" <> source, version = 4, text = "// 🌱\n")
	docs = maps.from_array(arrays.of((source, doc)))
	_ = files.memory(arrays.of(("/project/i.toml", "name = \"project\""), ("/project/src/main.i", "")), () <- (disk : #Files) {
		overlay = documents.overlay(docs)
		testing.equal(overlay.exists(source), #True())
		testing.equal(overlay.list("/project/src"), arrays.of("dir", "main.i"))
		testing.equal(overlay.list("/project/src/dir"), arrays.of("new.i"))
		testing.equal(overlay.stat("/project/src/dir").is_directory, #True())
		testing.equal(overlay.stat(source).size, 8)
		testing.equal(overlay.read_bytes(source), encoding.to_utf8(doc.text))
		testing.equal(documents.project(source) <- (overlay), "/project")
		testing.equal(disk.exists(source), #False())
	})
	()
}
