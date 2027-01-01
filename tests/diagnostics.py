# SPDX-License-Identifier: GPL-3.0-or-later
"""Check the wording and locations of diagnostics for common mistakes."""

import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
cases = re.split("^== ", Path("tests/diagnostics.txt").read_text(), flags=re.M)[1:]

with TemporaryDirectory() as work:
    source = Path(work) / "error.i"
    for case in cases:
        title, program = case.split("\n", 1)
        code, message = title.split(" ", 1)
        if "^" in program:
            statement = "\t_ = " + program
            where = (2, 1 + statement.index("^"))
            program = "main = () {\n" + statement.replace("^", "") + "\t()\n}\n"
        else:
            where = None
        source.write_text(program)
        result = subprocess.run([compiler, "check", source], capture_output=True, text=True, timeout=60)
        errors = re.findall(r"^.*?:(\d+):(\d+): (I\d{4}): (.*)$", result.stderr, re.M)
        assert result.returncode == 1 and len(errors) == 1, (program, result)
        line, column, found, text = errors[0]
        assert not where or (int(line), int(column)) == where, (program, where, line, column)
        assert (found, text) == (code, message), (program, title, result.stderr)

print(f"Checked the messages for {len(cases)} common mistakes")
