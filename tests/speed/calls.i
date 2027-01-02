// SPDX-License-Identifier: GPL-3.0-or-later

// Computes a Fibonacci number with two calls for each value.

fib = (n : Int) -> Int { @if(n < 2, n, fib(n - 1) + fib(n - 2)) }

main = () { print(show(fib(40))) }
