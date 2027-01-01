# SPDX-License-Identifier: GPL-3.0-or-later
"""Measure the time from an edit to its diagnostics in the language server.

Pass the files to edit, or none for a selection. Every edit is new text, so the server cannot know its result.
Use a quiet machine. The first edit of a project can build its macros and is reported separately.
"""

from pathlib import Path
from statistics import median
import sys
import time

from editor import Editor

selection = ["examples/library/src/main.i", "examples/library/src/tables.i", "examples/library/src/contract.i",
             "examples/library/src/lending.i", "tools/pm/src/main.i", "compiler/src/main.i", "compiler/src/types.i"]


def measure(file, edits=10):
    root = next(d for d in file.parents if (d / "i.toml").exists())
    source = file.read_text()
    client = Editor(root)

    def edit(text):
        start = time.perf_counter()
        client.change(file, text)
        found = client.diagnostics(file)
        return time.perf_counter() - start, found

    try:
        first, found = edit(source)
        assert not found, found
        valid, invalid = [], []
        for _ in range(edits // 2):
            stamp = time.time_ns()
            spent, found = edit(source + f"\n_unused = () {{ {stamp} }}\n")
            assert not found, found
            valid.append(spent)
            spent, found = edit(source + f"\nbroken = missing{stamp}\n")
            assert found
            invalid.append(spent)
    finally:
        client.server.kill()
        client.server.wait()
    return first, median(valid), median(invalid), max(valid + invalid)


print(f"{'file':34}{'first':>8}{'valid':>8}{'error':>8}{'slowest':>9}  seconds")
for name in sys.argv[1:] or selection:
    times = measure(Path(name).absolute())
    print(f"{name:34}{times[0]:8.2f}{times[1]:8.2f}{times[2]:8.2f}{times[3]:9.2f}", flush=True)
