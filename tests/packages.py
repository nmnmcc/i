# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the package manager and the compiler together, without a network."""
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


def write(file, text):
    path = root / file
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def git(name, *args):
    return subprocess.check_output(
        ["git", "-C", root / name, *args], text=True, env=env, stderr=subprocess.STDOUT
    ).strip()


def release(name, tag):
    git(name, "init", "-q")
    git(name, "add", ".")
    git(name, "-c", "user.name=i", "-c", "user.email=i@example.org", "commit", "-qm", tag)
    git(name, "tag", "-f", "v" + tag)


def run(*args, error=None, **variables):
    result = subprocess.run(
        [compiler, *args], cwd=root, env={**env, **variables}, text=True,
        capture_output=True, timeout=120
    )
    if result.returncode != (1 if error else 0) or (error and error not in result.stderr):
        raise AssertionError(f"i {' '.join(args)} ({result.returncode})\n{result.stdout}{result.stderr}")
    return result.stdout, result.stderr.replace("leaks: 0\n", "")


def dependency(name, version):
    return f'{name} = {{ git = "{(root / name).as_uri()}", version = "{version}" }}\n'


def shade(text, tag):
    write("shades/src/shades.i", f'(shade)\nshade = () {{ "{text}" }}\n')
    release("shades", tag)


def repositories():
    write("shades/i.toml", 'name = "shades"\n')
    shade("light", "1.0.0")
    shade("dark", "1.1.0")
    write("colors/i.toml", 'name = "colors"\n[dependencies]\n' + dependency("shades", "^1.0.0"))
    write("colors/src/colors.i", '(shades/shades)\n(red)\nred = () { "red, " <> shades.shade() }\n')
    release("colors", "1.0.0")
    initial = 'name = "app"\n[dependencies]\n' + dependency("colors", "^1.0.0")
    write("app/i.toml", initial)
    source = "(colors/colors)\nmain = () { print(colors.red()) }\n"
    write("app/src/main.i", source)
    lock = root / "app/i.lock"
    cache = root / "cache"
    run("check", "app", error="Run 'i lock'.")
    run("lock", "app", I_PACKAGES="relative", error="I_PACKAGES must be an absolute path")
    run("fetch", "app", error="Run 'i lock'.")

    # Commands run in git hooks must leave their parent repository alone.
    before = git("colors", "show", "-s"), git("colors", "status", "--porcelain")
    database = root / "colors/.git"
    _, log = run("lock", "app", GIT_DIR=str(database), GIT_INDEX_FILE=str(database / "index"))
    assert "Locked 'shades' '1.1.0'" in log, log
    assert before == (git("colors", "show", "-s"), git("colors", "status", "--porcelain"))
    assert run("why", "shades", "--project=app")[0] == "app -> colors 1.0.0 -> shades 1.1.0\n"
    assert "(through colors)" in run("list", "--project", "app")[0]

    # Imports never leak through another package's dependencies.
    write("app/src/main.i", "(shades/shades)\nmain = () { print(shades.shade()) }\n")
    run("check", "app", error="direct dependency")
    write("app/src/main.i", source)

    # A new version and a moved tag both leave an existing lock alone.
    shade("pale", "1.2.0")
    shade("moved", "1.1.0")
    assert run("lock", "app/i.toml") == ("", "")
    shutil.rmtree(cache)
    output, log = run("run", "app")
    assert output == "red, dark\n" and "Fetching " in log, (output, log)

    write("app/i.toml", initial + dependency("shades", "^1.2.0"))
    run("run", "app", error="Run 'i lock'.")
    assert "Changed 'shades' from '1.1.0' to '1.2.0'" in run("lock", "app")[1]
    assert run("run", "app")[0] == "red, pale\n"
    recorded = lock.read_text()
    lock.write_text(re.sub(r"sha256:[0-9a-f]", lambda m: "sha256:" + ("0" if m[0][-1] != "0" else "1"), recorded, count=1))
    shutil.rmtree(cache)
    run("fetch", "app", error="has other files than i.lock records")
    lock.write_text(recorded)

    write("app/i.toml", initial + dependency("shades", "^2.0.0"))
    run("lock", "app", error="'colors 1.0.0' asks for '^1.0.0'")
    assert lock.read_text() == recorded
    write("own/i.toml", 'name = "shades"\n')
    write("own/src/shades.i", '(shade)\nshade = () { "local" }\n')
    write("app/i.toml", initial + '[overrides]\nshades = { path = "../own" }\n')
    run("lock", "app")
    assert 'name = "shades"' not in lock.read_text()
    assert run("run", "app")[0] == "red, local\n"


def commands():
    write("edits/i.toml", 'name = "edits" # keep this\n')
    write("lib/i.toml", 'name = "lib"\n')
    write("lib/src/lib.i", '(message)\nmessage = () { "local" }\n')
    manifest = root / "edits/i.toml"
    lock = root / "edits/i.lock"
    url = (root / "shades").as_uri()
    run("add", url, "./lib", "jose", "--project", "edits")
    assert manifest.read_text() == (
        'name = "edits" # keep this\n\n[dependencies]\n'
        f'shades = {{ git = "{url}", version = "^1.2.0" }}\n'
        'lib = { path = "../lib" }\njose = { toolchain = true }\n'
    ), manifest.read_text()
    write("edits/src/main.i", "(lib/lib, shades/shades)\nmain = () { print(lib.message() <> shades.shade()) }\n")
    assert run("run", "edits")[0] == "localpale\n"
    shade("blue", "1.3.0")
    run("update", "shades", "--project", "edits")
    assert run("run", "edits")[0] == "localblue\n"
    assert "jose" in run("list", "--project", "edits")[0]
    before = manifest.read_bytes(), lock.read_bytes()
    run("add", "shades@^9.0.0", "--project", "edits", error="9.0.0")
    assert before == (manifest.read_bytes(), lock.read_bytes())
    run("remove", "shades", "--project", "edits")
    assert "shades" not in manifest.read_text() and not lock.exists()
    run("add", "shades", "--project", "edits", error="No dependency")
    run("add", "std", "--project", "edits", error="every program")


def compile_time():
    write("repo/nested/i.toml", 'name = "readers"\n')
    write("repo/nested/data.txt", "data")
    write("outside.txt", "private")
    write("reader/i.toml", 'name = "reader"\n')
    write("reader/src/main.i", '(readers/readers)\nmain = () { print(readers.value()) }\n')
    paths = ["data.txt", str(root / "outside.txt"), "../outside.txt", "src/../../outside.txt"]
    for n, path in enumerate(paths):
        write("repo/nested/src/readers.i",
              '((#Files) = std/system/files)\n(value)\n'
              'read = (path : String) <- (files : #Files) -> String { files.read(path) }\n'
              f'value = () {{ @read("{path}") }}\n')
        release("repo", f"1.{n}.0")
        git("repo", "tag", f"nested/v1.{n}.0")
        if n == 0:
            run("add", (root / "repo").as_uri(), "--directory", "nested", "--project", "reader")
            assert run("run", "reader")[0] == "data\n"
        else:
            run("update", "--project", "reader")
            run("run", "reader", error="cannot read outside its package")



with TemporaryDirectory(prefix="packages ") as temp:
    root = Path(temp).resolve()
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(I_PACKAGES=str(root / "cache"), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_ALLOW_PROTOCOL="file", I_LEAKS="1")
    repositories()
    commands()
    compile_time()
    print("Package graph, lock, cache, commands and compile-time reads passed")
