# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the two compilers on the repository, specification and incomplete input."""

from argparse import ArgumentParser
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory

from cases import cases, sources
import relations

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
parser = ArgumentParser(description=__doc__)
parser.add_argument("--bootstrap", type=Path, help="Build the reference with this compiler instead of the C seed.")
options = parser.parse_args()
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
        "a = " + "`" * 4096 + "x",
        "T = { [A] A }[_]", "T = [A, A] A", "value = -000001",
        "f = [A](x : A ? ok(x)) <- (clock : #Clock) -> A { x } & (0) { 1 }",
        "(alias = (add, #T) = tools/math, pkg/lib)\n(#T(..), f)\nf = 1",
        "F = { [A, N] (x : A = _, y = A) <- (..N) -> A }[Int, (#One, #Two)]",
        "f = (..xs, y) { xs }", "T = () -> Int & String",
    )):
        path = directory / f"input{index}.i"
        path.write_text(text)
        yield path
    for index, data in enumerate((
        b'x = "a\0b"', b'\xef\xbb\xbf// \xff', b'x = "ab\xc0\x80"', b'//\xed\xa0\x80',
        b"// \xef\xbf\xbd\xef\xbf", b"// \xf4\x90\x80\x80", '// 🙂\r\n// 🙂 '.encode() + b'\xf0\x90',
    )):
        path = directory / f"bytes{index}.i"
        path.write_bytes(data)
        yield path


def projects(directory):
    yield from (Path("compiler"), Path("tools/pm"), Path("tools/ilsp"), Path("tests/frontend"), Path("tests/inspection"))
    yield from sorted(Path("pkgs").glob("*/i.toml"))
    yield from sorted(path.parent for path in Path("examples").glob("*/i.toml"))
    yield from sorted(Path("tests/run").glob("*.i"))
    for index, (_, program) in enumerate(cases()):
        if "//module " in program:
            root, _ = sources(directory / str(index), program, False)
            yield root
    # Exercise directory traversal, cycle detection, recovery and direct dependencies.
    src = directory / "tree/src"
    src.mkdir(parents=True)
    (src.parent / "i.toml").write_text('name = "tree"\n')
    (src / "main.i").write_text("main = () { () }\n")
    (src / "back").symlink_to(src)
    (src / "alias.i").symlink_to(src / "main.i")
    (src / ".hidden.i").write_text("a = ;")
    (src / "extra.i").write_text("one = 1\nbad = ;\ntwo = 2\nunfinished = f(\nlast = 3")
    yield src.parent
    for name, requirements in (("one", ("two",)), ("two", ("three",)), ("three", ())):
        project = directory / name
        (project / "src").mkdir(parents=True)
        manifest = f'name = "{name}"\n[dependencies]\n'
        for other in requirements:
            manifest += f'{other} = {{ path = "../{other}" }}\n'
        (project / "i.toml").write_text(manifest)
    (directory / "one/src/main.i").write_text("(two/lib, three/lib)\nmain = () { () }")
    (directory / "two/src/lib.i").write_text("(three/lib)\na = lib.b")
    (directory / "three/src/lib.i").write_text("(b)\nb = 1")
    yield directory / "one"


def checked_programs():
    yield Path("compiler")
    for name in ("coroutines", "interop", "languages", "macros", "raytracer", "regex", "tour", "type_inference", "virtual_machine"):
        yield Path("examples") / name
    yield from sorted(Path("tests/run").glob("*.i"))


def resolved(directory):
    yield from checked_programs()
    for index, (_, program) in enumerate(cases()):
        path, _ = sources(directory / str(index), program, False)
        yield path


def run(tool, mode, paths):
    result = subprocess.run([tool, mode, *paths], capture_output=True, timeout=120,
                            env=dict(os.environ, I_LEAKS="1", I_TOOLCHAIN=str(Path.cwd())))
    assert not result.returncode, (tool, mode, paths[0], result.stderr)
    if options.bootstrap or tool != seed:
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
    if options.bootstrap:
        previous = root / "previous"
        subprocess.run([options.bootstrap, "publish", "tests/frontend", "-o", previous], check=True, timeout=180)
        seed = previous / "frontend"
    paths = list(files(root))
    for mode in ("scan", "layout", "partial", "parse", "statements", "quote", "syntax"):
        for index in range(0, len(paths), 80):
            compare(root / "frontend", mode, paths[index:index + 80])
    print(f"Compared tokens, syntax, macro inputs and diagnostics for {len(paths)} inputs in seven modes")
    inputs = list(projects(root))
    for mode in ("load", "all", "runner"):
        compare(root / "frontend", mode, inputs)
    print(f"Compared module graphs and test runners for {len(inputs)} inputs")
    programs = list(resolved(root))
    with ThreadPoolExecutor(max_workers=min(4, os.cpu_count() or 1)) as pool:
        checks = []
        for index in range(0, len(programs), 15):
            for mode in ("resolve", "types"):
                checks.append(pool.submit(compare, root / "frontend", mode, programs[index:index + 15]))
        for project in checked_programs():
            checks.append(pool.submit(compare, root / "frontend", "details", [project]))
        template = root / "string.i"
        template.write_text(r'main = () { print(show(`"\u{41}\n")) }')
        targets = [Path("tests/frontend"), template, *(p for p in checked_programs() if p != Path("compiler"))]
        for target in targets:
            for mode in ("core", "emit"):
                checks.append(pool.submit(compare, root / "frontend", mode, [target]))
        for project in ("examples/tour", "examples/interop", "tests/run/hello.i"):
            checks.append(pool.submit(compare, root / "frontend", "coverage", [Path(project)]))
        for check in checks:
            check.result()
    print(f"Compared references, types and diagnostics for {len(programs)} programs")
    print("Compared local types, numeric operations, exhaustiveness and coverage points")
    print("Compared core and C output for the comparison tool, examples and run tests")
    print("Compared instrumented C for coverage builds")
    for batch in relations.models():
        if options.bootstrap:
            relations.run(batch, [seed, "relations"])
        relations.run(batch, [root / "frontend", "relations"])
    print("Checked type relations and normalization against the finite models")
