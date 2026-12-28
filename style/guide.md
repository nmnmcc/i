# i Style Guide

[Overview](README.md) | [Guide](guide.md) | [Decisions](decisions.md) | [Best practices](best-practices.md)

This document is canonical and normative. See the [overview](README.md).

## Principles

Readable code has these attributes, in order of importance:

1. **Clarity:** the reader sees what the code does and why.
2. **Simplicity:** the code does its job in the simplest way.
3. **Concision:** the code has a high ratio of signal to noise.
4. **Maintainability:** the code is easy to change correctly.
5. **Consistency:** the code looks and behaves like the code around it.

### Clarity

Code is read more often than it is written, so write for the reader. Names, types, and structure say what the code does.
Comments say why it does it, where that is not plain from the code.

Good:

```i
// alphabetize returns the names in order, without regard to case.
alphabetize = (names : Array[String]) -> Array[String] {
	// By code units alone, every capital would come before every small letter.
	arrays.sort_by(names, strings.to_lower)
}

main = () { print(show(alphabetize(arrays.of("bo", "Ada")))) }
```

A comment that repeats the code, such as "sorts the names by their lower case", helps nobody and becomes wrong when
the code changes.

### Simplicity

Write the simplest code that does the job and is fast enough. Choose the data first: with the right types, special
cases disappear. Add complexity on purpose, only where something requires it, such as a measured cost, and say why in a
comment.

#### Least mechanism

Where there are several ways, take the one with the least machinery:

1. A concept of the language: sets, unions, branches, needs, recursion.
2. The standard library.
3. Another package.
4. A macro or a language region.
5. A foreign region in C# or F#.

Each step down is harder to read, to check, and to test. A concept of the language comes before a concept of a library:
a test double is a value, and a failure is a nominal type. `@if`, which the standard library defines, counts as a part
of the language.

Good:

```i
// total returns the sum of the prices.
total = (prices : Array[Int]) -> Int { arrays.sum(prices) }

main = () { print(show(total(arrays.of(3, 9, 4)))) }
```

Bad, because a foreign region does what the standard library does:

```i
--- csharp pure
public static long Total(System.Collections.Immutable.ImmutableArray<long> prices) =>
    System.Linq.Enumerable.Sum(prices);
--- i

main = () { print(show(total(arrays.of(3, 9, 4)))) }
```

### Concision

Leave out what does not help the reader: a type that the reader already sees, an import that the file does not need, a
name that only repeats another, a comment that says what the code says. Do not shorten what the reader needs: clarity
comes first.

### Maintainability

Make wrong changes hard. Let the compiler find what a change forgets: name every case of a union. Keep assumptions in
types, not in the reader's memory. Make names predictable, so that one concept has one name. Depend on little.

### Consistency

Consistency breaks ties; it never outweighs the principles above. Consistency within a module matters most, then within
a package, then within the repository.

## Core guidelines

### Formatting

All i code is formatted with `i fmt`, which has no settings. The [decisions](decisions.md) cover what `i fmt` leaves to
the author, such as where to break a long line.

### Line length

There is no fixed limit for code. Where a line is too long to read at once, first look for a better name or a function;
then break it at a set, a pipeline, or a chain of branches. Do not split a string to make a line fit. Comments wrap at 120 columns.

### Names

Values and labels are `snake_case`, and types are `PascalCase`, as the language requires. A name is read where it is
used, together with its module, so it does not repeat them: `maps.insert`, not `maps.map_insert`. One concept has one
name everywhere. A name is as long as its distance from its definition needs: `x` in a short function, full words in a
public signature. Details are in [naming](decisions.md#naming).

### Types say what can happen

Give a value a type that holds exactly what can occur. Use a union of literals or nominal types instead of an
unchecked string, and `Option` instead of a value that stands for "nothing", such as `-1` or `""`. Name every case of a
union in the branches that take it apart, so that a new case is a compile error.

Good:

```i
#Circle = (radius = Float)
#Square = (side = Float)

// Shape is a shape that 'area' can measure.
Shape = #Circle | #Square

// area returns the area of a shape.
area = (#Circle(radius)) { 3.14159 * radius * radius } & (#Square(side)) { side * side }

main = () { print(show(area(#Circle(radius = 1.0)))) }
```

### Failures and panics

What data, a user, a file, or the network can cause is a failure: the function raises it, its type says so, and its
caller can answer. Where there is nothing to give and that is an answer, such as for a key that a map does not have, the
function returns an `Option`. A mistake of the program is a panic, which stops the program. A failure is a nominal type
that the caller can match, not a text that it must compare.

Good:

```i
// #UnknownUser says that no user has the name.
#UnknownUser = (name = String)

// age returns the age of the user with the name.
age = (ages : #Map[String, Int], name : String) <- (_ : #Fail[#UnknownUser]) -> Int {
	maps.get(ages, name) |> (#Some(years)) { years } & (#None()) { raise(#UnknownUser(name = name)) }
}

main = () {
	outcome = catch(() { age(maps.of(ada = 36), "alan") })
	print(show(outcome))
}
```

### Needs and parameters

What a function uses to reach outside itself, such as files, the clock, or a database, it requires from its caller as a
service. What it computes with, it takes as parameters. A function that takes a function requires what that function
requires, so that a caller can pass one that prints or fails.

### Useful test failures

A report of a failed test says what was tested, with which input, what came out, and what was expected, so that a reader
can find the defect without reading the test first.

### Local consistency

Where the style documents say nothing, follow the code nearby. A local habit is no reason to break a rule of these
documents: clean up the code that breaks it, or leave a record of what remains.
