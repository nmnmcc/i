// SPDX-License-Identifier: GPL-3.0-or-later

// A call passes one set, and the pattern of the function says which keys it takes. '..' stands for those that the pattern
// does not write.

(
	link,
	name_of,
)

// The other labels, whatever they are, become the set 'query'. 'maps.of' makes a map of the labels of a set.
link = (path : String, .. = query : Int) {
	asked = arrays.map(maps.to_array(maps.of(..query)), ((name, value)) { name <> "=" <> show(value) })
	path <> "?" <> strings.join(asked, "&")
}

// Takes every set with a name, whatever else it has.
name_of = (thing : (name = String, ..)) { thing.name }
