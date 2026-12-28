// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What 'i test --coverage' reports: the statements of the package that no test has reached.
//
// Not for other packages: only 'std/testing' uses it.

(
	std/collections/arrays,
	std/collections/sets,
	(if, not, show) = std/core,
	std/data/json,
	std/data/strings,
	(csharp) = std/languages,
)

(
	Covered,
	covered,
	to_text,
	to_json,
	to_lcov,
)

--- csharp
public static string[] SourceFiles() => global::I.Runtime.Coverage.Files();

public static long[] LinesOf(string file, bool hasRun) => global::I.Runtime.Coverage.Lines(file, hasRun);

--- i
// Covered is a file of the package, with the line of each statement that has run and of each that has not.
Covered = (file = String, reached = Array[Int], missed = Array[Int])

// covered returns what has run so far. There are no files in a release build, which does not note it.
covered = () -> Array[Covered] {
	arrays.map(arrays.sort(source_files()), (file) {
		(file = file, reached = lines_of(file, has_run = #True()), missed = lines_of(file, has_run = #False()))
	})
}

// The lines with a statement that has not run, such as '31-33, 47'. No statement of a range has run.
ranges = (one : Covered) -> String {
	lines = arrays.sort(arrays.distinct(arrays.concat(arrays.of(one.reached, one.missed))))
	missed = sets.from_array(one.missed)
	// Whether the line at an index has been missed. There are no lines before the first and after the last.
	is_missed = (index : Int) -> Bool {
		0 <= index && index < arrays.length(lines) && sets.contains(missed, arrays.at(lines, index))
	}
	// The lines that have been missed, but whose neighbor in one direction has not.
	ends = (direction : Int) -> Array[Int] {
		arrays.range(0, arrays.length(lines))
		|> arrays.filter((index) { is_missed(index) && not(is_missed(index + direction)) })
		|> arrays.map((index) { arrays.at(lines, index) })
	}
	arrays.zip(ends(-1), ends(1))
	|> arrays.map(((first, last)) { @if(first == last, show(first), show(first) <> "-" <> show(last)) })
	|> strings.join(", ")
}

// to_text writes the files with a statement that has not run, and how many statements have run.
to_text = (files : Array[Covered]) -> String {
	reached = arrays.sum(arrays.map(files, (one) { arrays.length(one.reached) }))
	missed = arrays.sum(arrays.map(files, (one) { arrays.length(one.missed) }))
	places = files
		|> arrays.filter((one) { arrays.length(one.missed) > 0 })
		|> arrays.map((one) { "    " <> one.file <> ": " <> ranges(one) <> "\n" })
	total = reached + missed
	// Rounded down, so that 100% means every statement.
	tenths = @if(total == 0, 1000, reached * 1000 / total)
	percent = show(tenths / 10) <> "." <> show(tenths % 10) <> "%"
	@if(missed == 0, "", "Statements that no test has reached:\n")
		<> strings.join(places, "")
		<> percent <> " of the statements were reached, " <> show(reached) <> " of " <> show(total) <> "\n"
}

// to_json writes a line of JSON for each file.
to_json = (files : Array[Covered]) -> String {
	files
	|> arrays.map((one) {
		json.stringify(json.object(
			file         = one.file,
			reached      = arrays.length(one.reached),
			missed       = arrays.length(one.missed),
			missed_lines = ranges(one),
		)) <> "\n"
	})
	|> strings.join("")
}

// to_lcov writes the files in the format of LCOV, which editors and services read. A line has run if each of its
// statements has.
to_lcov = (files : Array[Covered]) -> String {
	files
	|> arrays.map((one) {
		missed = sets.from_array(one.missed)
		lines = arrays.sort(arrays.distinct(arrays.concat(arrays.of(one.reached, one.missed))))
		run_count = (line : Int) -> Int { @if(sets.contains(missed, line), 0, 1) }
		"SF:" <> one.file <> "\n"
			<> strings.join(arrays.map(lines, (line) { "DA:" <> show(line) <> "," <> show(run_count(line)) <> "\n" }), "")
			<> "LF:" <> show(arrays.length(lines)) <> "\n"
			<> "LH:" <> show(arrays.sum(arrays.map(lines, run_count))) <> "\n"
			<> "end_of_record\n"
	})
	|> strings.join("")
}
