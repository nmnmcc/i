// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"fmt"
	"sync"
)

func fib(n int) int {
	if n < 2 {
		return n
	}
	return fib(n-1) + fib(n-2)
}

func main() {
	results := make([]int, 8)
	var group sync.WaitGroup
	for i := range results {
		group.Add(1)
		go func() {
			results[i] = fib(35)
			group.Done()
		}()
	}
	group.Wait()
	sum := 0
	for _, x := range results {
		sum += x
	}
	fmt.Println(sum)
}
