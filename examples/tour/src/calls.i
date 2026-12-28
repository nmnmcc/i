// SPDX-License-Identifier: GPL-3.0-or-later

// A call passes one set, and the pattern of the function says which keys it takes. '..' stands for those that the
// pattern does not write.

(
	link,
	name_of,
)

// link returns 'path' with every other label of the call in its query, such as "/books?page=2". The other labels,
// whatever they are, become the set 'query', and 'maps.of' makes a map of the labels of a set.
link = (path : String, .. = query : Int) -> String {
	pairs = arrays.map(maps.to_array(maps.of(..query)), ((name, value)) { name <> "=" <> show(value) })
	path <> "?" <> strings.join(pairs, "&")
}

// name_of returns the name of 'thing', which can be any set with a name, whatever else it has.
name_of = (thing : (name = String, ..)) -> String { thing.name }
