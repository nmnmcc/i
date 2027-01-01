# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the two front ends on the repository, the specification and incomplete input."""

from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory

from cases import cases, sources

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
seed = Path("bin/reference").absolute()


def files(directory):
    for folder in ("compiler", "examples", "pkgs", "tests", "tools"):
        for path in sorted(Path(folder).rglob("*.i")):
            if not {"obj", "bin", "out", "publish", "node_modules"} & set(path.parts):
                yield path
    for index, (_, source) in enumerate(cases()):
        folder = directory / str(index)
        sources(folder, source, False)
        yield from sorted(folder.rglob("*.i"))
    for index, text in enumerate((
        "\ufeff// π\r\nx = \"🙂\"; x.0.1\r\n",
        "f(#", "{([)}", "f([a, b", ") x", "x = 1.0e-", '"\\u{d800}"',
        '"\\u{110000}"', '"\\u{01zz}"', '"\\u{0000000}"', '"\\t\\x"', "x = \"\t",
        "v = \"a\" // unfinished  ", "1.0e-1000", "1.0e9999", "x = \"\\\n",
        "a =\n" + "(" * 4096 + "x" + ")" * 4096,
    )):
        path = directory / f"input{index}.i"
        path.write_text(text)
        yield path


def run(tool, mode, paths):
    result = subprocess.run([tool, mode, *paths], capture_output=True, timeout=120,
                            env=dict(os.environ, I_LEAKS="1"))
    assert not result.returncode, (tool, mode, paths[0], result.stderr)
    if tool != seed:
        assert result.stderr == b"leaks: 0\n", result.stderr
    return result.stdout


def compare(other, mode, paths):
    expected = run(seed, mode, paths)
    actual = run(other, mode, paths)
    if expected == actual:
        return
    if len(paths) > 1:
        middle = len(paths) // 2
        compare(other, mode, paths[:middle])
        compare(other, mode, paths[middle:])
        raise AssertionError(f"{mode} depends on a preceding file in {paths}")
    start = next((i for i, pair in enumerate(zip(expected, actual)) if pair[0] != pair[1]),
                 min(len(expected), len(actual)))
    window = slice(max(0, start - 50), start + 100)
    raise AssertionError((mode, paths[0], expected[window], actual[window]))


with TemporaryDirectory(prefix="i-front-") as work:
    root = Path(work)
    subprocess.run([compiler, "publish", "tests/frontend", "-o", root], check=True, timeout=180)
    paths = list(files(root))
    for mode in ("scan", "layout", "partial"):
        for index in range(0, len(paths), 80):
            compare(root / "frontend", mode, paths[index:index + 80])
    print(f"Compared tokens, positions, brackets and diagnostics for {len(paths)} inputs in three modes")
