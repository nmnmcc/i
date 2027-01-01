# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare checks that reuse what is known about modules with checks that do not."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
from random import Random
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
projects = sorted(p.parent for p in [*Path("examples").glob("*/i.toml"), *Path("tools").glob("*/i.toml")])
words = re.compile(r'"[^"\n\\]*"|#?[A-Za-z_][\w]*|\b\d+\b|\s+|.', re.S)


def change(text, random):
    """Edit one place so that the file usually still parses."""
    tokens = words.findall(text)
    start = next((i for i, t in enumerate(tokens) if t == ")" and i), 0)
    names = [i for i, t in enumerate(tokens) if i > start and re.match(r"#?[A-Za-z_]", t)]
    values = [i for i, t in enumerate(tokens) if i > start and re.match(r'"|\d', t)]
    kind = random.randrange(5)
    if kind == 0 and values:
        at = random.choice(values)
        tokens[at] = '"text"' if tokens[at][0].isdigit() else "7"
    elif kind == 1 and values:
        at = random.choice(values)
        tokens[at] = "8" if tokens[at][0].isdigit() else '"other"'
    elif kind == 2:
        types = [i for i in names if tokens[i] in ("Int", "String", "Bool", "Float")]
        if types:
            at = random.choice(types)
            tokens[at] = random.choice([t for t in ("Int", "String", "Bool") if t != tokens[at]])
    elif kind == 3:
        lines = text.split("\n")
        del lines[random.randrange(len(lines))]
        return "\n".join(lines)
    elif names:
        tokens[random.choice(names)] = tokens[random.choice(names)]
    return "".join(tokens)


def run(work, cache):
    env = dict(os.environ, I_CACHE=str(cache))
    done = subprocess.run([compiler, "check", work], capture_output=True, timeout=90, env=env)
    return done.returncode, done.stdout, done.stderr


def check(seed, shared, private):
    random = Random(seed)
    project = projects[seed % len(projects)]
    outcomes = []
    with TemporaryDirectory() as temp:
        work = Path(temp) / project.parent.name / project.name
        shutil.copytree(project.parent, work.parent, ignore=shutil.ignore_patterns("bin", "obj", "publish", ".git"))
        # The language server uses the modules of the compiler.
        (Path(temp) / "compiler").symlink_to(Path("compiler").absolute())
        (Path(temp) / "pkgs").symlink_to(Path("pkgs").absolute())
        files = sorted((work / "src").rglob("*.i"))
        for _ in range(3):
            file = random.choice(files)
            before = file.read_text()
            file.write_text(change(before, random))
            for name in (private / "facts").glob("*"):
                name.unlink()
            fresh, known = run(work, private), run(work, shared)
            if fresh != known:
                return seed, str(file.relative_to(temp)), fresh, known
            outcomes.append(fresh[0])
            # Keep a valid edit, so that later ones meet a project with a history.
            if fresh[0]:
                file.write_text(before)
    return outcomes


def extent(cache):
    """Count the modules that are checked after an edit. Each leaves one record."""
    with TemporaryDirectory() as temp:
        work = Path(temp) / "shop"
        (work / "src").mkdir(parents=True)
        (work / "i.toml").write_text('name = "shop"\n')

        def checked(**modules):
            for name, text in modules.items():
                (work / "src" / f"{name}.i").write_text(text)
            before = len(list((cache / "facts").iterdir()))
            code, _, error = run(work, cache)
            assert code == 0, error
            return len(list((cache / "facts").iterdir())) - before

        price = "(\n\tof,\n)\n\nof = (n : Int) {{ {} }}\n"
        main = "(\n\tshop/total,\n)\n\nmain = () {{ print(show(total.sum(1))){} }}\n"
        checked(price=price.format("n * 2"), main=main.format(""),
                total="(\n\tshop/price,\n)\n\n(\n\tsum,\n)\n\nsum = (n : Int) -> Int { arrays.length(arrays.of(price.of(n))) }\n")
        assert checked() == 0
        assert checked(price=price.format("n * 3")) == 1
        assert checked(main=main.format(" // A comment\n")) == 1
        # The result is not written, so a new body can change the interface.
        assert checked(price=price.format("show(n)")) == 3
        assert checked(price=price.format("n * 3")) == 0


start = int(os.getenv("I_SEED", 0))
count = int(os.getenv("I_EDITS", 36))
workers = 4
with TemporaryDirectory() as temp:
    folders = [Path(temp) / str(i) for i in range(workers + 1)]
    for folder in folders:
        (folder / "facts").mkdir(parents=True, mode=0o700)
        folder.chmod(0o700)
    extent(folders[-1])

    def share(i):
        return [check(seed, folders[-1], folders[i]) for seed in range(start + i, start + count, workers)]

    with ThreadPoolExecutor(max_workers=workers) as pool:
        results = [r for group in pool.map(share, range(workers)) for r in group]
failed = [r for r in results if isinstance(r, tuple)]
assert not failed, failed[:3]
outcomes = [code for r in results for code in r]
print(f"Compared {len(outcomes)} edits, {outcomes.count(0)} of them valid, from seed {start}")
