# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the test driver across processes. Each run gets a clean package."""

import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.environ.get("I_COMPILER", "bin/i")).absolute()


def write(name, text):
    file = root / name
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text, encoding="utf-8")


def check(passed, cached, failed=0, *options, variable="1"):
    run = subprocess.run(
        [compiler, "test", root, "--json", *options],
        text=True, capture_output=True, env=dict(os.environ, TRIED=variable, I_LEAKS="1")
    )
    assert run.returncode == int(failed != 0), run
    assert run.stderr == "leaks: 0\n", run
    reports = [json.loads(line) for line in run.stdout.splitlines()]
    tally = reports[-1]
    assert (tally["passed"], tally["cached"], tally["failed"]) == (passed, cached, failed), reports
    return reports


with TemporaryDirectory() as folder:
    root = Path(folder)
    write("i.toml", 'name = "tried"\n')
    write("data/one.txt", "1")
    write("data/two.txt", "2")
    write("src/one.i", "(one)\none = 1\n")
    write("src/two.i", "((one) = tried/one)\n(two)\ntwo = one + one\n")
    write("src/one_test.i", """
((one) = tried/one)
(is_in_a_file)
is_in_a_file = () {
    testing.step("read", () { testing.equal(testing.real(() <- (files : #Files) { files.read("data/one.txt") }), show(one)) })
}
""")
    write("src/two_test.i", """
((two) = tried/two)
(is_two)
text = (path : String) <- (files : #Files) -> String { files.read(path) }
is_two = () { testing.equal(show(two), @text("data/two.txt")) }
""")
    write("src/other_test.i", """
(is_set)
is_set = () {
    testing.equal(testing.real(() <- (process : #Process) { process.variable("TRIED") }), #Some("1"))
}
""")
    check(4, 0)
    assert all(result["cached"] for result in check(4, 4)[:-1])
    write("src/two.i", "((one) = tried/one)\n(two)\ntwo = one * 2\n")
    check(4, 3)
    write("src/one.i", "(one)\none = 2 - 1\n")
    check(4, 1)
    write("data/one.txt", "2")
    check(2, 2, 2)
    check(2, 2, 2)
    write("data/one.txt", "1")
    check(4, 2)
    check(3, 3, 1, variable="2")
    check(1, 0, 0, "--filter", "other")
    check(4, 4)
    write("data/two.txt", "3")
    check(3, 3, 1)
    write("data/two.txt", "2")
    check(4, 3)
    for options in (["--fresh"], ["--update"], ["--seed", "1"], ["--coverage"]):
        check(4, 0, 0, *options)
    write("src/native_test.i", "(always)\nalways = () <- (_ : #Foreign) { () }\n")
    check(5, 0)
    check(5, 4)


with TemporaryDirectory() as folder:
    # The first test needs the second to run. Exercise several groups and a short last group.
    root = Path(folder)
    write("i.toml", 'name = "tried"\n')
    names = [f"case_{i}" for i in range(37)]
    cases = ["testing.equal(items.take(), #Some(1))", "items.offer(1)"] + ["()"] * (len(names) - 2)
    write("src/order_test.i", "(" + ", ".join(names) + ")\nitems = queues.unbounded[Int]()\n"
          + "".join(f"{name} = () {{ {body} }}\n" for name, body in zip(names, cases)))
    results = check(len(names), 0, 0, "--timeout", "5")
    assert [r["test"].split("/")[-1] for r in results[:-1]] == names, results


with TemporaryDirectory() as folder:
    root = Path(folder)
    write("i.toml", 'name = "tried"\n')
    write("src/numbers.i", """(
	describe,
	twice,
	never,
)

// A macro runs while the program is compiled.
twice = (value : #Syntax) {
	value.0 == "Int" |> (#True()) {
		`{ ~value + ~value }
	} & (#False()) {
		panic("not a literal")
	}
}

// The value of a branch starts where its first operand does, not at the operator.
describe = (n : Int) -> String {
	small = n < 10 && n
		> 5
	n
	|> (0) { "zero" }
	 & (_ ? small) {
		"small"
			<> "!"
	 }
	 & (_) {
		text = show(n)
		text <> text
	 }
}

never = () {
	print("never")
	()
}
""")
    write("src/numbers_test.i", """(
	(describe, twice) = tried/numbers,
)

(
	zero,
	doubled,
)

zero = () { testing.equal(describe(0), "zero") }

doubled = () { testing.equal(@twice(2), 4) }
""")
    coverage = check(2, 0, 0, "--coverage")[-2]
    assert coverage == {"file": "src/numbers.i", "reached": 6, "missed": 6, "missed_lines": "12, 23-34"}, coverage
    assert (root / "obj/test/coverage.lcov").read_text() == """SF:src/numbers.i
DA:9,1
DA:10,1
DA:12,0
DA:18,1
DA:20,1
DA:21,1
DA:23,0
DA:27,0
DA:28,0
DA:33,0
DA:34,0
LF:11
LH:5
end_of_record
"""
