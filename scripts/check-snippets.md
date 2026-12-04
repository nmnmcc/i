Run `scripts/check-snippets` in the development shell. It builds the small
`ilang-syntax` parser driver, using the shared heavy-job slot when run in a
redesign lane. It invokes only the new parser. It never scans whole Rust,
JavaScript or Markdown files for keyword words.

After a successful driver build, `scripts/check-snippets --reuse-parser`
reruns the complete normal and Lisp validation when only snippets or registry
data changed. Run the default command again after changing parser or driver
Rust sources. The reuse option requires the existing driver in its build path.
Set `I_SNIPPET_PARSER` to an existing driver from the same tree to use it without
any Cargo build, including in the documentation parser check and Lisp inventory.

The extractor reads every tracked `.i` file and every fenced `i` block in
Markdown. A `scheme` fence whose `file=` or `title=` names a `.is` file is
parsed by the same driver with `--lisp`. Other Scheme fences and non-source
fences such as `toml file=i.toml` are outside the i-source inventory.
Its Rust lexer decodes ordinary and raw string literals, skipping
comments and character literals. Its JavaScript lexer decodes strings and
templates, skipping comments. Source-shaped decoded literals are candidates;
`scripts/check-snippets.json` records reviewed ambiguous literals, templates
and assembly fragments. Non-i literals such as TOML manifests, ABI messages
and source-position search strings have explicit reasons. They are also sent
to the parser, but their parser result is not an i-source assertion.
Registered literals also force extraction of header-only replacements and
other fragments that do not have the shape of a complete binding.
The fixture application's source is read as `.i`, including its browser inputs.

An entry is keyed by what names its one snippet and nothing else (`key()` in
the script). A whole `.i` file is one snippet, so its key is its path. A
snippet inside a host file (a Markdown fence, a Rust or JavaScript literal) has
the key `<path>:<hash>`, the first 16 hex digits of the SHA-256 of the
snippet's own text. So an edit elsewhere in a file (a header line, a comment,
another snippet) leaves its entries as they are. An entry whose snippet is
gone (a removed file or literal, or an edited snippet) is stale and fails the
check. When the snippet was edited, `scripts/check-snippets --move` moves its
entry to the edited snippet. It finds the old text in the git history of the
file and takes the unregistered snippet of the same file that is most like it
(at least 60% alike), and prints each move. The entry keeps its diagnostics, so
the next run still fails when the edit changed them, and shows the new ones.

The existing path-prefix exclusion for separately checked syntax sources also
excludes `docs/scripts/run-examples-fixtures/`. Those Markdown files are runner
test inputs, including deliberately malformed syntax and unknown fence kinds;
`docs/scripts/run-examples-test` checks their positive and negative outcomes.
They are not documentation and do not get expected-error registry entries.

An intentionally invalid source has `old-syntax-check: E0101,E0108` (its actual
ordered codes) in an adjacent comment. Use `//` in an i file, `/* */` immediately
before a Rust or JS literal, or an HTML comment immediately before an i fence.
The data entry contains the exact ordered codes **and messages** and explains
why the fixture is invalid. The check requires both the adjacent declaration
and the exact diagnostic result. Metadata comments in `.i` files are removed
before parsing, so they do not hide diagnostics
inside an unterminated literal. The compiler and normal test suites still read
the original files, including the comments.

Later-track examples in accepted design notes have a single entry here, in
`scripts/check-snippets.json`, with `track`, `reason` and the current exact
diagnostics. They are always parsed. A successful parse or changed diagnostic
fails the check. Their owning track must remove the entry when its
syntax lands. There is no blanket exemption for any design note or crate.

Templates use explicit substitutions from the actual generator; assembly
fragments state their surrounding source. Normal runtime tests continue to
exercise the full generators. `--inventory` prints the extracted sources and
parser results for review; it does not update expectations or make a failing
check pass. Run `python3 -I scripts/check-snippets-test` for the extraction and
expectation regressions.

The inventory driver also reports an unqualified `@main` attribute as E0301;
the parser accepts general attribute syntax, and the checker rejects this name.

The normal-surface inventory also runs `python3 scripts/syn3-lisp-check`.
It can be run separately after the driver has been built.
It uses the same built driver with `--lisp` to parse every tracked `.is` file
and the complete Lisp modules, signatures and function fragments assembled
by the CLI's macro-run and typed-macro tests. Each fragment is put in its
actual declaration or macro-binding context. This catches old Lisp rows
that do not resemble normal-surface bindings; the runtime test binaries
still exercise their typing, expansion and execution.

A negative `.is` syntax fixture lists each complete expected diagnostic in
a `// parser-error: E0101: message` comment. The Lisp check compares the whole
ordered list, including messages; an unlisted diagnostic or a missing expected
diagnostic fails. Files without these comments must parse without diagnostics.
