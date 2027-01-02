// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "fmt"

const count = 1000000

func main() {
	there, back := make(chan int, 1), make(chan int, 1)
	go func() {
		for x := range there {
			back <- x
		}
	}()
	sum := 0
	for i := 0; i < count; i++ {
		there <- i
		sum += <-back
	}
	fmt.Println(sum)
}
