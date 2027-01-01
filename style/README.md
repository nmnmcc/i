# The i Style Guide

[Overview](README.md) | [Guide](guide.md) | [Decisions](decisions.md) | [Best practices](best-practices.md)

These documents say how to write i code that is easy to read, to change, and to trust. They are modeled on the
[Go Style Guide](https://google.github.io/styleguide/go) of Google and written for i.

| Document | Contents | Normative | Canonical |
|---|---|---|---|
| [Guide](guide.md) | the principles and the core guidelines | yes | yes |
| [Decisions](decisions.md) | decisions on specific points, with their reasons | yes | no |
| [Best practices](best-practices.md) | patterns that solve common problems well | no | no |

## Who guides whom

- [`SPEC.md`](../SPEC.md) says what a program means. These documents never contradict it.
- The guide governs the decisions, and the decisions govern the best practices. A document never contradicts one above
  it.
- The documents guide the code: the standard library, the other packages, the package manager, the examples, the test
  programs, and the i code in documents. Where code does not follow them, the code changes. That code does otherwise
  today is no argument against a rule.
- They guide the tools too. Where `i fmt`, the compiler, or the editor work against a rule, that is a defect of the tool
  or of the rule, and it is fixed or recorded in the [roadmap](../ROADMAP.md#known-limits).
- [`DESIGN.md`](../DESIGN.md) says why the language is as it is. A rule that would need another language is a proposal
  to change the language, not a rule.

The documents are not exhaustive. Where they say nothing, the principles of the guide decide, and then the code around
the change. Rules do not replace good judgment.

## Definitions

- **Canonical:** prescriptive and lasting. All code follows it. It changes rarely.
- **Normative:** an agreed decision that gives reviewers one answer. It can change when the language or the library
  does.
- **Idiomatic:** common and familiar in i code, so that a reader recognizes it at once. Prefer the idiomatic way where
  two ways do the same.

## Scope

These documents cover i code, including the names and types in `@extern` declarations. C definitions follow
the C conventions of the compiler and runtime. Other source files in the toolchain follow the conventions of their
languages and [`AGENTS.md`](../AGENTS.md).

Every i example in these documents is compiled and formatted by the tests of the repository. An example leaves out what
does not concern its point, such as the module comment and the license header.

The [inspection program](../tests/inspection) checks the compiler, tools, packages, examples and test helpers.
Each source module needs a module comment. A doc comment starts with the exported name it describes. Constructors
can share the comment of their union. The program also checks for redundant imports. It skips test modules.
The rest is for review.
