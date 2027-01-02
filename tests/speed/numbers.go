// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "fmt"

func next(items []int) []int {
	result := make([]int, len(items))
	for i, x := range items {
		result[i] = x + 1
	}
	return result
}

func main() {
	items := make([]int, 10000)
	for i := range items {
		items[i] = i
	}
	for k := 0; k < 2000; k++ {
		items = next(items)
	}
	sum := 0
	for _, x := range items {
		sum += x
	}
	fmt.Println(sum)
}
