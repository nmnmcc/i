// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"fmt"
	"strconv"
	"time"
)

type Record struct {
	id   int
	name string
}

const count = 1000000

func record(id int) *Record { return &Record{id, strconv.Itoa(id)} }

func main() {
	records := make([]*Record, count)
	for i := range records {
		records[i] = record(i)
	}
	var most time.Duration
	before := time.Now()
	for step := 0; step < count*5; step++ {
		records[step*7919%count] = record(step)
		now := time.Now()
		most = max(most, now.Sub(before))
		before = now
	}
	fmt.Println(most.Microseconds())
}
