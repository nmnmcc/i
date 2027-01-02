// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"fmt"
	"sort"
	"strconv"
)

func main() {
	total := 0
	for k := 0; k < 10; k++ {
		items := make([]string, 100000)
		for i := range items {
			items[i] = strconv.Itoa(i * 7919 % 100003)
		}
		sort.Strings(items)
		total += len(items[500])
	}
	fmt.Println(total)
}
