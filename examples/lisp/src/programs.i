// SPDX-License-Identifier: GPL-3.0-or-later

// The Scheme programs that the interpreter runs, each with a title. A string literal cannot span lines, so a
// program is an array of lines.

(all)

all = arrays.of(
	("recursion", arrays.of(
		"(define (factorial n) (if (= n 0) 1 (* n (factorial (- n 1)))))",
		"(factorial 20)",
		"(factorial 10.0)",
		"(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))",
		"(fib 20)",
		"(define (count n total) (if (= n 0) total (count (- n 1) (+ total 1))))",
		"(count 10000 0)  ; recursion is the loop"
	)),
	("higher-order procedures", arrays.of(
		"(define (map f xs) (if (null? xs) '() (cons (f (car xs)) (map f (cdr xs)))))",
		"(define (filter keep? xs)",
		"  (cond ((null? xs) '())",
		"        ((keep? (car xs)) (cons (car xs) (filter keep? (cdr xs))))",
		"        (else (filter keep? (cdr xs)))))",
		"(define (range a b) (if (>= a b) '() (cons a (range (+ a 1) b))))",
		"(map (lambda (x) (* x x)) (range 1 8))",
		"(filter (lambda (n) (= (remainder n 2) 0)) (range 1 20))",
		"(apply + (range 1 101))"
	)),
	("state and scope", arrays.of(
		"(define (make-counter)",
		"  (define n 0)",
		"  (lambda () (set! n (+ n 1)) n))",
		"(define next (make-counter))",
		"(list (next) (next) (next))",
		"(define (parity n)",
		"  (define (even-number? k) (if (= k 0) #t (odd-number? (- k 1))))",
		"  (define (odd-number? k) (if (= k 0) #f (even-number? (- k 1))))",
		"  (if (even-number? n) 'even 'odd))",
		"(parity 101)",
		"(let loop ((i 0) (seen '()))",
		"  (if (= i 5) seen (loop (+ i 1) (cons i seen))))",
		"(display \"a string, \") (display 1.5) (display \" and a list \") (display '(a \"b\" 3)) (newline)",
		"(write \"quoted\\n\") (newline)",
		"(list (quotient 17 -5) (remainder -7 2) (modulo -7 2) (/ 10 4) (/ 10 5))",
		"(list (and 1 2) (or #f 'yes) (equal? '(1 (2)) (list 1 (list 2))) (cons 1 2))",
		"(let ((x 2)) (let ((x 7) (y x)) (* x y)))",
		"(begin (define rest (lambda arguments arguments)) (rest 1 2 3))"
	)),
	("an evaluator in Scheme", arrays.of(
		"(define (second x) (car (cdr x)))",
		"(define (third x) (car (cdr (cdr x))))",
		"(define (fourth x) (car (cdr (cdr (cdr x)))))",
		"(define (lookup name env)",
		"  (cond ((null? env) (error \"unbound\" name))",
		"        ((eq? name (car (car env))) (cdr (car env)))",
		"        (else (lookup name (cdr env)))))",
		"(define (extend names args env)",
		"  (if (null? names)",
		"      env",
		"      (cons (cons (car names) (car args)) (extend (cdr names) (cdr args) env))))",
		"(define (evl x env)",
		"  (cond ((number? x) x)",
		"        ((symbol? x) (lookup x env))",
		"        ((eq? (car x) 'if0) (evl (if (= (evl (second x) env) 0) (third x) (fourth x)) env))",
		"        ((eq? (car x) 'lambda) (list 'closure (second x) (third x) env))",
		"        (else (apl (evl (car x) env) (evlis (cdr x) env)))))",
		"(define (evlis xs env)",
		"  (if (null? xs) '() (cons (evl (car xs) env) (evlis (cdr xs) env))))",
		"(define (apl f args)",
		"  (if (procedure? f)",
		"      (apply f args)",
		"      (evl (third f) (extend (second f) args (fourth f)))))",
		"(define global (list (cons '- -) (cons '* *)))",
		"; factorial of 10, without a define: the function receives itself",
		"(evl '(((lambda (make) ((lambda (x) (make (lambda (n) ((x x) n))))",
		"                       (lambda (x) (make (lambda (n) ((x x) n))))))",
		"        (lambda (self) (lambda (n) (if0 n 1 (* n (self (- n 1)))))))",
		"       10)",
		"     global)"
	)),
	("errors", arrays.of(
		"(undefined-procedure 1 2)",
		"(car '())",
		"(+ 1 \"two\")",
		"((lambda (x) x) 1 2)",
		"(5 5)",
		"(quotient 1 0)",
		"(if)",
		"(error \"custom failure\" 42)",
		"'still-running"
	)),
	("unclosed list", arrays.of("(define x (+ 1 2)")),
	("stray parenthesis", arrays.of(")")),
	("unclosed string", arrays.of("(display \"abc)"))
)
