// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "fmt"

type Node struct {
	left  *Node
	key   int
	right *Node
}

func total(t *Node) int {
	if t == nil {
		return 0
	}
	return total(t.left) + t.key + total(t.right)
}

func grow(depth, key int) *Node {
	if depth == 0 {
		return nil
	}
	return &Node{grow(depth-1, key*2), key, grow(depth-1, key*2+1)}
}

func main() {
	tree := grow(18, 1)
	sum := 0
	for i := 0; i < 200; i++ {
		sum += total(tree) % 1000
	}
	fmt.Println(sum)
}
