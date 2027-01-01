# SPDX-License-Identifier: GPL-3.0-or-later
"""Check incomplete projects like those an editor sees between keystrokes."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
from random import Random
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
examples = sorted(p.parent for p in Path("examples").glob("*/i.toml"))


def change(text, random):
    tokens = re.findall(r"\w+|\s|[^\w\s]+?(?=$|\w|\s|[()\[\]{}])|[^\w\s]", text)
    for _ in range(random.randrange(1, 4)):
        if len(tokens) < 2:
            break
        at, other = random.randrange(len(tokens)), random.randrange(len(tokens))
        mistake = random.randrange(6)
        if mistake in (1, 2):
            tokens.insert(at, tokens[at if mistake == 1 else other])
        elif mistake == 3:
            tokens[at], tokens[other] = tokens[other], tokens[at]
        elif mistake == 4:
            tokens[at] = tokens[other]
        elif mistake == 5 and not random.randrange(4):
            del tokens[at:]
        else:
            del tokens[at]
    return "".join(tokens)


def check(seed):
    random = Random(seed)
    project = random.choice(examples)
    with TemporaryDirectory() as temp:
        work = Path(temp) / project.name
        shutil.copytree(project, work, ignore=shutil.ignore_patterns("bin", "obj", "publish", ".git"))
        file = random.choice(sorted((work / "src").rglob("*.i")))
        file.write_text(change(file.read_text(), random))
        result = subprocess.run([compiler, "check", work], capture_output=True, timeout=90)
        if result.returncode not in (0, 1) or b"runtime error:" in result.stderr:
            return (seed, project / file.relative_to(work), result.returncode, result.stderr[:1000])


start = int(os.getenv("I_SEED", 0))
count = int(os.getenv("I_MISTAKES", 300))
with ThreadPoolExecutor(max_workers=4) as pool:
    failed = [f for f in pool.map(check, range(start, start + count)) if f]
    assert not failed, failed[:5]
print(f"Checked {count} edited projects from seed {start}")
