// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "fmt"

func key(i int) int { return i * 7919 % 1000003 }

func main() {
	m := map[int]int{}
	for i := 0; i < 400000; i++ {
		m[key(i)] = i
	}
	sum := 0
	for i := 0; i < 400000; i++ {
		sum += m[key(i)]
	}
	fmt.Println(sum)
}
