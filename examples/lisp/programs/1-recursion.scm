; SPDX-License-Identifier: GPL-3.0-or-later
(define (factorial n) (if (= n 0) 1 (* n (factorial (- n 1)))))
(factorial 20)
(factorial 10.0)
(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 20)
(define (count n total) (if (= n 0) total (count (- n 1) (+ total 1))))
(count 10000 0)  ; recursion is the loop
