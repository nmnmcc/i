```
i Project                                                  December 2026
Category: Experimental
```

# The i Programming Language

## Abstract

i is a small, statically typed programming language in which a program consists of sets and functions. Types are
sets of values, values are immutable, and a function states what it requires from its caller. This document specifies
the text, the types, and the execution of i programs, their interoperation with .NET, and their macros.

## Status of This Memo

This is not an Internet Standards Track document, and it is not a publication of the IETF. It follows the structure
of an RFC (RFC 7322) so that readers know where to look. It is a draft, maintained in the repository of the
reference implementation, and it can change in any way.

## Copyright Notice

This document is distributed under the GNU
General Public License, version 3 or any later version. Implementing this specification does not make an
implementation or a program subject to that license.

## Table of Contents

- [1. Introduction](#1--introduction)
- [2. Conventions and Terminology](#2--conventions-and-terminology)
- [3. Text and Syntax](#3--text-and-syntax)
- [4. Types](#4--types)
- [5. Execution](#5--execution)
- [6. Interoperation with .NET](#6--interoperation-with-net)
- [7. Macros](#7--macros)
- [8. Security Considerations](#8--security-considerations)
- [9. IANA Considerations](#9--iana-considerations)
- [10. References](#10--references)
- [Appendix A. Collected ABNF](#appendix-a--collected-abnf)

## 1.  Introduction

The language has six concepts:

| Concept | Meaning |
|---|---|
| Set | the compound value of i: values at keys, which are positions or labels. Elsewhere, "a type is a set of values" and "a set of needs" mean sets in the mathematical sense |
| Function | a list of branches, each a pattern and a block |
| Immutability | a value never changes |
| Need | a service that a function requires from its caller |
| Type | a set of values |
| Macro | a function from syntax to syntax, run while the program compiles |

There are no statements other than definitions and expressions, no loops other than recursion, and no keywords.
Exceptions, generators, and asynchronous code are library functions built on one primitive (Section 5.4).

The type system can be stated in three sentences:

1. A type is a set of values. `A` can be used as `B` when nothing remains after `B` is removed from `A`.
2. A type comes from inside or from outside. If it comes from neither, it is written.
3. What a function lacks, it requires from its caller.

## 2.  Conventions and Terminology

### 2.1.  Requirements Language

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED",
"NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in BCP 14 [RFC2119]
[RFC8174] when, and only when, they appear in all capitals, as shown here.

### 2.2.  Rules and Diagnostics

Each subsection of Sections 3 through 7 is a **rule**, identified by its section number. An **implementation** is a
program that accepts i source text and either rejects it or produces its behavior.

Where this document says that something **is an error**, an implementation MUST reject the program before running
it. An implementation MUST also reject any program that the rules do not permit. A diagnostic SHOULD name the
violated rule. The reference implementation forms the identifier `I` followed by the section and subsection numbers
with two digits each, so that `I0407` refers to Section 4.7.

The file `tests/cases.txt` of the reference implementation contains at least one accepted and one rejected example
for every rule. A disagreement between this document, the examples, and the implementation is a defect.

### 2.3.  Notation

Grammar is written in ABNF [RFC5234]. In type rules, "`A` fits `B`" means that `A` can be used as `B`.

## 3.  Text and Syntax

### 3.1.  Characters

A source file MUST be UTF-8 [RFC3629] text; a leading byte order mark is ignored. A line break is LF or CR LF.
Spaces, tabs, line breaks, and comments separate tokens and have no other meaning, except as described in Section
3.4. A comment extends from `//` to the end of the line. Outside strings and comments, only the ASCII characters
that the tokens of Section 3.2 use can appear.

### 3.2.  Tokens

Text is split from left to right, and the longest token is taken.

```abnf
name        = lower *( lower / DIGIT / "_" ) ; a value name or a label
up-name     = upper *( ALPHA / DIGIT )    ; a type parameter or an alias
ignored     = "_" name                    ; a name that is bound and not referred to, Section 3.10
nominal     = "#" up-name                 ; a nominal type and its constructor
type-name   = up-name / nominal
wildcard    = "_"
int         = 1*DIGIT
float       = 1*DIGIT "." 1*DIGIT [ %x65 [ "-" ] 1*DIGIT ]
word        = ALPHA / DIGIT / "_"
lower       = %x61-7A
upper       = %x41-5A
symbol      = "=" / ":" / ";" / "," / "." / ".." / "->" / "<-" / "?" / "|" / "|>"
            / "&" / "@" / "`" / "~" / "(" / ")" / "{" / "}" / "[" / "]"
            / "+" / "-" / "*" / "/" / "%" / "<" / "<=" / ">" / ">="
            / "==" / "!=" / "&&" / "||" / "<>"
```

Value names and labels have no uppercase letters, such as `parse_json`. Type names are written in Pascal case, such as
`ParseError`. An `ignored` token is written only where a pattern or a list of services binds a name. An uppercase letter
MUST follow `#`, which is part of the name: `#A` and `A` are different names. The largest integer literal is 2^63 - 1,
or 2^63 right after a `-` that negates it. A float literal takes the nearest IEEE 754 binary64 value; a value out of
range is an error. A letter, digit, or `_` MUST NOT immediately follow a number. The digits after `.` are always an
integer, so `t.0.1` is `(t.0).1`.

There are no keywords.

### 3.3.  Strings

A string extends from `"` to the next `"` and MUST NOT cross a line. The only escape sequences are `\n`, `\t`, `\r`,
`\"`, `\\`, and `\u{H}`, where `H` is 1 to 6 hexadecimal digits that denote a Unicode code point. A string is a sequence
of UTF-16 code units (Section 4.1), so the code points of surrogates can be written, each of which is one unit.

```abnf
string      = DQUOTE *( plain / escape ) DQUOTE
plain       = %x20-21 / %x23-5B / %x5D-10FFFF / HTAB
escape      = "\" ( %x6E / %x74 / %x72 / DQUOTE / "\" / ( %x75 "{" 1*6HEXDIG "}" ) )
```

### 3.4.  Statement Separators

Statements are separated by `;`. A `;` is inserted between two adjacent tokens `a` and `b` that have a line break
between them when all of the following hold:

- the innermost bracket around them is `{`, or there is none;
- `a` is a name, a type name, `_`, a number, a string, `)`, `]`, or `}`;
- `b` is not one of `= : ; , . .. -> <- ? | |> & ) } ] + - * / % < <= > >= == != && || <>`.

Therefore a line that starts with an operator continues the previous line, and a line that starts with `(` or `{`
starts a new statement. The `{` of a function body MUST be on the same line as what precedes it.

### 3.5.  Grammar

The grammar applies to the token sequence that results from Section 3.4. A rule written as `list-of-x` stands for
`[ x *( "," x ) [ "," ] ]`. Brackets MUST match. The complete grammar is collected in Appendix A.

```abnf
file        = statements                       ; Section 3.12
statements  = *";" [ statement *( 1*";" statement ) *";" ]
statement   = type-def / binding / expression  ; at the top level, an expression is an invocation, Section 7.1
type-def    = type-name "=" type
binding     = pattern "=" expression
block       = "{" statements "}"

expression  = pipe *( "<-" postfix )
pipe        = or *( "|>" postfix )
or          = and *( "||" and )
and         = comparison *( "&&" comparison )
comparison  = concat [ compare-op concat ]     ; comparisons do not chain
compare-op  = "==" / "!=" / "<" / "<=" / ">" / ">="
concat      = sum *( "<>" sum )
sum         = product *( ( "+" / "-" ) product )
product     = negation *( ( "*" / "/" / "%" ) negation )
negation    = "-" negation / postfix
postfix     = primary *( set / function-arguments / "." ( name / int ) )
primary     = int / float / string / name / type-name / set / block / function
            / invocation / "`" primary / "~" postfix
invocation  = "@" [ name "." ] name [ function-arguments ] set
set         = "(" list-of-item ")"
item        = expression / name "=" expression / ".." expression
function    = [ type-params ] branch *( "&" branch )
type-params = "[" up-name *( "," up-name ) [ "," ] "]"
type-arguments = "[" list-of-type "]"       ; at least one
function-arguments = "[" list-of-function-argument "]"
function-argument  = type / "_"
branch      = "(" list-of-pattern-item [ "?" expression ] ")"
              [ "<-" "(" list-of-service ")" ] [ "->" result-type ] block
service     = ( name / ignored / "_" ) ":" type
```

A line break MUST NOT precede the `(` of `set` or the `[` of `function-arguments` in `postfix`.

`-` before a number literal makes a negative literal, so `-1` is a literal as `1` is.

### 3.6.  Functions and Sets

At a `(` in primary position, find the matching `)`. If `<-` and a parenthesized group follow it, skip them. If the
next token is `{` or `->`, the `(` starts a function; otherwise it starts a set. In a type, a `(` starts a function
type when `->` or `<-` follows the matching `)`.

### 3.7.  Kinds of Statement

The kind of a statement is decided in this order:

1. A statement that starts with a type name followed by `=` is a type definition.
2. If a pattern can be read from the start and `=` immediately follows, the statement is a binding. A statement
   that starts with `name :` or `_ :` is always a binding.
3. Anything else is an expression.

Therefore a constructor that takes nothing is written with parentheses in a pattern: `#None()`.

### 3.8.  Sets

A **set** is the one compound value that has syntax. It holds values at keys. A key is a position 0, 1, 2, ... or a
label, and a set can have both. A label MUST NOT repeat. This applies to sets, patterns, and types alike. `()` is the
empty set. `(e)` is a set with one position and is not equal to `e`; `{ e }` groups.

Items are placed from left to right: `e` takes the next position; `k = e` takes the label `k`; `..e` adds all keys
of `e`, or the elements of an array, and positions continue counting. A later label overrides the same label from
`..`. A position counts the items without a label before it, so `(a, k = b, c)` has the positions 0 and 1 and the
label `k`.

In a pattern, an item that starts with `..` takes what the other items leave, as the reverse of `..` in a set:

- `..x` binds the other positions as a set, counted from 0 again. Only items with a label, and `.. = y`, can follow it.
  `..x : T` states the type of each value that it takes.
- `.. = x` binds the other labels as a set, and MUST be the last item. `.. = x : T` states the type of each value.
- `..` alone ignores the other keys. It MUST be the last item, and cannot stand beside the other two.

Each of them can be used once. A type says the same of a set: `..T`, `.. = T`, and `..` (Section 4.1). A spelling mistake in a
label is an error unless a pattern says that it takes other labels:

```
info = (message : String, .. = fields : Any) { message <> " " <> show(fields) }
name_of = (thing : (name = String, ..)) { thing.name }

all = () { (info("connected", user = 3, path = "/books"), name_of((name = "Ada", age = 36))) }
```

A call passes its items as one set. A function therefore takes positions and labels together and as many
positions as a caller gives, and it can pass them on:

```
join = (..parts : String, separator = between : String = ", ") { arrays.of(..parts) |> strings.join(between) }
both = () { (join("a", "b"), join("a", "b", separator = "-")) }
```

A set pattern also takes a value by the name of a position, and can have defaults (Section 4.16).

An **array** is not a set. It holds values in order, which are read by an index that the program computes, and it has
no syntax of its own: `arrays.of(1, 2, 3)` of the module `std/collections/arrays` makes one.

### 3.9.  Shorthand

These forms have no meaning of their own. Each MUST behave as the form on the right. `#True` and the other names on
the right denote the predefined ones of Section 4.15, regardless of definitions with the same name.

| Form | Equals |
|---|---|
| `a + b` and other binary operators | a call of the operator with `(a, b)` |
| `-a` | a call of negation with `(a)` |
| `a && b` | `a \|> (#True()) { b } & (#False()) { #False() }` |
| `a \|\| b` | `a \|> (#True()) { #True() } & (#False()) { b }` |
| `a \|> f(b, ...)` | `f(a, b, ...)` |
| `a \|> f`, where `f` does not end with a call | `f(a)` |

After expansion there are nine kinds of expression: literal, name, set, call, function, block, key access,
provision (`e <- s`), and type arguments (`f[T]`). Section 6.4 adds the methods that foreign regions export.

### 3.10.  Names

A name defined in a block is visible in the whole block, including inner blocks; a file is a block, and a module sees
only its own names and the names that it imports (Section 3.14). An inner
definition hides an outer one with the same name. The predefined names are outermost. Values and types have
separate names. The definition of a nominal type (Section 4.2) also defines a value with the same name, its constructor.

The names in the patterns and services of a branch are visible in the guard and block of that branch. The type
parameters of a function are visible in the whole function.

Defining a name twice in one block or one branch is an error. Using an undefined name is an error.

A name that a pattern or a list of services of a branch binds, and a name that a block other than the top level of a
file binds, MUST be mentioned; a name that a macro receives and drops counts as mentioned. A name that starts with `_`
says that the value is not used: it binds nothing, and it MUST NOT be referred to. As a parameter or a label, `_x` is
the name `x`, so a caller passes it by that name, and two parameters `x` and `_x` of one branch are one name defined
twice. A service that a branch lists only to require it is written `_`, as in `<- (_ : #Files)`. Section 3.14 states
the same requirement for imports and for the top level of a module.

### 3.11.  Order

The statements of a block are evaluated in order. A binding whose right side is written as a function, as in
`x = function` or `x : T = function`, is a **function definition**.

A statement uses the names that it mentions, and also, transitively, the names that the bodies of the function
definitions among them mention. Every used name that is not a function definition MUST have been computed by an
earlier statement. Therefore only functions can refer to themselves.

### 3.12.  Block Values

The last statement of a block MUST be an expression, which is the value of the block. The top level of a file
contains only definitions and invocations that give definitions (Section 7.1), such as the regions of the file (Section 7.4).

### 3.13.  Modules

A **package** is a named set of source files. Each file is a **module**, whose path is the name of its package, then
the path of the file under the source directory of the package without the extension, with `/` between the parts.
A module can import modules of its own package and of the packages that its package depends on. Modules MUST NOT
import one another in a circle. A module is evaluated after the modules that it imports. The entry point (Section
5.1) is in the module `main` of the package of the program.

A program that is one file is a module without a path. It can import modules of the standard library, and its exports
have no effect.

### 3.14.  Imports and Exports

A module can start with a group of imports, and then a group of exports. A group in `( )` that `=` follows is a
binding instead. An item of the imports group contains a module path.

```abnf
module      = [ imports ] [ exports ] statements
imports     = "(" list-of-import ")"
import      = [ name "=" ] [ "(" list-of-imported ")" "=" ] module-path
imported    = name / type-name
module-path = name 1*( "/" name )
exports     = "(" list-of-export ")"
export      = name / type-name [ "(" ".." ")" ]
```

An import names the module by the last part of its path, or by the name before `=`. In `(a, #B) = path`, the
exported names `a` and `#B` can also be used without the module name. A qualified name `m.x` denotes the export `x`
of the module named `m`, as a value, as a type, or as a constructor in a pattern. Where `m` is also the name of a value,
`m.x` is a key of that value (Section 4.13), but `m.T` and `m.#T` still belong to the module.

A module can export a name that it imports in `( )`, as if it defined the name itself. Such a name denotes what it
denotes in the module that it comes from, so a type that two modules export is one type. `#T(..)` exports the
constructor again, and is an error if the module cannot use the constructor. A module can therefore consist of
several: `src/prices.i` is the module that others import, `src/prices/` has its parts, which export all that the
package itself uses, and `prices` exports from them only what is meant for others.

A module MUST use or export every name that it imports. A module of a package, unlike a program that is one file, MUST
also use every name that it defines at the top level and does not export. A definition is used when it is reached from
an export, from `main` in the module of the entry point, from a region, or from a definition that binds no name,
such as `_ = expression`.

A top-level name that is not exported can only be used in its module. `#T` exports the nominal type, and `#T(..)` also
its constructor. A module that does not export the constructor of a nominal type keeps the keys of its values to itself:
other modules can name the type and pass its values on, but cannot construct them, match them with the constructor, read
a key (`value.k`), or spread them (`..value`). The module can therefore change what is in such a value, and every value
of the type was made by it. Exporting a name twice is an error, and so is importing a name that the module does not
export.

The **standard library** is the package `std`, which every package depends on; a package cannot have that name. A
module of a program also imports what the module `std/prelude` imports, as if it wrote these imports, with two
differences: an item that the module defines or imports itself is not imported, and nothing is imported that the module
does not mention. A definition in a module therefore hides a name of the library.

## 4.  Types

### 4.1.  A Type Is a Set of Values

| Type | Values |
|---|---|
| `Int`, `Float`, `String` | 64-bit integers; binary64 numbers; .NET strings |
| a literal, such as `"GET"`, `0`, or `-2.5` | that value and no other |
| `(T0, T1)`, `(k = T)` | sets with exactly these keys, each value in the corresponding type |
| `(..T)`, `(T0, ..T, k = U)` | sets with the written keys and any number of further positions, each value of which is in `T` |
| `(.. = T)`, `(T0, k = U, .. = T)` | sets with the written keys and any number of other labels, each value of which is in `T` |
| `(..)`, `(T0, k = U, ..)` | sets with the written keys and any others |
| `C(...)`, where `C` is a constructor | sets made by `C`, within the definition of `C` |
| `Array[T]` | arrays whose elements are all in `T`, including the empty array |
| function type | see Section 4.5 |
| `A \| B` | the values that are in `A` or in `B` |
| `A & B` | the values that are in `A` and in `B` |
| `A - B` | the values that are in `A` and not in `B` |
| `Data` | the values without functions and .NET objects: `Int`, `Float`, `String`, `Bytes` of `std/data/bytes`, and sets and arrays with an element of `Data` at each key |
| `Any` | every value |
| `Never` | none |
| type parameter | unknown values |

`Any` is the universal set and `Never` the empty set of this algebra: every type fits `Any`, and `Never` fits every
type. A value of which only `Any` is known can be stored, passed, and shown. Before anything else can be done with it, a
pattern has to say what it is (Section 4.8). Inference never widens a type to `Any`; it is written.

`Data` is what can be compared (Section 4.15), because nothing can say whether two functions are equal. A type of any program
fits it if its values have no functions, such as `#Map[String, Int]`. A type parameter does not, as it can stand for functions:
`A & Data` has the values of `A` that are data.

A literal is a type as well as a value: the set that holds only it. `Int`, `Float`, and `String` hold the values of
all literals of their kind, so `"GET"` fits `String`, and `"GET" | "POST"` is the set of two strings. `"a" | String`
is `String`.

If the type at some key is empty, the whole set type is empty. `(..Never)` and `(.. = Never)` are `()`. Values of recursive types are finite; a recursive
type that cannot produce a value is empty.

`&` and `-` are read from left to right, before `|`: `A | B & C - D` is `A | { { B & C } - D }`. A set type without `..` has
exactly the keys that it writes, so `(a = Int) & (b = Int)` holds no set, and `(a = Int, ..) & (b = Int, ..)` holds those with
both keys. An intersection or a difference that is written and has no values is an error; the type without values is
`Never`.

```
NonZero = Int - 0
Weekend = Day & { "saturday" | "sunday" }
present = [A](value : A - #None) -> A { value }
least = [A](first : A & Data, second : A & Data) -> A { @if(compare(first, second) <= 0, first, second) }
```

When types are combined, empty members and members that fit another member are removed, two plain set types with the
same keys that differ at only one key are merged, and `A - B | B` is `A | B`. An intersection or a difference of sets is
written as sets: `(Int, Bool) - (0, #True)` is `(Int - 0, Bool) | (0, #False)`. This does not change the set of values.

### 4.2.  Type Definitions

A definition `N = T` gives the type `T` the name `N`. A name and what it stands for are the same, wherever either is
written. The name decides whether the definition also creates a type:

- If `N` starts with `#`, it defines a **nominal type** and a constructor of the same name. `T` MUST be a set type,
  possibly with type parameters. The constructor of `#N = [A, ...] set` is a function `[A, ...] set -> #N[A, ...]`.
  Types from different definitions have no common value.
- Otherwise it defines an **alias**, identical to `T`, also when `T` is a set type.

```
#Meter = (Int)            // a nominal type and its constructor
Point = (Float, Float)    // an alias
Shape = #Circle | #Square // an alias of a union
Pair = [A](A, A)          // a generic type: 'Pair[Int]' is '(Int, Int)'
Id = [A](A) -> A          // the type of a generic function; 'Id[Int]' is '(Int) -> Int'
```

A type can have **type parameters**, written before it: `[A, B] T`. Type arguments after the type or after its name,
as in `Pair[Int]` and `{ [A](A, A) }[Int]`, put types in their places, and their number MUST match. Without
arguments, a type with parameters MUST be a function type: it is the type of a generic function, whose parameters
each use determines.

A type can refer to itself, with two restrictions: an alias MUST NOT refer to itself without passing through a set,
an array, or a function, also not in an intersection or a difference; and within a group of mutually referring definitions, each argument of a reference into the
group MUST be either exactly a parameter of the current definition or contain none of its parameters. An argument for
a parameter that is used in `..N` is exactly a parameter if it is `(..N)`, where `N` is at the same place in the
current definition. A reference that passes through the argument of another alias has not passed through anything.

A definition inside a function can use the type parameters of the function; the type that it names then differs from
one use of the function to another. A nominal definition that uses them takes them as parameters that the function
supplies: its constructor does not determine them, and values from two uses of the function are told apart by what
they hold, as values of any generic type are.

```abnf
type          = [ type-params ] ( function-type *( "&" function-type ) / union )
result-type   = [ type-params ] ( function-type / union )
function-type = input-type [ "<-" "(" list-of-need ")" ] "->" ( function-type / union )
input-type    = "(" list-of-input-item ")"
input-item    = [ name ":" / name "=" ] type [ "=" "_" ] / ".." [ type / "=" type ]
need          = type / ".." up-name
union         = part *( "|" part )
part          = single *( ( "&" / "-" ) single )
single        = type-name [ type-arguments ] / dot-net-type / literal / set-type / "{" type "}" [ type-arguments ]
              / "~" postfix                            ; in a template, Section 7.2
dot-net-type  = upper *word 1*( "." 1*word )
set-type      = "(" list-of-type-item ")"
type-item     = type / name "=" type / ".." [ type / "=" type ]
```

A set type has at most one `..`, and only items with a label follow it. The set type of a nominal type has none.
In what follows the `->` of a function type, `&` starts the next branch, so an intersection is written in `{ }` there.
In a type, `{ }` only groups. A line break MUST NOT precede the `[` of `type-arguments`.

### 4.3.  Fits

`A` **fits** `B` when every value of `A` is a value of `B`: when `A - B` has no values. Two types are **separable** when
they have no common value: when `A & B` has none. So there is one question, whether some value is in all of the types
*P* and in none of the types *N*.

1. Names stand for their types. One member of each union of *P* is tried after the other, and each member of a union of *N*
   is a type of *N*. For `A & B` in *P*, both are in *P*, and for `A - B`, `A` is in *P* and `B` in *N*. A value is outside
   of `A & B` when it is outside of `A` or of `B`, and outside of `A - B` when it is outside of `A` or in `B`; each way is
   tried.
2. There is no value if two members of *P* are separable by Section 4.4, or if `Any` or a member of *P* is in *N*.
3. Otherwise the members of *P* are of one kind. `Any`, type parameters, and .NET types beside them are left out: what else
   their values are is not known, so if nothing remains, there is a value. So it is if only `Data` remains, as no list of types
   has the sets of every constructor. `Data` beside a member of another kind, or in *N*, stands for the values of that kind
   whose parts are data: for all numbers and strings, for `Array[Data]`, for the sets of a constructor with `Data` at each key,
   for `(..Data, .. = Data)`, and for no function.
   - `Int`, `Float`, `String`: there is a value. No number of literals exhausts them.
   - A literal type: there is a value, unless its base type is in *N*.
   - `Array[T]`: there is a value, unless *N* has an `Array[U]` such that no value is in all of the `T` and not in `U`.
   - Functions: there is a value, unless one of them, or their branches together, fits a function type of *N* by Section
     4.5.
   - Sets with the same keys: there is a value if at each key some value is in all of the types at that key, and the sets
     of *N* do not take all of these sets away. A set is outside of a set type when its value at some key is, so each set
     type of *N* with the same constructor and keys is tried at each key.
   - Sets with `..`: let `n` be the largest number of positions that one of the types writes. For each number of positions up
     to `n`, the types are compared at these positions and at every label that one of them writes. If no type of *P* writes
     a label, a set can also do without it, and it is then outside of a type that writes it. A set can have one more
     position or label with any value that the types of *P* allow there, so a type of *N* counts only if it allows all of
     them.

When the same question arises again while it is being answered, the answer to it is no. Values are finite, so if there is
a value, there is one that does not contain another value that answers the question.

### 4.4.  Separable

Two members are **separable** when they certainly have no common value:

- Literal types of different values are separable, and a literal type is separable from the other base types.
- `Any` and a type parameter are not separable from any member. Two functions, two arrays, or two .NET types are not
  separable.
- `Data` is separable from functions, and from a .NET type that is not that of `Bytes` and can hold no value of `Data`.
- A .NET type is not separable from an i type whose values it can hold. Every value of i is a .NET object
  (Section 6.2), so `System.Object` holds every value, and `System.IComparable` holds numbers and strings.
- Sets and constructors are separable if their constructors differ, if one writes a key that the other does not allow, or
  if their types at a key that both write or allow are separable.
- Other members of different kinds are separable.

### 4.5.  Functions

A function type consists of one or more branches `input <- needs -> output`, all of which hold. To **apply** `f` to
an input `Q`:

1. If `Q` is empty, the output is `Never` and there are no needs.
2. If `f` has type parameters, they are first determined from `Q` by Section 4.10.
3. `Q` MUST fit the union of the inputs of the branches, each of which takes `Q` by its own names and defaults
   (Section 4.16).
4. The output is the union of the outputs of the branches that are not separable from `Q`, and the needs are their
   needs combined (Section 4.6).

A function `f` fits a function type `g` when, for every branch `Q <- N -> R` of `g`, applying `f` to `Q` yields an
output that fits `R` and needs that do not exceed `N`. The type parameters of `g` are treated as unknown types.
Thus inputs compare in reverse and outputs compare forward; this is not an additional rule.

For a call `f(...)`, every non-empty member of the type of `f` MUST be a function that can be applied to the set of
the arguments; the results are combined. Branches with equal needs and output can be merged by uniting their inputs.

### 4.6.  Needs

A **need** is a set of services plus any number of `..N`. A service is a value of a constructed type; services are
distinguished by constructor, and there is at most one of each.

- **Combining.** When both sides have the same service, both MUST be satisfied: sets are combined key by key, and
  functions combine their branches. An empty combination is an error. Thus `#Fail[A]` and `#Fail[B]` combine into
  `#Fail[A | B]`.
- **Not exceeding.** `N` does not exceed `M` when `M` has every service of `N`, the one in `M` fits the one in `N`,
  and every `..X` of `N` is in `M`. A `#Fail[Never]` in `N` need not be in `M`, because there is no value to raise, so
  nobody has to answer it. A need that is written in a type stays: `(..K, #Fail[Never])` excludes every other failure.
- A type parameter is used either as a type or in `..N`, not both. A type definition can have a parameter that is
  used in `..N`, in the function types that it holds. The argument for such a parameter is written like the needs of a
  function, such as `(#Timer)`, `()`, or `(..M, #Fail[String], ..K)`. A list with `..` in another place than a set
  type allows (Section 3.8) is not a type.
- When a generic function receives a function that needs `(C, ..N)`, `N` does not contain `C`: `N` is what remains for
  others to provide. This holds for every use of `N` in the function: when parameters are determined, the needs placed
  into `N` MUST NOT contain `C`, or an `..X` that may contain `C`.
- In the needs of the generic function itself, and of a function that it returns, `(C, ..N)` is `C` combined with
  whatever is placed into `N`.
- Naming a function type changes neither.

The needs of an expression are the needs of the parts that it evaluates, combined. Writing a function needs
nothing; the needs of its body plus the services that it lists become the needs of the branch.

### 4.7.  Branches and Removal

A pattern `p` **matches** a set of values:

| `p` | Values |
|---|---|
| name, `_` | all |
| literal | its value |
| `x : U`, `_ : U` | those of `U` |
| `C(...)`, `(...)` | the sets with this constructor and these keys, each value of which its subpattern matches |

In this table, `..x : U` and `.. = x : U` stand for `x : U` at each position or label that they take, and `..` allows any key
that it takes.
**Removing** `p` from a type `T` leaves the difference of `T` and this set (Section 4.1).

```abnf
pattern       = ( name / ignored / "_" ) [ ":" type ] / literal
              / "~" postfix                            ; in a template, Section 7.2
              / type-name "(" pattern-items ")" / "(" pattern-items ")"
literal       = string / [ "-" ] int / [ "-" ] float
pattern-items = list-of-pattern-item
pattern-item  = subpattern [ "=" expression ] / ".." [ [ "=" ] ( name / ignored / "_" ) [ ":" type ] ]
subpattern    = [ name "=" ] pattern
```

When the input type `T` is known, starting with the first branch:

1. If the branch matches no value of the remaining type and `T` is not empty, the branch is unreachable, which is an
   error.
2. The names are given their types by Section 4.8, and the guard and the block are checked. A guard MUST fit
   `Bool`.
3. The pattern of a branch without a guard is removed from the remaining type.

The type that remains at the end MUST be empty. The output of the function is the union of the outputs of the
branches, and their needs are combined. A binding `p = e` is checked as if it had one branch.

### 4.8.  Names in Patterns

When pattern `p` matches type `T`, its names receive these types:

- `x`: `T`, which is what earlier branches leave: in `(0) { ... } & (n) { ... }` for an `Int`, `n` is `Int - 0`.
- `x : U`: `U`, but if `U` is not testable, every member of `T` MUST fit `U` or be separable from it; otherwise the two
  cannot be told apart at run time.
- `C(...)`, `(...)`: take the members of `T` that may match, place their keys by Section 4.16, and match each
  subpattern against the union of their types at its key.
- `..x`: the set of the positions that it takes. `..x : U`: `(..U)`, and each of those values MUST fit `U` or be
  separable from it, unless `U` is testable, as above. `.. = x` and `.. = x : U`: the same for labels, with `(.. = U)`.

A type is **testable** when a value alone shows whether it is in the type: `Int`, `Float`, `String`, a literal type,
`Any`, `Data`, a .NET type, `Array[U]` with a testable `U`, sets with testable types at their keys, and a union, an intersection,
or a difference of testable types. A type of a constructor `C` is testable if, at each key, the type holds everything that `C` can put there, or is testable.
Functions and type parameters are not testable. The test of an array reads its elements, and that of `Data` the whole value.

A pattern `C(...)` or `(...)` also matches a member `Any`, as the set that it describes. Its keys then have the type
`Any`; the keys of `C(...)` have the types of the definition of `C` with `Any` for each type parameter. A key whose
type has a parameter in a function type has the type `Any`, because nothing is known about what such a function
accepts. The same holds for a member `Data`, where the types of the keys are those that are left with `& Data`.

The keys of `C(...)` MUST take those of the definition of `C` by Section 4.16; with `..`, some can be omitted. `..x` and
`.. = x` cannot be used in it. When `T` has a type
parameter member, `C(...)` and `(...)` MUST NOT bind names, because a value of a type parameter cannot be
inspected.

### 4.9.  Where Types Come From

The input type of a function is determined in this order:

1. **From outside.** The expected type has exactly one function type whose inputs contain no undetermined type
   parameter, and the function has no type parameters. The branches are then checked against each expected input by
   Section 4.7.
2. **From inside.** Each branch looks only at its pattern: a written type; the literal type of a literal; sets and
   constructors built from their subpatterns, using the parts of the constructor definition that contain no type
   parameter when a subpattern has no written type; `..x` and `.. = x` need a written type, and `..` allows any values.
   Section 4.12 yields the function type.
3. Otherwise it is an error.

A literal expression has its literal type, also when a name stands for it: after `method = "GET"`, `method` has
the type `"GET"`. Operators and functions give the types that they declare, so `1 + 1` is an `Int`.

The expectation comes from a type written on a binding or result, from the position of an argument in a call
(Section 4.10), and, for a direct call of a function written in place, from the type of the argument itself. It
passes inward: a block gives it to its last statement, a function to the blocks of its branches, a set to
its items, and `e <- s` to `e`. The expectation is used only for this purpose and changes no other type.

### 4.10.  Determining Type Parameters

The arguments are "placed into" the input type, and each type parameter records what it receives. To make `a` fit
`b`:

| Case | Action |
|---|---|
| `b` is an undetermined parameter | it receives `a`; multiple receipts are united |
| `b` is `A & T` or `A - T`, and `A` is an undetermined parameter | `A` receives `a` |
| `a` is an undetermined parameter | record that it cannot exceed `b` |
| neither contains an undetermined parameter | nothing |
| otherwise | for each member of `a`, find a member of `b` of the same kind (same constructor and keys, or both arrays or functions, where sets are of one kind if each allows the keys that the other writes), and repeat on the parts; function inputs go in reverse. If there is none, place the member into the undetermined parameter in `b`; more than one such parameter is an error |

Needs work the same way: corresponding services go in reverse, and the excess goes into `..N`. When `a` is a
function with type parameters, it is first applied to the input of `b`. When it has several branches, only those that
take what the parameters of that input have received are placed, where a parameter that has received nothing can be
anything. What they yield counts as received, so they are asked again until no further branch takes it; if no branch
takes it, all of them are placed. So the `step` of `fold(integers, 0, math.max)` yields only integers.

The value of a parameter is what it received; otherwise, the recorded bound that fits all other bounds, and it is
an error if there is none; otherwise `Never` or the empty need. The result is then checked by Section 4.5, so a
wrong choice causes an error and never an unsound acceptance.

**State.** A parameter is **state** when functions among the inputs both receive values of it and return them, as the
step of `fold` does, or the `get` and `put` of a service. A literal that starts a state does not fix it: the parameter
can take the base type of each literal that stands alone in what it received, so that a count that starts at `0` is an
`Int`, and `A` for `A - B`. It takes it when a written type bounds the parameter and holds the base type, and when the arguments that are
checked again by Section 4.11 fail with the literal type. Otherwise the literal type is kept, so
`fold(turns, "red", change)` with a `change` that answers only `"red"` and `"green"` has the type `"red" | "green"`.

**Written type arguments.** `f[T, ...]` is the generic function `f` with `T, ...` for its type parameters, in the
order in which they are declared. The function can be written in place. All declared parameters MUST be given, each
as a type, or, for a parameter that is used in `..N`, like a list of needs, or as `_`, which leaves the parameter to
be determined, as in `arrays.map[_, String](...)`. `_` is written only in the type arguments of a function. A function that a region exports can have
a parameter that no code declares (Section 6.4); it stays generic.

**Order of checking arguments** (the evaluation order remains the written order): first the `..e` items, then the
other items from left to right. When only one branch of the function matches the keys and is not separable from the
known items, that branch gives each item its expectation. An item that fails by Section 4.9 while its expectation
contains an undetermined parameter is set aside. Finally, the items set aside are checked repeatedly by Section
4.11, each time with the parameters known so far. A type parameter in the expectation of an item that was not set aside
counts as known: if it received nothing, it is `Never`, such as the failures of a function that never fails.

### 4.11.  Repeated Inference

Two cases require inference that repeats from smaller to larger types: a group of mutually referring function
definitions without written types, and the items set aside by Section 4.10.

- A function definition starts with its input from inside by Section 4.9, no needs, and as the output of each branch
  what the branch writes after `->`, or `Never`. Each round checks the whole group again with the types of the
  previous round.
- Inference stops when the new result does not exceed the previous one.
- At most twice as many rounds as the number of names (or type parameters) plus 2 are performed. In the second half
  of them, literal types stand for their base types. If inference has not stopped then, it is an error.

Unreachable branches are not reported during the rounds; a full check follows the last round.

### 4.12.  Function Types, Written Types, and Statements

**The function type from inside.** Branch `j` has an input `Sj` from its pattern. The part `Cj` that it is certain
to handle is `Sj`, or `Never` if the branch has a guard. If `Cj` is not empty, there is a branch `Cj -> R`, where `R`
is the union of the outputs of branches 1 to `j` whose `S` is not separable from `Cj`; needs are combined the same
way. A branch of the type that another one covers, in its input, output, and needs, is left out. Branch `j` is
unreachable (Section 4.7) if `Sj` fits the union of the preceding `C`s. A function type with no branch is an error by
Section 4.7.

**Written types.** In `x : T = e`, `e` MUST fit `T`. When a branch writes `-> R`, the block MUST fit `R`.
Afterwards the type is the written one.

**Statements.** An expression that is not last in a block MUST fit `()`.

### 4.13.  Key Access and Sets

For `e.k`, every non-empty member of `e` MUST be a set or a constructed value that is certain to have the key `k`; the
result is the union of the types at that key.

The type of a set is assembled from its items by Section 3.8. Every non-empty member of `..e` MUST be a set, a
constructed value, or an array; with several members, each is assembled separately and the results are united. An
array and a set with further positions add a number of positions that is not known. The positions after them are not
known either, so their values are further positions too, and the type is `(..T)` with all of them in `T`, together
with the positions before and the labels. If `e` can have labels that are not known, so can the result, and each of them can
override a label before `..e`, whose type is united with theirs.

### 4.14.  Providing Services

In `e <- s`, `s` MUST be a positional set whose every element is a distinct constructed type; these are the services
provided.

- A service that `e` needs MUST be fitted by the provided one, and is then removed from the needs. Providing a
  service that `e` does not need is not an error.
- If the needs of `e` contain `..N`, a provided `C` that is not certain to be absent from `N` (Section 4.6) MUST be in
  the needs, and its definition MUST NOT have type parameters: `N` can hold the same service with other type arguments,
  such as `#Fail[B]` beside `#Fail[A]`, which the provided one would not answer.
- The type of the result is the type of `e`; its needs are the remaining ones combined with those of `s`.

The top-level definitions of a file MUST NOT have needs.

### 4.15.  Predefined Names

The predefined types are `Int`, `Float`, `String`, `Array`, `Data`, `Any`, and `Never`.

```
#True = ()
#False = ()
Bool = #True | #False
#Fail = [E](raise = (E) -> Never)
#Syntax = (String, String, Array[#Syntax])                      see Section 7.2
#Foreign = ()                                                   see Section 6.4
#Compiler = (parse = (text : String, line : Int, column : Int) -> #Syntax,
             at = (syntax : #Syntax, line : Int, column : Int) -> #Syntax,
             compile = (language : String, options : String, text : String) -> #Syntax)    see Section 7.1

+ - * / %    : (Int, Int) -> Int & (Float, Float) -> Float
negation     : (Int) -> Int & (Float) -> Float
< <= > >=    : (Int, Int) -> Bool & (Float, Float) -> Bool
== !=        : (Data, Any) -> Bool & (Any, Data) -> Bool
<>           : (String, String) -> String
panic        : (String) -> Never
```

At least one operand of `==` and `!=` is data, so that no two functions are compared: a function is never equal to data. The
two operands MUST NOT be separable (Section 4.4). Values that can have no common value are never
equal, so such a comparison is a mistake, such as `(n % 2) == 0`, which compares a set that holds an integer with an
integer. `( )` makes a set; `{ }` groups.

A program MUST NOT use the constructor of `#Foreign` or `#Compiler`: only the host has the one (Section 5.1), and only the
compiler the other.

Everything else is in the standard library
(Section 3.14), which is written in i and in foreign regions.

### 4.16.  Names and Defaults

A name that a set pattern binds at a position is also the **name of that position**: a set can give the value by a
label with that name. A name with a type can have a **default**:

```
connect = (host : String, port : Int = 80, secure : Bool = port == 443) { (host, port, secure) }

all = () {
	a = connect("example.com")                    // ("example.com", 80, #False())
	b = connect(port = 443, host = "example.com") // ("example.com", 443, #True())
	(x, y) = (y = 2, x = 1)                       // x is 1, and y is 2
	(a, b, x, y)
}
```

A set pattern takes a set as follows:

1. An element with a label goes to the item with that label, or else to the position that has that name.
2. The elements at positions fill, in order, the positions that are left.
3. Every item that receives nothing MUST have a default. An element that no item receives needs `..` (Section 3.8).

A constructor pattern takes a constructed value in the same way, so `#Point(x, y)` matches a value of
`#Point = (x = Float, y = Float)`.

**Names belong to the function.** The name of a position of a function is the name that its branches bind there, so
which branch a call reaches does not depend on how the call gives its arguments: with
`fact = (0) { 1 } & (n : Int) { n * fact(n - 1) }`, the call `fact(n = 0)` reaches the first branch. If two branches
bind different names at a position, or one name is bound at two positions, such a position has no name. With `.. = x`, no
position has one: `x` takes every label that the pattern does not write, so `info("a", message = 1)` gives `info` a text and
a label, whatever `info` calls the text.

**Defaults.** A default is written `name : T = e` or `label = name : T = e`. `e` MUST fit `T`, and can use the names
that the pattern binds before it and the services of the branch. It is computed only if the set has no value for the item, after all of the pattern
has matched, from left to right. What it needs, the branch needs. A constructor pattern has no defaults, because a
constructed value has every key.

**Function types.** The input of a function type shows the names, and marks with `= _` what can be left out:
`(host : String, port : Int = _) -> String`. A name or `= _` is written only in the input of a function type, and
`= _` only after a type that has a name or a label.

A function fits a function type when it can be applied to its input and offers every name and every `= _` that the
input has. A function with names therefore fits a type without them, and not the other way round. A written type on a
definition promises its names: each MUST be one that a branch binds at that position, and each key with `= _` MUST
have a default in every branch that has the key.

The names belong to the input of a function, not to the sets inside it. The type of `((key : String, n : Int)) { key }`
is `((String, Int)) -> String`, which is applied to a pair by position. A set pattern that is matched against a type
with labels takes it by name, as in `record |> ((key, n)) { key }`.

## 5.  Execution

### 5.1.  The Entry Point

If a file defines `main` at the top level, running the program evaluates the definitions in order and then calls
`run(main) <- (#Foreign())` of the module `std/host`. `run` is an ordinary function, and its parameter states what `main`
can be:

- `main` MUST be a function without parameters, not even optional ones, that returns `()` or `Int`. An `Int` result is
  the exit status, and `()` is status 0. The arguments of the program are those of the service `#Process`.
- `main` can need the services that the parameter of `run` lists, and no others. `run` provides them.

| Service | Module | Provides access to |
|---|---|---|
| `#Console` | `std/system/console` | standard input, output, and error |
| `#Files` | `std/system/files` | the file system |
| `#Clock` | `std/system/clock` | the time of day, elapsed time, and waiting |
| `#Random` | `std/system/random` | random numbers |
| `#Process` | `std/system/process` | arguments, environment variables, and the exit status |
| `#Commands` | `std/system/commands` | other programs of the computer |
| `#Log` | `std/system/log` | diagnostic messages, on standard error |
| `#Telemetry` | `std/system/telemetry` | spans and measurements, for whatever listens |
| `#Network` | `std/host` | other computers |
| `#Foreign` | predefined | whatever a function of a foreign region does and its type does not say (Section 6.4) |
| `#Fail[E]` | predefined | a failure that nothing handled: it is written to standard error, and the status is 1 |

Ctrl+C, or the signal to terminate, cancels the task of `main` (Section 5.6), so its cleanups run. The exit status is
then 130 or 143. A second signal ends the program at once.

A service is otherwise like any other (Section 4.14): a program can provide its own `#Files` to a part of itself, and
then that part does not reach the file system. This is how a program states what it does, and how it is tested.

### 5.2.  Evaluation

- The items of a set, and a called function and then its arguments, are evaluated from left to right.
- A function receives the services of its **caller**. `e <- s` evaluates `s`, then evaluates `e` with these
  services added.
- Recursion is the only form of repetition. A chain of calls in tail position, however long, MUST NOT exhaust the
  stack.
- `==` compares sets and arrays by structure. Float comparison follows IEEE 754.
- Values are immutable.

### 5.3.  Termination

A program **panics**, which means that it has a defect, when:

- `Int` arithmetic overflows, or an integer is divided by zero;
- `panic` is called;
- a .NET member throws an exception or returns null;
- an array or a string is accessed outside its range, or a function of the standard library cannot do what its
  documentation says it does;
- a continuation is misused (Section 5.4).

The program MUST then terminate with a nonzero status, and no i code can prevent it. This also holds if the panic is in
a task that nothing waits for (Section 5.6). Before the program terminates, the functions that are running are left, the
other tasks are cancelled, and the cleanups of both MUST run (Section 5.5). A failure that is raised meanwhile
MUST NOT replace the panic, and a further panic MUST be reported as well.

There are two exceptions, which let the rest of a program go on. A request whose handler panics is answered by
`std/http/server` with status 500. A test that panics has failed, unless the panic is in the argument of `panics` of
`std/testing`, which returns its message (Section 5.7).

### 5.4.  Coroutines

There is one primitive for transferring control: a one-shot coroutine. The module `std/concurrency/coroutines` defines
it as follows.

```
#Done = [A](A)
#Wait = [O, I, A](O, (I) -> Step[O, I, A])
Step = [O, I, A] #Done[A] | #Wait[O, I, A]

start : [O, I, A, N](((O) -> I) <- (..N) -> A) <- (..N) -> Step[O, I, A]
```

`start(body)` calls `body` with a function, here named `pause`.

- If `body` returns `a`, the result is `#Done(a)`.
- When `body` calls `pause(o)`, the result is `#Wait(o, resume)`. A later `resume(i)` makes that call of `pause`
  return `i`, and yields the next `Step`.
- `resume` MUST be called at most once. A second call terminates the program.
- `pause` MUST only be called while its coroutine is running, directly or inside coroutines that it started.
  Otherwise the program terminates.
- The body runs with the services that were available to `start`. Resuming needs nothing.
- An implementation SHOULD reclaim the resources of a continuation that is never resumed.

### 5.5.  Failures

```
raise : [E](E) <- (#Fail[E]) -> Never
catch : [A, E, N](() <- (..N, #Fail[E]) -> A) <- (..N) -> #Ok[A] | #Error[E]
```

`raise(e)` calls the `#Fail` service of the caller. `catch(body)` provides a `#Fail` service whose `raise` abandons
`body` and returns `#Error(e)`; if `body` returns `a`, the result is `#Ok(a)`. The behavior of `catch` MUST be that of
`start` with a `pause` that is never resumed. A `#Fail` service of a `catch` that has returned terminates the program
when it is called.

`std/concurrency/scopes` defines what happens when a function is left:

```
ensure  : [A, N, M](() <- (..N) -> A, () <- (..M) -> ()) <- (..N, ..M) -> A
run     : [A, N](() <- (..N, #Scope) -> A) <- (..N) -> A
defer   : [N](() <- (..N, #Fail[Never]) -> ()) <- (..N, #Scope) -> ()
acquire : [A, N, M](() <- (..N) -> A, (A) <- (..M, #Fail[Never]) -> ()) <- (..N, ..M, #Scope) -> A
```

- `ensure(body, cleanup)` calls `body`, then `cleanup`, and yields the result of `body`. It MUST call `cleanup` however
  `body` is left: also by a failure, by cancellation (Section 5.6), or by a panic (Section 5.3), which then continues. If
  `body` and `cleanup` both raise, the failure of `body` continues.
- `run(body)` calls `body` with a new scope. When `body` is left, however that happens, `run` calls what `defer` was given
  in this scope, the last first, and then continues as `ensure` does.
- `acquire(open, close)` calls `open`, and defers `close` with its result. Cancellation MUST NOT come between the two.
- A cleanup does not run when its function is a coroutine that is never resumed (Section 5.4).

### 5.6.  Tasks

`std/concurrency/tasks` calls functions at the same time, each as a task.

- A task runs with the services of the call that starts it.
- A task that waits, for time, input, output, a queue, or another task, MUST NOT hold a thread, so only memory bounds
  the number of tasks that wait.
- A task that computes MUST NOT keep other tasks from running.
- A task MUST NOT run longer than the call that started it. `start(body)` instead starts a task that MUST NOT run longer
  than the scope of the caller (Section 5.5): the scope cancels it and waits for it, in the same order in which it calls
  what was deferred. The result of `start` tells how the task has ended, and can cancel it. A failure of the task for
  which nothing waits when it happens MUST also be written to standard error.
- A task can be cancelled, when another one has failed or its result is not wanted. It then ends as if by a failure that
  no i code can catch: where it waits, and otherwise where a function that can come to call itself, or a loop of the
  standard library, next calls a function.
- Cancellation MUST NOT end a cleanup (Section 5.5), nor the function given to `uncancellable` of
  `std/concurrency/scopes`. It takes effect when that has returned.
- A panic of a task ends its scope, or the call that started it, at once, and continues there.
- `select(options)` of `std/concurrency/queues` runs each option as a task, and chooses the first that offers a value to
  a queue, takes one from it, or ends. It MUST cancel the others, which MUST NOT have offered or taken a value. This
  holds for what an option does itself: not for the tasks that it starts, nor for what cannot be cancelled. If several
  options can go on, each of them MUST have the same chance.
- `virtual(start, body)` of `std/system/clock` calls `body` with a clock whose time passes only when no task that `body`
  starts can go on. It MUST then be the time at which the next one that sleeps wakes, and one task MUST wake at a time.
  If none sleeps, the program MUST stop with a panic after the cleanups. A task that waits for anything but the clock
  and the other tasks of `body` can go on at any time.
- A function that .NET calls through a delegate that returns no task holds its thread until it returns.

### 5.7.  Tests

A **test module** is a module whose name ends with `_test`. It is a part of its package only when the package is checked
or its tests are run, and never when another package depends on it. A module that is not a test module MUST NOT import
one.

A test module exports only **tests**. A test is a function without parameters that returns `()`, and that needs only the
services that the last parameter of `case` of `std/testing` lists. Running the tests of a package evaluates its
definitions in order. Instead of calling `main` (Section 5.1), it then calls `main` of `std/testing` with every test,
in the order of the modules by their paths, and of the exports in each.

- A test has **failed** when it raises a failure (Section 5.5) or panics (Section 5.3), when a step of it has, or when
  a task that it has started fails and nothing waits for it before the test ends (Section 5.6). Such a failure is
  reported as that of the test and not written to standard error. The other tests MUST run in either case. The exit
  status is 1 if a test has failed, and otherwise 0.
- A test that has passed in an earlier run MAY be reported without running again, if it does not need `#Foreign`, and
  neither the modules on which it depends have changed, nor what calls in them have read (Section 7.1), nor what it has
  read with the services that `real` gives it.
- Tests run at the same time, and MUST be reported in their order. Their services are not shared: `#Clock` is a
  virtual clock (Section 5.6) that starts with the year 2000, `#Random` gives the same numbers in every run unless
  other ones are asked for, `#Files` has no files, `#Process` has no arguments and no variables, and what a test writes
  to `#Console` and `#Log` is shown if it fails.
- `real(body)` calls `body` with the services that `main` receives.

### 5.8.  Values as Source

`show` of `std/core` writes a value as **source**: an expression that has this value in a module that can use the names
in it. It writes a number, a string, and a set as Section 3 does, a constructed value as a call of its constructor, an
array as a call of `arrays.of`, and infinity and what is not a number by the names that they have in `std/data/math`.
Functions and .NET objects have no source, so the text for them says only what they are.

A module can say what the source of its nominal types is, with a function named `to_source` at its top level:

```
#Celsius = (degrees = Float)
to_source = (temperature : #Celsius) -> String { "temperatures.celsius(" <> show(temperature.degrees) <> ")" }
```

The function MUST take one value of a nominal type that the module defines at its top level, or of several such types,
MUST take every value of each, MUST return a `String`, and MUST NOT need a service. `show` then writes what it returns for
these values, wherever they are in another value. Without it, the source of a type whose constructor the module does not
export (Section 3.14) has a meaning only in the module itself.

## 6.  Interoperation with .NET

### 6.1.  Access to .NET

A program reaches .NET only through foreign regions (Section 6.4). i has no other form of external definition, and the
standard library uses none: it is a package like any other, with the same regions that a program can write.

### 6.2.  Types

Values that cross to .NET have these types:

| i | .NET |
|---|---|
| `Int` | `Int64` |
| `Float` | `Double` |
| `String` | `String` |
| `Bool` | `Boolean` |
| `()` as a result | `void` |
| a set of at most seven positions, such as `(X, Y)` | the tuple `(X, Y)`, which is a `ValueTuple<X, Y>`, or a `System.Tuple<X, Y>`, which `x, y` makes in F# |
| `Array[T]` | `System.Collections.Immutable.ImmutableArray<T>`, or `T[]` |
| `Bytes` of `std/data/bytes` | `I.Runtime.Bytes`, or `Byte[]` |
| a .NET type (Section 6.3) | that type |
| `Any` | `object`: a value of i crosses unchanged, a number, a text, a `Boolean`, bytes, and an array from .NET become those of i, and another object stays what it is |
| a type parameter of an exported function (Section 6.4) | a type parameter of the method |

Other integer types, `Single`, and other generic types have no i equivalent.

**Values do not change.** An array and a `Bytes` have two .NET types, and a signature chooses. An `ImmutableArray<T>` and an
`I.Runtime.Bytes` cannot change either, so both sides share the value, and code that wants another one makes it, as i does. A
`T[]` and a `Byte[]` can change, so each is a copy: the side that receives it can do with it what it likes, and the other side
does not notice. Where i chooses the type, as for the functions that a region calls, it is the one that both share, and a tuple
is a `ValueTuple`. The names that C# gives to the elements of a tuple do not cross.

An `ImmutableArray<T>` is the array of i itself, whatever its length, if `T` is a type parameter, or if `T` is `object` and
the array goes to .NET. The elements of other arrays, such as those of `Array[Int]`, have a type of their own in .NET, so an
array of either type is made when they cross.

A literal type crosses to .NET as its base type, `Int - 0` as `Int`, and `Data` as `object`. .NET cannot promise a literal
type, a difference, or `Data`, so a function with one in a parameter is not exported to regions, and a nominal type with one in
a field has no .NET type.

### 6.3.  .NET Types

A name with `.` that starts with an uppercase letter is a .NET type, such as `System.Text.StringBuilder`; the names
of i modules start with a lowercase letter. It can be written wherever a type is, and a definition gives it a shorter
name:

```
StringBuilder = System.Text.StringBuilder
```

The type MUST exist in the referenced assemblies. It has no subtypes in i, and it is not separable from other .NET
types.

### 6.4.  Foreign Regions

The functions `csharp` and `fsharp` of the module `std/languages` are languages (Section 7.4) that give their text to
`compile` of `#Compiler` (Section 7.1). A text that `compile` reads is a **foreign region**. Its options are the word `pure`,
which can be absent, and then the name of a .NET shared framework that the region uses in addition to .NET; a region sees no
framework that it does not name. An implementation MUST support `Microsoft.AspNetCore.App`, and MUST report a framework
that it does not support. A program that uses such a region needs the framework where it runs; a native executable includes
it.

| Language | A region contains | Exports |
|---|---|---|
| `C#` | `using` directives, then members of a static class | `public static` methods |
| `F#` | the declarations of a module | functions that are not `private` |

A foreign region defines the functions that it exports. It sees the i names that are defined above it or imported.

Names are respelled when they cross, so each side follows its own conventions:

| From | To | Spelling | Example |
|---|---|---|---|
| .NET | i | words in lowercase, joined by `_` | `HTTPGet` is `http_get` |
| i | C# | each word capitalized | `http_get` is `HttpGet` |
| i | F# | each word but the first capitalized | `http_get` is `httpGet` |

The public fields of the struct of a nominal type are its labels, spelled as in C#. Type names are the same on both
sides. An exported name MUST be an i name after it is respelled. It is an error when two names that a region sees have
the same spelling, such as `a1` and `a_1`.

A region calls the i functions as members of `I`, such as `I.HttpGet()` in C# and `I.httpGet ()` in F#, so their
names hide no name of .NET. C# cannot call a function named `i`.

The type of an exported function follows from its .NET signature, and so do the names of its parameters, respelled
as above, so a call can give its arguments by name (Section 4.16). A parameter that .NET declares optional is not
optional in i, and the parameter of a `params` array has no name. A language MUST report an exported function that is
overloaded or of an unsupported type. A region can call a function that a definition above it binds.

Types correspond as follows, in addition to the table of Section 6.2:

| i | .NET |
|---|---|
| a function without labels | a delegate, such as `Func` or `Action`, which returns no task where i chooses the type |
| a nominal set type, `#T = [A](label = X, ...)` | a struct `T<A>` with a public field for each label, and with a constructor and a method `Deconstruct` that take them in the order of the definition |
| a union with a name, `T = [A] X \| Y` | the struct that C# makes for `union T<A>(X, Y)` |
| the need of a nominal type `#T` | a last parameter of the struct `T`, marked `Need` |

A struct is a value, so a region that sets a field of one, or writes `point with { X = 1 }` in C#, changes no other.
Its `ToString` writes its fields in the source that `show` gives a value (Section 5.8).
The struct of a type exists for a region when the type is defined above it or imported, and every field or case has a .NET
type. The structs of the cases of such a union exist with it, so a region can name a case that its module does not
import. If another module defines the type and does not export its constructor (Section 3.14), the struct exists only when
the type has no keys. What a region brings into scope with `using` or `open`, and what F# has in scope, hides the types of i
with the same names.

**Unions.** A .NET type marked `Union`, as those that C# declares with `union` are, stands for the union of its cases, so a
region can declare one of its own. i MUST be able to tell the cases apart: two of them cannot be arrays, functions, tuples with
the same number of elements, or sets that the same constructor makes. `Bool` is `bool`, and not a union. If a type of i that
crosses to .NET has a union without a name, the region sees the first union that has the same members, of those that it
mentions, and then of the others in scope. Like the branches of a function (Section 4.7), a `switch` expression of C# and a
`match` of F# MUST NOT leave a value out.

An F# union stands for the union of the nominal types that its cases name. The case `Circle of radius: float` stands for
`#Circle`, which MUST be in scope and have the same fields in the same order. A field for a label MUST have its name. So
`option` stands for `Option`, and `Result` for `Result`, and an F# region sees a union of i with the members of one of these
two as that type.

```
#Circle = (radius = Float)
#Square = (side = Float)
Shape = #Circle | #Square
--- csharp pure
public static Option<long> Half(long n) => n % 2 == 0 ? new Some<long>(n / 2) : new None();
public static double Area(Shape shape) => shape switch { Circle(var r) => 3.14 * r * r, Square(var s) => s * s };
--- fsharp pure
let third n = if n % 3L = 0L then Some(n / 3L) else None
--- i
// half  : (n : Int) -> Option[Int]
// area  : (shape : Shape) -> Float
// third : (n : Int) -> Option[Int]
```

In a region, a function with type parameters is a generic method. A function that needs services is a method with one `Need`
parameter for each service, after the others. `..N` adds no parameter: a region calls such a function without
services for `N`. A function whose type has no .NET signature cannot be called.

A `params` array in the last place, of either type, takes any number of positions, so
`ImmutableArray<A> Of<A>(params ImmutableArray<A> items)` is a function `of : [A](..A) -> Array[A]`. A method with `Need`
parameters cannot have one.

An exported function has the needs that its `Need` parameters state. They MUST come last, and each MUST be the struct
of a nominal type, so the caller provides them as for any function.

**Pure regions.** The type of an i function says what the function can do. Nobody checks this for another language, so a
function that a region exports also needs `#Foreign`, which stands for whatever its type does not say. The word `pure`
on the divider removes this need. It is a promise of the author, which an implementation cannot check: apart from giving
a result, the functions of the region read and change only what they receive as arguments and what their needs stand for.

```
--- csharp pure
public static double Sqrt(double x) => System.Math.Sqrt(x);
public static bool HasFile(string path, [Need] Foreign foreign) => System.IO.File.Exists(path);
--- csharp
public static long Processors() => System.Environment.ProcessorCount;
--- i
// sqrt       : (x : Float) -> Float
// has_file   : (path : String) <- (#Foreign) -> Bool
// processors : () <- (#Foreign) -> Int
```

`main` receives `#Foreign` (Section 5.1), and passes it on like any other service. A value at the top level (Section 4.14)
and a call that the compiler makes (Section 7.1) therefore cannot depend on a function that is not pure.

An exported method can be generic. Its type parameters are the type parameters of the function, and they MUST NOT have
constraints. A value of such a type crosses unchanged.

A method or a delegate can return `Task`, `ValueTask`, or one of them with a result. In i its result is that of the
task, `()` without one: a call waits for the task, and holds no thread while it does (Section 5.6). A task type has no
i type anywhere else. A delegate that returns a task also holds no thread while the i function that it calls waits.

A function that an exported method receives can have needs. The exported function has them too, as `..N`, and the
method calls what it receives with the services of its own call. In this example, `change` can raise:

```
--- csharp
public static ImmutableArray<B> Map<A, B>(ImmutableArray<A> items, System.Func<A, B> change) => ...
--- i
// map : [A, B, N](Array[A], (A) <- (..N) -> B) <- (..N) -> Array[B]
```

`raise` and coroutines unwind the stack with .NET exceptions. A region that catches every exception intercepts them,
so it SHOULD rethrow the exceptions that it does not handle.

## 7.  Macros

### 7.1.  Invocation

`@name(e, ...)` calls the function `name`, which MUST be defined at the top level, while the program compiles.
`@m.name(e, ...)` calls the function that the module `m` exports with that name [3.14]. The function is an ordinary one:
`@` says only when it is called. What it takes and returns can be a value or syntax:

- A parameter of type `#Syntax` receives the syntax of its argument. A function that has one is also called a **macro**.
- Any other parameter receives the value of its argument, which is evaluated while the program compiles as well. The
  argument MUST NOT use a name that a function or a block binds, because the name has no value yet.
- A result of type `#Syntax` replaces the invocation. It is expanded again. At the top level of a file, it MUST be a list of
  definitions, `#Syntax("List", "", definitions)`, which stand where the invocation is.
- Any other result MUST be in `Data`. The invocation then has the value of the result, and the type that the call has
  without `@`.

```
primes = (below : Int) -> Array[Int] { arrays.filter(arrays.range(2, below), is_prime) }
small = @primes(1000)
```

`@name[T, ...](e, ...)` gives the call types that are written. If the function has type parameters, they are its type
arguments [4.10], and MUST NOT mention a type parameter or a type of a function around the invocation. Otherwise the
function receives the syntax of each of them (Section 7.2) as an argument by position, before the others:

```
#Book = (title = String, born = Int)
book = @schemas.of[#Book]() // 'of' of 'std/data/schemas' has the parameter '..written : #Syntax'
```

Expansion precedes type checking, so a macro sees the types that are written for it, and no others. Arguments are given by
position or by name, as in a call [4.16], so a macro can have parameters with default values. An argument MUST NOT be
spread, because the number of arguments is fixed when the program is compiled.

The function, and the definitions that it and the evaluated arguments use, are compiled first. They MUST NOT depend on
the definition that contains the invocation, and those of an invocation at the top level MUST stand above it or in another
module. A call that terminates abnormally is an error. An implementation MAY limit the depth of expansion.

**Services.** The function `expand` of the module `std/host` makes a call that needs services, as `run` does for `main`
(Section 5.1). Its parameter states what the call can need:

| Service | Module | Provided as |
|---|---|---|
| `#Files` | `std/system/files` | the file system, which the call can only read: what would change it raises `#Denied` |
| `#Fail[E]` | predefined | a failure that nothing handled is an error at the invocation |

```
text = (path : String) <- (files : #Files) -> String { files.read(path) }
page = @text("page.html") // what the file holds when the program is compiled
```

A relative path starts at the directory of the package with the invocation, or at that of the file if this is a whole
program. A call in a package that the program takes from a repository MUST NOT read or look at a path outside that
package: that is an error at the invocation. What a call has read is a part of the program, as the source files are: an
implementation that keeps a compiled program MUST compile it again when that has changed. The modules on which
`std/host` depends MUST NOT contain such a call.

**The compiler.** A call that the compiler makes can also need the predefined service `#Compiler`, which no program has while
it runs:

| Function | Result |
|---|---|
| `parse(text, line, column)` | the statements of a text in i that starts at a place, as a list |
| `at(syntax, line, column)` | the same syntax, at a place |
| `compile(language, options, text)` | the definitions of a text in `C#` or `F#` (Section 6.4), for an invocation at the top level |

A place is a line and a column of the text of a region (Section 7.4), which count from 1. Line 0 is the rest of the divider. An
implementation reports what is wrong with a syntax at its place, and an editor finds there what a name means. In any other
invocation, every place is that of the invocation.

**Errors.** `#Syntax("Error", message, arrays.of())` is an error at the place of this syntax. It can stand where any syntax can,
so one call can report several, and it is how `parse` and `compile` report theirs. A program with an error does not run.

### 7.2.  Syntax and Templates

Syntax is an ordinary value: `#Syntax(kind, text, children)`. Kinds are the names of the syntax tree of the reference
implementation, for example:

| Source | Value |
|---|---|
| `1`, `"a"` | `#Syntax("Int", "1", arrays.of())`, `#Syntax("String", "a", arrays.of())` |
| `x` | `#Syntax("Var", "x", arrays.of())` |
| `f(a)` | `#Syntax("Call", "", arrays.of(f, set))`, where `set` holds the list of the arguments |

The syntax of a type that an invocation gives is `#Syntax("Type", "", arrays.of(type, definitions))`. `definitions` is a list
with the definition of each type that the type mentions, itself or through another definition. It lacks a type parameter, a
type that a function defines, and a nominal type whose constructor the module of the invocation cannot use [3.14]:
`form_of` and `contents` of `std/syntax` tell what a type consists of.

In a program of modules, the text of a name that denotes a top-level definition also identifies the module of the
definition, so that the name in an expansion denotes it. `spelling` and `name_of` of `std/syntax` yield a name as it
is written.

`` `e `` is a **template**: its value is the syntax of the primary expression `e`. Inside a template, `~x` inserts
the syntax value `x`, where an expression, a pattern, or a type can appear. A value that is inserted as a pattern MUST be
the syntax of a pattern, or of a name, which then binds that name. A value that is inserted as a type MUST be the syntax of a
type. `~` outside a template is an error.

```
unless = (condition : #Syntax, body : #Syntax) {
	`{ ~condition |> (#True()) { () } & (#False()) { ~body } }
}
```

### 7.3.  Hygiene

A name that a template binds MUST be renamed in every expansion, so that it cannot capture a name in an inserted
expression, and code outside the template cannot refer to it. A template does not bind the names that an inserted
pattern binds: they are those of the value that is inserted, and are not renamed. `std/syntax` defines `fresh`, which
yields the syntax of a name that no source can write, for a binding that a macro introduces for its own use. In a module, a name that a template uses and that
denotes a top-level or imported name of the module of the macro refers to that definition. Any other name that a
template uses but does not bind refers to whatever that name denotes where the macro is invoked. The same holds for every name
that is made from a text, as `parse` and `var` of `std/syntax` do, and code outside can refer to a definition with such a name.

### 7.4.  Languages

A line that starts with `---`, then spaces and the name of a function, is a **divider**. The text after it, up to the
next divider or the end of the file, is a **region**. A region is an invocation at the top level of the file (Section 7.1):

```
--- name argument
text
```

is `@name("argument", "text")`. The argument is the rest of the divider without the spaces around it, and can be empty.
The text has line feeds between its lines, and ends before the line break that precedes the next divider. The name is written as in an
invocation, `name` or `m.name`, and MUST denote a function that is imported or stands above the region.

A **language** is a function that can be called in this way: `(String, String) -> #Syntax`. Nothing else makes it one, and no
language is a part of i except i itself. The name `i` on a divider denotes the language of this document, in which every file
starts. The standard library defines three others: `csharp` and `fsharp` (Section 6.4), and `html`, which gives its text the name
that the argument states.

```
shout = (name : String, text : String) -> #Syntax {
	syntax.definitions(arrays.of((syntax.var(name), syntax.text(strings.to_upper(text)))))
}
--- shout greeting
hello
--- i
main = () { print(greeting) } // HELLO
```

A divider is found before the tokens of Section 3.2, so a region can contain any line that is not a divider.

## 8.  Security Considerations

**Compiling a program runs code.** A macro is executed by the compiler, with the permissions of the compiler, and
can loop or exhaust memory. A call that the compiler makes can read any file that the compiler can (Section 7.1). A language is
such a function (Section 7.4), and the compiler of a foreign region runs what it loads, such as type providers. Compiling
untrusted source code is as dangerous as running it. The same applies to any tool that compiles, such as an editor service.

**Programs are not sandboxed.** A region gives a program access to everything that .NET exposes to the process.
Needs (Section 4.6) describe what a function requires from its caller. They are a means of composition, not a
security boundary, because nothing checks what the author of a region promises with the word `pure`.

**Resource exhaustion.** Neither type checking nor macro expansion bounds time or memory in general. A hostile
source file can make compilation consume large amounts of either.

## 9.  IANA Considerations

This document has no IANA actions.

## 10.  References

### 10.1.  Normative References

- [RFC2119] Bradner, S., "Key words for use in RFCs to Indicate Requirement Levels", BCP 14, RFC 2119, March 1997.
- [RFC3629] Yergeau, F., "UTF-8, a transformation format of ISO 10646", STD 63, RFC 3629, November 2003.
- [RFC5234] Crocker, D., Ed., and P. Overell, "Augmented BNF for Syntax Specifications: ABNF", STD 68, RFC 5234,
  January 2008.
- [RFC8174] Leiba, B., "Ambiguity of Uppercase vs Lowercase in RFC 2119 Key Words", BCP 14, RFC 8174, May 2017.
- [IEEE754] IEEE, "IEEE Standard for Floating-Point Arithmetic", IEEE 754-2019.
- [ECMA335] Ecma International, "Common Language Infrastructure (CLI)", ECMA-335.

### 10.2.  Informative References

- [RFC7322] Flanagan, H. and S. Ginoza, "RFC Style Guide", RFC 7322, September 2014.
- Frisch, A., Castagna, G., and V. Benzaken, "Semantic subtyping", Journal of the ACM 55(4), 2008.
- Plotkin, G. and M. Pretnar, "Handlers of algebraic effects", ESOP 2009.

## Appendix A.  Collected ABNF

This appendix repeats the rules of Sections 3.2, 3.3, 3.5, 4.2, and 4.7 in one place. `ALPHA`, `DIGIT`, `HEXDIG`,
`DQUOTE`, and `HTAB` are the core rules of [RFC5234]. Each `list-of-x` is `[ x *( "," x ) [ "," ] ]`.

```abnf
; tokens
name          = lower *( lower / DIGIT / "_" )
ignored       = "_" name
up-name       = upper *( ALPHA / DIGIT )
nominal       = "#" up-name
type-name     = up-name / nominal
int           = 1*DIGIT
float         = 1*DIGIT "." 1*DIGIT [ %x65 [ "-" ] 1*DIGIT ]
word          = ALPHA / DIGIT / "_"
lower         = %x61-7A
upper         = %x41-5A
string        = DQUOTE *( plain / escape ) DQUOTE
plain         = %x20-21 / %x23-5B / %x5D-10FFFF / HTAB
escape        = "\" ( %x6E / %x74 / %x72 / DQUOTE / "\" / ( %x75 "{" 1*6HEXDIG "}" ) )

; statements
file          = statements                       ; in which each region is an invocation, Section 7.4
statements    = *";" [ statement *( 1*";" statement ) *";" ]
statement     = type-def / binding / expression
type-def      = type-name "=" type
binding       = pattern "=" expression
block         = "{" statements "}"

; expressions
expression    = pipe *( "<-" postfix )
pipe          = or *( "|>" postfix )
or            = and *( "||" and )
and           = comparison *( "&&" comparison )
comparison    = concat [ compare-op concat ]
compare-op    = "==" / "!=" / "<" / "<=" / ">" / ">="
concat        = sum *( "<>" sum )
sum           = product *( ( "+" / "-" ) product )
product       = negation *( ( "*" / "/" / "%" ) negation )
negation      = "-" negation / postfix
postfix       = primary *( set / function-arguments / "." ( name / int ) )
primary       = int / float / string / name / type-name / set / block / function
              / invocation / "`" primary / "~" postfix
invocation    = "@" [ name "." ] name [ function-arguments ] set
set           = "(" list-of-item ")"
item          = expression / name "=" expression / ".." expression
function      = [ type-params ] branch *( "&" branch )
type-params   = "[" up-name *( "," up-name ) [ "," ] "]"
type-arguments = "[" list-of-type "]"
function-arguments = "[" list-of-function-argument "]"
function-argument  = type / "_"
branch        = "(" list-of-pattern-item [ "?" expression ] ")"
                [ "<-" "(" list-of-service ")" ] [ "->" result-type ] block
service       = ( name / ignored / "_" ) ":" type

; patterns
pattern       = ( name / ignored / "_" ) [ ":" type ] / literal
              / "~" postfix                            ; in a template, Section 7.2
              / type-name "(" pattern-items ")" / "(" pattern-items ")"
literal       = string / [ "-" ] int / [ "-" ] float
pattern-items = list-of-pattern-item
pattern-item  = subpattern [ "=" expression ] / ".." [ [ "=" ] ( name / ignored / "_" ) [ ":" type ] ]
subpattern    = [ name "=" ] pattern

; types
type          = [ type-params ] ( function-type *( "&" function-type ) / union )
result-type   = [ type-params ] ( function-type / union )
function-type = input-type [ "<-" "(" list-of-need ")" ] "->" ( function-type / union )
input-type    = "(" list-of-input-item ")"
input-item    = [ name ":" / name "=" ] type [ "=" "_" ] / ".." [ type / "=" type ]
need          = type / ".." up-name
union         = part *( "|" part )
part          = single *( ( "&" / "-" ) single )
single        = type-name [ type-arguments ] / dot-net-type / literal / set-type / "{" type "}" [ type-arguments ]
              / "~" postfix                            ; in a template, Section 7.2
dot-net-type  = upper *word 1*( "." 1*word )
set-type      = "(" list-of-type-item ")"
type-item     = type / name "=" type / ".." [ type / "=" type ]
```

## Authors' Addresses

The i Project: https://github.com/nmnmcc/i
