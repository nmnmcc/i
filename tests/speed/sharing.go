// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"fmt"
	"sync"
	"sync/atomic"
)

const count = 200000

func main() {
	queue := make(chan int, 1000)
	var group sync.WaitGroup
	var total atomic.Int64
	for k := 0; k < 5; k++ {
		group.Add(2)
		go func() {
			for i := 0; i < count; i++ {
				queue <- i
			}
			group.Done()
		}()
		go func() {
			sum := 0
			for i := 0; i < count; i++ {
				sum += <-queue
			}
			total.Add(int64(sum))
			group.Done()
		}()
	}
	group.Wait()
	fmt.Println(total.Load())
}
