# SPDX-License-Identifier: GPL-3.0-or-later
"""Check exact layouts, idempotence and independence from the author's spacing."""
from difflib import unified_diff
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


def run(*args, source="", status=0):
    result = subprocess.run([compiler, "fmt", *args], input=source, capture_output=True, text=True)
    assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
    return result.stdout


def expect(name, actual, expected):
    if actual != expected:
        print("".join(unified_diff(expected.splitlines(True), actual.splitlines(True), name, "formatted")))
        raise AssertionError(name)


def layouts():
    for fixture in re.split("^== ", Path("tests/layouts.txt").read_text(), flags=re.M)[1:]:
        title, program = fixture.split("\n", 1)
        source, expected = program.split("=>\n")
        expect(title, run("-", source=source), expected)
        expect(title, run("-", source=expected), expected)
    expect("trailing spaces", run("-", source="a = 1   \n   \n"), "a = 1\n")
    expect("BOM", run("-", source="\ufeffa= 1\r\nb=2"), "a = 1\nb = 2\n")
    run("--check", "-", source="a=1", status=1)
    run("--check", "-", source="a = 1\n")
    expect("empty input", run("-"), "")
    for data, column in [(b"abc=1\0\n", 1), (b"// \xff", 4), ('a="😀'.encode() + b"\xff", 6)]:
        result = subprocess.run([compiler, "fmt", "-"], input=data, capture_output=True)
        assert result.returncode == 2 and not result.stdout
        assert result.stderr.startswith(f"<stdin>:1:{column}: I0301: ".encode()), result.stderr


def scrambled(source):
    for line in source.splitlines(keepends=True):
        if not line.strip():
            yield line
        elif '"' in line or "//" in line:
            yield "   " + line.strip() + "  \n"
        else:
            yield "  " + line.strip().replace(" ", "   ") + " \t\n"


def files():
    with TemporaryDirectory() as temp:
        folder = Path(temp)
        file = folder / "a.i"
        file.write_text("a=1\n")
        file.chmod(0o751)
        for name in (".hidden", "bin", "obj", "node_modules"):
            (folder / name).mkdir()
            (folder / name / "broken.i").write_text("x = (\n")
        assert run("--check", folder, status=1).strip() == str(file)
        assert file.read_text() == "a=1\n"
        assert run(folder).strip() == str(file)
        assert file.read_text() == "a = 1\n" and file.stat().st_mode & 0o777 == 0o751
        assert not run("--check", folder)
        file.write_text("a = (\n")
        other = folder / "other.i"
        other.write_text("b=2")
        link = folder / "link.i"
        link.symlink_to(other)
        run(link, status=2)
        assert link.is_symlink() and other.read_text() == "b=2"
        assert run(file, other, status=2).strip() == str(other)
        assert file.read_text() == "a = (\n" and other.read_text() == "b = 2\n"
        assert not list(folder.glob(".i.*"))


def repository():
    folders = ["compiler", "examples", "pkgs", "tests/run", "tests/process", "tests/frontend", "tests/inspection", "tools"]
    assert not run("--check", *folders)
    with TemporaryDirectory() as temp:
        folder = Path(temp)
        paths = []
        for name in folders:
            for file in Path(name).rglob("*.i"):
                if set(file.parts) & {"obj", "bin", "node_modules"}:
                    continue
                paths.append(file)
                copy = folder / file
                copy.parent.mkdir(exist_ok=True, parents=True)
                copy.write_text("".join(scrambled(file.read_text())))
        run(folder)
        assert not run("--check", folder)
        for file in paths:
            expect(str(file), (folder / file).read_text(), file.read_text())
        print(f"Checked layout and idempotence of {len(paths)} sources")


if __name__ == "__main__":
    layouts()
    files()
    repository()
