# SPDX-License-Identifier: GPL-3.0-or-later
"""Check the source licenses, distribution notices and example inventory."""

from pathlib import Path
import re


def sources():
    folders = ("compiler", "runtime", "pkgs", "tools", "tests", "examples", "build-aux")
    for name in folders:
        for file in Path(name).rglob("*"):
            if {"obj", "bin", "out", "publish", "node_modules"} & set(file.parts):
                continue
            if file.suffix in {".i", ".c", ".h", ".sh", ".awk", ".py"}:
                yield file


def licenses():
    for file in sources():
        with file.open(encoding="utf-8") as source:
            first = source.readline()
            if first.startswith("#!"):
                first = source.readline()
        license = "SPDX-License-Identifier: GPL-3.0-or-later"
        if file.parts[0] in {"runtime", "pkgs"} or file == Path("compiler/foundation.i"):
            license += " WITH AdditionRef-i-runtime-exception"
        assert first.strip().endswith(license), (file, first)

    notices = Path("THIRD-PARTY-NOTICES.md").read_text()
    names = re.findall(r"^\| (\w+) [^|]+ \|", notices, re.M)
    names = {name.upper().removeprefix("LIB") for name in names}
    archives = [line.split() for line in Path("build-aux/sources").read_text().splitlines()
                if line and not line.startswith("#")]
    for name, checksum, url in archives:
        assert name in names or name == "TOML" and "TOMLC17" in names, name
        assert re.fullmatch("[a-f0-9]{64}", checksum) and url.startswith("https://"), name
    assert len(names) == len(archives) == len({entry[0] for entry in archives}), names


def programs():
    runs = Path("tests/run")
    assert {p.stem for p in runs.glob("*.i")} == {p.stem for p in runs.glob("*.out")}
    for manifest in Path("examples").glob("*/i.toml"):
        folder = manifest.parent
        assert (folder / "README.md").is_file(), folder
        assert (folder / "expected.out").is_file(), folder
        assert list((folder / "src").rglob("*.i")), folder


licenses()
programs()
print("Source licenses, distribution notices and example files passed")
