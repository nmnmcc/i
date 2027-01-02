# SPDX-License-Identifier: GPL-3.0-or-later
"""Run the same programs in i and in Go, and compare how long they take.

Pass the names of programs in tests/speed, or none for all. Each runs with one processor and with all of them. The
numbers are the best of several runs, which take turns, because other programs of the computer only ever add time.
The suite does not run this, because its result depends on the computer. It needs Go 1.22 or later.
"""

from pathlib import Path
import os
import subprocess
import sys
import tempfile
import time

root = Path(__file__).parent
compiler = os.getenv("I_COMPILER", str(root.parent / "bin/i"))
rounds = int(os.getenv("I_ROUNDS", "9"))


def build(name, place):
    subprocess.run([compiler, "build", "--release", "-o", place, root / f"speed/{name}.i"], check=True,
                   stdout=subprocess.DEVNULL)
    subprocess.run(["go", "build", "-o", place / f"{name}-go", root / f"speed/{name}.go"], check=True)
    if name == "web":
        subprocess.run(["go", "build", "-o", place / "load", root / "speed/load/load.go"], check=True)
    return [place / name, place / f"{name}-go"]


def run(program, processors):
    limits = {} if processors is None else {"I_PROCESSORS": str(processors), "GOMAXPROCS": str(processors)}
    environment = dict(os.environ, **limits)
    if program.name.removesuffix("-go") == "web":
        return answer(program, environment), ""
    start = time.perf_counter()
    result = subprocess.run([program], env=environment, check=True, stdout=subprocess.PIPE, text=True)
    return time.perf_counter() - start, result.stdout


def answer(program, environment):
    """How long a server takes for 100,000 requests. The program that sends them uses all processors."""
    with subprocess.Popen([program], env=environment, stdout=subprocess.PIPE, text=True) as server:
        try:
            address = server.stdout.readline().strip().removeprefix("http://")
            start = time.perf_counter()
            subprocess.run([program.parent / "load", address], check=True)
            return time.perf_counter() - start
        finally:
            server.kill()


def measure(name, programs, processors):
    found = [[run(program, processors) for program in programs] for _ in range(rounds)]
    if name == "pauses":
        return [min(int(output) for _, output in runs) / 1000 for runs in zip(*found)]
    outputs = {output for runs in found for _, output in runs}
    assert len(outputs) == 1, (name, outputs)
    return [min(spent for spent, _ in runs) * 1000 for runs in zip(*found)]


names = sys.argv[1:] or sorted(file.stem for file in (root / "speed").glob("*.i"))
print(f"{'milliseconds':14}{'i':>9}{'Go':>9}{'i / Go':>8}    with all processors")
with tempfile.TemporaryDirectory() as temporary:
    for name in names:
        programs = build(name, Path(temporary))
        line = f"{name:14}"
        for processors in (1, None):
            ours, theirs = measure(name, programs, processors)
            line += f"{ours:9.1f}{theirs:9.1f}{ours / theirs:8.2f}"
        print(line, flush=True)
