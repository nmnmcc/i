# Comparing the front ends

From the repository root, run `make -j8 bin/i bin/reference` and then `python3 tests/frontend.py`.
The [test](../frontend.py) builds this project, runs it and the [C reference](../frontend.c) on the same
files, and compares their output byte for byte. A difference in a batch triggers a search for the
smallest failing input in it.

The `scan` mode inserts statement separators, `layout` keeps comments, and `partial` accepts unfinished
brackets. Each row includes the token kind, line, column, matching bracket index and original spelling.
For rejected input, the row contains the rule, position and message. Use `count` to time scanning
without printing the tokens.
