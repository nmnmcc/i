// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"fmt"
	"sync"
)

func main() {
	sum := 0
	for k := 0; k < 100; k++ {
		results := make([]int, 10000)
		var group sync.WaitGroup
		for i := range results {
			group.Add(1)
			go func() {
				results[i] = i
				group.Done()
			}()
		}
		group.Wait()
		sum += len(results)
	}
	fmt.Println(sum)
}
