# SPDX-License-Identifier: GPL-3.0-or-later
"""Compile both sides of every rule and execute the accepted programs."""

from concurrent.futures import ThreadPoolExecutor
from itertools import chain
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import re
import subprocess
import sys

root = Path(__file__).resolve().parent.parent
compiler = Path(os.environ.get("I_COMPILER", root / "bin/i")).resolve()
inspection = root / "bin/inspection"


def cases():
    rules = set(re.findall(r"^### ([3-7]\.\d+)\. ", (root / "SPEC.md").read_text(), re.M))
    required = {(rule, accepted) for rule in rules for accepted in (True, False)}
    for example in re.split(r"^== ", (root / "tests/cases.txt").read_text(), flags=re.M)[1:]:
        header, program = example.split("\n", 1)
        rule, kind, title = header.split(" ", 2)
        assert rule in rules, f"Unknown rule in {header}"
        assert kind in ("ok", "err") or kind.startswith(("err=", "stop=")), header
        required.discard((rule, kind == "ok"))
        yield header, program
    assert not required, f"Missing examples (rule, accepted): {sorted(required)}"


def write(file, source):
    program, separator, companion = source.partition("//companion\n")
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(program)
    if separator:
        file.with_suffix(".c").write_text(
            '// SPDX-License-Identifier: GPL-3.0-or-later\n#include "native.h"\n' + companion
        )


def sources(directory, program, accepted):
    modules = re.split(r"^//module ", program, flags=re.M)[1:]
    if not modules:
        if "#Timer" in program and "#Timer =" not in program:
            program = "#Timer = (now = () -> Int)\n" + program
        if accepted and not re.search(r"^main\s*[:=]", program, re.M):
            # A script without an entry point still evaluates its definitions.
            body, marker, companion = program.partition("//companion\n")
            program = body + "\nmain = () { () }\n" + marker + companion
        file = directory / "example.i"
        write(file, program)
        return file, "run"
    packages = []
    for module in modules:
        key, source = module.split("\n", 1)
        package, name = key.strip().split("/", 1)
        if package not in packages:
            packages.append(package)
        write(directory / package / "src" / (name + ".i"), source)
    for package in packages:
        manifest = f'name = "{package}"\n'
        if package == packages[0] and len(packages) > 1:
            manifest += "[dependencies]\n"
            for other in packages[1:]:
                manifest += f'{other} = {{ path = "../{other}" }}\n'
        (directory / package / "i.toml").write_text(manifest)
    project = directory / packages[0]
    return project, "test" if any(project.rglob("*_test.i")) else "run"


def example(pair):
    header, program = pair
    rule, kind, _ = header.split(" ", 2)
    rejected = kind.startswith("err")
    with TemporaryDirectory(prefix="i-spec-") as directory:
        file, mode = sources(Path(directory), program, not rejected)

        def launch(*args):
            return subprocess.run(args, cwd=directory, env=dict(os.environ, I_LEAKS="1"),
                                  capture_output=True, text=True, timeout=120)

        try:
            result = launch(compiler, "check" if rejected else mode, file)
            # Some rejected examples are syntax errors. Formatting all other
            # examples must preserve acceptance and the rule of a rejection.
            layout = launch(compiler, "fmt", directory)
            if layout.returncode and not (rejected and layout.returncode == 2):
                return f"{header}\nFailed to format the example\n{layout.stderr}"
            if not layout.returncode and layout.stdout:
                again = launch(compiler, "fmt", "--check", directory)
                if again.returncode:
                    return f"{header}\nUnstable layout\n{again.stdout}{again.stderr}"
                checked = launch(compiler, "check", file)
                if (checked.returncode != (1 if rejected else 0) or
                        re.findall(r"\bI\d{4}:", checked.stderr) != re.findall(r"\bI\d{4}:", result.stderr)):
                    return f"{header}\nFormatting changed the result\n{checked.stderr}"
            if rejected:
                code = kind[4:] if "=" in kind else rule
                diagnostic = "I%02d%02d" % tuple(map(int, code.split(".")))
                codes = re.findall(r"\b(I\d{4}):", result.stderr)
                if result.returncode == 1 and codes == [diagnostic]:
                    return
                reason = f"Expected {diagnostic}"
            elif kind.startswith("stop="):
                if result.returncode not in (0, 99) and result.returncode > 0 and kind[5:] in result.stderr:
                    return
                reason = f"Expected the program to stop with {kind[5:]!r}"
            else:
                checks = re.findall(r"^//: (\w+) : (.*)$", program, re.M)
                if result.returncode == 0 and checks:
                    result = launch(inspection, "types", file, *chain.from_iterable(checks))
                if result.returncode == 0:
                    return
                reason = f"Exit {result.returncode}"
            return f"{header}\n{reason}\n{result.stdout}{result.stderr}".strip()
        except subprocess.TimeoutExpired as error:
            return f"{header}\n{error}"


def check_assertions():
    # The accepted examples only provide true assertions. Exercise wrong
    # types, malformed assertions and missing names as well.
    with TemporaryDirectory(prefix="i-assertions-") as directory:
        file = Path(directory) / "example.i"
        write(file, "x = 1\ny = 2\n")
        result = subprocess.run([inspection, "types", file, "x", "1", "y", "Int", "x", ")", "z", "Int"],
                                capture_output=True, text=True, timeout=30)
        assert result.returncode == 1, result
        assert "y has type 2. Expected Int." in result.stderr, result
        assert "No type for z." in result.stderr, result
        assert "Unmatched closing bracket." in result.stderr, result


if __name__ == "__main__":
    check_assertions()
    selected = [case for case in cases() if len(sys.argv) == 1 or re.search(sys.argv[1], case[0])]
    assert selected, "No matching examples"
    failures = 0
    with ThreadPoolExecutor(max_workers=min(6, os.cpu_count() or 1)) as workers:
        for result in workers.map(example, selected):
            if result:
                print(result, flush=True)
                failures += 1
    print(f"{len(selected) - failures} examples passed, {failures} failed")
    sys.exit(bool(failures))
