// SPDX-License-Identifier: GPL-3.0-or-later

// Builds a tree of 262,143 nodes, and reads it 200 times.

#Leaf = ()
#Node = (left = Tree, key = Int, right = Tree)
Tree = #Leaf | #Node

total : (Tree) -> Int = (#Leaf()) { 0 } & (#Node(left, key, right)) { total(left) + key + total(right) }

grow = (depth : Int, key : Int) -> Tree {
	@if(depth == 0, #Leaf(), #Node(left = grow(depth - 1, key * 2), key = key, right = grow(depth - 1, key * 2 + 1)))
}

main = () {
	tree = grow(18, 1)
	print(show(arrays.fold(arrays.range(0, 200), 0, (sum, _) { sum + total(tree) % 1000 })))
}
