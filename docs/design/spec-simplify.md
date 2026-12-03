# Proposal: rules of the standard to take away or make one

Status: Decided 2026-12-04, see release-1.0.md decision 8. Items 1 to 4,
5 (a), and 6 to 9 are taken; item 10 waits until after the library work
(W3). This was written against `docs/spec.md` at `6a60cc291`. The
unification with no change of meaning is PR #104, and the agreement rows
are PR #105.

Each item names a rule that lets in a state that should not be possible, or
that is a special case of another rule. For each item:

- **Sections**: where the standard says the rule now.
- **Now**: the rule as it is.
- **Simpler**: the rule in its place.
- **Programs**: what changes, counted with `git grep` on `origin/main` in
  `tests/spec`, `stdlib`, `lib`, `examples` and `tests/review`. A count is
  of files. "Rejected today" means that the compiler already rejects the
  form, so no program that compiles today changes.
- **Rows**: the rows of `spec-known-gaps.md` or `consistency-audit.md` that
  the change closes or touches.
- **Recommendation**.

The items are in order of value: first the ones that close an S1 row by
taking a rule away.

## 1. Data has positions or labels, not both

- **Sections**: §3 (`DataType`), §4.1, §6.4, §6.9 (`a |> f(b, port = 1)`),
  §6.11, §7.1, §11.8 (text of data).
- **Now**: data, a data type, a data pattern and a parameter group may have
  positions and then labels, as `(1, a = 2)`. A spread may come after a
  position.
- **Simpler**: each of them has only positions or only labels. A spread
  gives the parts of its base, which must be of the same kind. A pipe puts
  its left side at position 0, so it goes only into a function whose
  parameter group has positions.
- **Programs**: `stdlib`, `lib`, `examples` and `tests/review`: 0 files mix
  them. `tests/spec`: 14 files, which test the mixed form, and today they
  get E0101 (B3). The examples of §6.9 and §14.3 change.
- **Rows**: closes B3 (S1) by taking the form away; KF4 gets smaller.
- **Recommendation**: take it. The mixed form is not used, the compiler
  does not have it, and the shape of data becomes "a count" or "a set of
  labels", not both.

## 2. A rest pattern only after a constructor, and with no name

- **Sections**: §7.1 (`Rest`, the "unique known shape" rule), §7.2, §4.8
  (pattern type of a data pattern), §6.11, §14.3.
- **Now**: a data pattern may end with `..` or `..r`, and needs exactly one
  known shape for the matched data; `C(p, ..)` and `C(p, ..r)` are allowed.
- **Simpler**: a plain data pattern lists every key. Only a constructor
  pattern may end with `..`, because the constructor gives the shape. There
  is no `..r` in any pattern; to keep the whole value, a conjunction names
  it: `whole = C(a = x, ..)`.
- **Programs**: rejected today (B12a: `((x, ..))` and `P(a = x, ..r)` get
  E0101), so no program that compiles changes. The rows of §7.2 and §14.3
  for `..r` go.
- **Rows**: closes B12a (S1) by taking the forms away; closes KD9.
- **Recommendation**: take it. The "unique known shape" rule is the only
  place where a pattern depends on what inference knows about the value.

## 3. A literal pattern has its literal type everywhere

- **Sections**: §4.8 (pattern type, first bullet), §7.3, §7.4.
- **Now**: in a group typed by rule 11 a literal pattern has its literal
  type, but where it is fitted (a binding, a one-branch group) it has the
  whole `Int` or `String`, and may fail. So `"a" = s` with `s : String` is
  correct and needs `Assert`, but `s |> (x : "a") { … }` is a type error.
- **Simpler**: a literal pattern has its literal type in every place. A
  binding `"a" = s` with `s : String` is a type error, as `x : "a" = s` is.
  To test a value, write a match.
- **Programs**: `stdlib`: 2 test files (`stdlib/test/list_test.i`,
  `stdlib/test/string_test.i`); `tests/spec`: 6 files; others 0.
- **Rows**: closes KD5 and KD6.
- **Recommendation**: take it. One literal rule in place of two, and a
  literal pattern then never adds `Assert` by itself.

## 4. `x : T` is an annotation exactly where the pattern is fitted

- **Sections**: the opening of the standard (the one exception), §7.1,
  §6.12, §4.8 (alternatives).
- **Now**: `x : T` is an annotation in the only unguarded branch of its
  shape group, **and** only when its item has no alternatives; else a test.
- **Simpler**: `x : T` is an annotation where the pattern is fitted (a
  binding, a one-branch group with no guard), and a test where rule 11
  types the group. Alternatives do not change this. The exception in the
  opening loses one of its three conditions.
- **Programs**: `tests/spec`: 2 files (`tests/spec/7/annotation_pipe_*`);
  others 0. The compiler already does this (KD4).
- **Rows**: closes KD4.
- **Recommendation**: take it.

## 5. Alias patterns go; value-dependent names stay

- **Sections**: §4.3 (kind 1 and five bullets on alias patterns), §4.7
  (the closed-source rules for a new read), §2.4, §5.
- **Now**: `T(P1, …) = v` with a value type on the right does not define
  `T`: it reads an existing `T` and defines its parameters as new names.
  The same head `Box(X) = …` defines `Box` in every other case.
- **Simpler**: (a) take alias patterns away, and keep `T = v`, the name of
  the type of a value. Or (b) take value types away too, with all of §4.7
  "Reading types of values" and the value-type rules of §3.
- **Programs**: 147 files in `tests/spec` and `tests/review` use an alias
  pattern or a value-dependent name (most in `tests/spec/4.3`, 21 cases,
  and the review corpus); `stdlib`: 1 (`stdlib/test/schema_test.i:444`,
  `Schema(DecodedUser, _) = user`); `lib` and `examples`: 0. With (a),
  that one line becomes a written type or a `T = v` over a key read.
- **Rows**: closes KE1 (S1) and KE3; KE2 becomes the one rule.
- **Recommendation**: (a). One form of type definition then always defines
  its head. (b) takes away more, but `i/schema` may need value types;
  decide it with std-v3.

## 6. A written need has each service once

- **Sections**: §3 ("Two items with one type constructor are merged as
  §9.2 says"), §9.2, §6.8.
- **Now**: in a written need, two items with one type constructor are
  merged; in a service pattern the same is E0228, and in a provide E0225.
- **Simpler**: in every written list that is keyed by type (a need, a
  service pattern, provided data), two items with one type constructor are
  a compile error. Only inference merges needs.
- **Programs**: 0 files write `Fail` two times in one need; other
  duplicates were not seen.
- **Rows**: closes KF2 (S1).
- **Recommendation**: take it.

## 7. One way to write a lone row variable

- **Sections**: §3 (`Needs`).
- **Now**: `<- N` and `<- (..N)` are the same type.
- **Simpler**: a need that is only a row variable is written `<- N`;
  `<- (..N)` alone is a compile error that says to write `<- N`.
- **Programs**: `<- (..N) ->` alone: 1 file
  (`tests/spec/9.9/public_schemes/src/main.i`); `<- N ->`: 19 `stdlib`
  files and 1140 `tests/review` files, which do not change.
- **Rows**: KF1, in part (the case `<- (N)` keeps its own diagnostic).
- **Recommendation**: take it.

## 8. The `..` of a keyed list may be anywhere

- **Sections**: §6.8 ("it is the last item"), §9.2, §3.
- **Now**: `..env : N` must be the last item of a service pattern; in a
  need, and in provided data, a spread may be anywhere.
- **Simpler**: in a need, a service pattern and provided data, order does
  not count (§9.2), so `..` may be anywhere, at most once.
- **Programs**: none; the rule only lets in what is now an error.
- **Rows**: KF4, in part.
- **Recommendation**: take it.

## 9. A sum has at most one opaque member

- **Sections**: §4.3 (sums), §7.1 (opaque types are one type constructor
  for a type test).
- **Now**: two opaque types are different type constructors, so `E1 | E2`
  is a correct sum; but a type test takes all opaque types as one type
  constructor, so the two can never be told apart.
- **Simpler**: for the "different type constructors" rule of a sum, all
  opaque types count as one, as all function types do. `E1 | E2` as a sum
  is an error at the definition.
- **Programs**: none seen in `stdlib`, `lib` or `examples`; the review
  corpus was not searched by type.
- **Rows**: closes KG4.
- **Recommendation**: take it.

## 10. A module name only from an alias or the path

- **Sections**: §2.3.
- **Now**: `(Clock) = i/clock` puts in `Clock` and also the module name
  `clock`, so `(i/clock, (Clock) = i/clock)` is E0212.
- **Simpler**: an import item gives a module name only when it has no
  member list (`i/clock`, `clock = i/clock`). `(Clock) = i/clock` gives
  only `Clock`; to have both, write `clock = (Clock) = i/clock`.
- **Programs**: the audit counted 477 files with 1107 member imports;
  174 of them also use the module name and would need the alias.
- **Rows**: closes KA2 (S1) in part (the audit's choice also takes away
  `i/clock` with no alias, which this item keeps).
- **Recommendation**: take it, after 1.0's library work (W3), because the
  migration touches most files of `stdlib`.

## Items that stay

These were looked at and are kept:

- **Selection by known types** (§6.12 rule 2, §4.8 rule 5a). To select by
  shape only would close T8/F2 (S1) by taking it away, but O6 (precision
  at the call site) is an owner decision. Keep it, and fix A8 by its
  option 2 (no known type from the part of a type that inference may make
  wider).
- **The implicit `Assert` of a pattern that may fail** (§6.10, §7.3). To
  make such a binding a compile error would take away a whole service
  path, but it changes 10 `stdlib` files, 11 `tests/spec` files and 6
  review files, and i has no keyword for an explicit form. Keep it for 1.0.
- **`&` as the chain separator and as intersection** (KG1). Waiting for
  the owner's choice in the audit.
- **Merging and distinct members of `{ T } -> R` and sums** (A7). Waiting
  for the owner's choice in the audit, with T12.

## Not language

Some parts of the standard are not rules of programs: the layout rules of
`i fmt` and of the conversion between surfaces (§1.7), the naming rules of
the standard library (§2.4), the commands of §2.6.2 and §14.9, the
SplitMix steps (§9.10) and the WASI adapter layouts (§B.7.1). They could
move to the contributing pages or to the library's own documents, and the
standard would point to them. This changes no program; it is listed here
because it is a change of what the standard promises after 1.0
(release-1.0.md: "a correct program keeps compiling and keeps its
documented behavior").
