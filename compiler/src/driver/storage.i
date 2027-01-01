// SPDX-License-Identifier: GPL-3.0-or-later

// Native file metadata for the build cache. The file service handles
// ordinary reads and writes. Cache entries also need ownership checks.

(
	digest,
	contents,
	stamp,
	folder,
	entry,
	link,
)

// digest hashes UTF-8 strings with a length for each part.
digest : (Array[String]) -> String = @extern("i_cache_digest", pure = #True())

// contents hashes a regular file in blocks and returns "" on failure.
contents : (String) -> String = @extern("i_cache_contents")

// stamp identifies an entry and its last modification and change times.
// With executable set, it requires a regular executable file.
stamp : (String, Bool) -> String = @extern("i_cache_stamp")

// folder creates a private directory or checks an existing one.
folder : (String) -> Bool = @extern("i_cache_folder")

// entry returns the size and modification time of an owned, regular file.
entry = (path : String) <- (_ : #Foreign) -> Option[(Int, Int)] { arrays.first(info(path)) }

info : (String) -> Array[(Int, Int)] = @extern("i_cache_entry")

// link installs a complete, trusted file without replacing an existing one.
link : (String, String) -> Bool = @extern("i_cache_link")
