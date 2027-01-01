# SPDX-License-Identifier: GPL-3.0-or-later
"""Each example in the style guide is an i program in its canonical layout."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import re
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


def examples():
    for path in sorted(Path("style").glob("*.md")):
        source = path.read_text()
        for section in re.finditer(r"^```i\n(.*?)^```$", source, flags=re.M | re.S):
            line = source.count("\n", 0, section.start()) + 1
            yield f"{path}:{line}", section[1]


def check(example):
    name, source = example
    with TemporaryDirectory() as temp:
        file = Path(temp) / "example.i"
        file.write_text(source)
        for action in (["fmt", "--check"], ["check"]):
            result = subprocess.run([compiler, *action, file], text=True, capture_output=True, timeout=120)
            if result.returncode:
                print(name, " ".join(action), result.stderr.replace(str(file), "example"), flush=True)
                return 1
    return 0


if __name__ == "__main__":
    cases = list(examples())
    assert cases
    with ThreadPoolExecutor(max_workers=min(4, os.cpu_count() or 1)) as workers:
        errors = sum(workers.map(check, cases))
    print(f"Checked {len(cases)} style examples, {errors} errors")
    raise SystemExit(bool(errors))
