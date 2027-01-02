// SPDX-License-Identifier: GPL-3.0-or-later

// Sends 100,000 requests to the address in the first argument, over 64 connections.
package main

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"os"
	"sync"
	"sync/atomic"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	var sent atomic.Int64
	var group sync.WaitGroup
	for k := 0; k < 64; k++ {
		group.Add(1)
		go func() {
			defer group.Done()
			connection, err := net.Dial("tcp", os.Args[1])
			check(err)
			defer connection.Close()
			reader := bufio.NewReader(connection)
			for sent.Add(1) <= 100000 {
				_, err := connection.Write([]byte("GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
				check(err)
				response, err := http.ReadResponse(reader, nil)
				check(err)
				text, err := io.ReadAll(response.Body)
				check(err)
				if string(text) != "Hello, world!" {
					panic(string(text))
				}
			}
		}()
	}
	group.Wait()
}
