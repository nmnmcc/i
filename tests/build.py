# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise native build inputs, reuse, concurrent builds and process lifetime."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import select
import signal
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


def write(name, text):
    file = root / name
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text, encoding="utf-8")
    return file


def command(*args, status=0, **variables):
    result = subprocess.run([compiler, *args], cwd=root, env={**env, **variables}, timeout=120,
                            capture_output=True, text=True)
    assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
    return result.stdout, result.stderr


def compiled():
    return {p.name: p.stat().st_mtime_ns for p in (root / "cache/programs").iterdir()}


def inputs():
    write("parts/i.toml", 'name = "parts"\n')
    write("parts/src/reader.i", """(contents, names, title)
contents = (path : String) <- (files : #Files) -> String { files.read(path) }
names = (path : String) <- (files : #Files) -> Array[String] { files.list(path) }
title = @contents("title.txt")
""")
    write("parts/title.txt", "One")
    write("shop/i.toml", 'name = "shop"\n[dependencies]\nparts = { path = "../parts" }\n')
    write("shop/src/main.i", """(parts/reader)
greeting = @reader.contents("greeting.txt")
pages = @reader.names("pages")
main = () { print(reader.title <> ": " <> greeting <> " " <> show(pages)) }
""")
    greeting = write("shop/greeting.txt", "hello")
    write("shop/pages/a.html", "")
    initial = 'One: hello arrays.of("a.html")\n'
    assert command("run", "shop")[0] == initial
    before = compiled()
    assert before and command("run", "shop")[0] == initial and before == compiled()
    write("shop/greeting.txt", "bye")
    os.utime(greeting, (0, 0))
    write("shop/pages/b.html", "")
    write("parts/title.txt", "Two")
    changed = 'Two: bye arrays.of("a.html", "b.html")\n'
    assert command("run", "shop")[0] == changed
    assert before != compiled()
    before = compiled()
    write("shop/pages/a.html", "irrelevant")
    assert command("run", "shop")[0] == changed and before == compiled()
    greeting.rename(root / "shop/moved.txt")
    _, error = command("run", "shop", status=1)
    assert ":2:" in error and "I0701" in error and "greeting.txt" in error, error
    (root / "shop/moved.txt").rename(greeting)
    assert command("run", "shop", I_CACHE="off")[0] == changed


def evaluators():
    # The same closed syntax layout needs one evaluator per compilation,
    # even without a disk cache. Calls still have distinct arguments and reads.
    write("words/i.toml", 'name = "words"\n')
    write("words/src/parts.i", """(pair)
pair = (first : #Syntax, second : #Syntax) <- (files : #Files) -> #Syntax {
    name = syntax.name_of(first)
    prefix = @if(name == "read", files.read("prefix"), "")
    syntax.text(prefix <> name <> syntax.name_of(second))
}
""")
    source = """(words/parts)
main = () {
    print(@parts.pair(one, two))
    print(@parts.pair(read, file))
    print(@parts.pair(three, four))
    print(@parts.pair(second = two, first = one))
}
"""
    write("words/src/main.i", source)
    write("words/prefix", "A ")
    log = root / "evaluators"
    cc = "/usr/bin/clang" if os.uname().sysname == "Darwin" else "clang"
    wrapper = write("count-cc", f"""#!/bin/sh
for arg in "$@"; do
    case "$arg" in */libexpand.a) echo evaluator >> evaluators ;; esac
done
exec {cc} "$@"
""")
    wrapper.chmod(0o700)
    opts = dict(CC=str(wrapper))
    expected = "onetwo\nA readfile\nthreefour\nonetwo\n"
    assert command("run", "words", I_CACHE="off", **opts)[0] == expected
    assert log.read_text().splitlines() == ["evaluator", "evaluator"]
    assert command("run", "words", **opts)[0] == expected
    write("words/prefix", "B ")
    assert command("run", "words", **opts)[0] == expected.replace("A ", "B ")
    write("words/src/main.i", source.replace("three, four", "three, other = four"))
    _, error = command("check", "words", status=1, **opts)
    assert "other" in error, error


def external_functions():
    # The library list belongs to the module. Only the used binding needs
    # a prototype and an implementation.
    write("native.i", '''unused : () -> Int = @extern("unused_entry", "test-1.0")
echo : (Int) -> Int = @extern("sample_echo", "test-1.0", "test+2", pure = #True())
twice = (n : Int) { n + n }
main = () { print(show(echo(twice(21)))) }
''')
    code, _ = command("emit", "native.i")
    assert "extern I sample_echo(I,Services *);" in code and "=sample_echo(" in code
    assert "unused_entry" not in code
    # GCC takes a second statement on the line of an 'if' for a mistake, and some packages of i build with it.
    assert not re.search(r"^if\(.*\);if\(", code, re.M)
    # It also wants a function that is always written in place to be declared inline.
    assert "static inline __attribute__((always_inline)) Entry " in code
    assert not re.search(r"^static (?!inline ).*always_inline", code, re.M)
    pkg = write("pkg-config", '#!/bin/sh\nprintf "%s\\n" "$@" > requested\n')
    pkg.chmod(0o700)
    path = f"{root}:{env['PATH']}"
    write("native.c", 'I sample_echo(I value, Services *s) { return value; }\n')
    assert command("run", "native.i", PATH=path)[0] == "42\n"
    assert (root / "requested").read_text().splitlines() == ["--cflags", "--libs", "test-1.0", "test+2"]
    write("native.c", 'I sample_echo(Services *s) { return i_int(0); }\n')
    _, error = command("build", "native.i", PATH=path, status=1)
    assert "conflicting types" in error and "sample_echo" in error, error


def together():
    write("hello.i", 'main = () { print("built") }\n')
    with ThreadPoolExecutor(max_workers=4) as group:
        outputs = list(group.map(lambda _: command("run", "hello.i"), range(4)))
        assert all(o[0] == "built\n" for o in outputs), outputs
        list(group.map(lambda _: command("build", "hello.i", "-o", "build folder"), range(4)))
    assert subprocess.check_output([root / "build folder/hello"]) == b"built\n"
    assert list((root / "build folder").iterdir()) == [root / "build folder/hello"]


def eviction():
    directory = root / "cache/programs"
    oldest = directory / ("A" * 32)
    with oldest.open("wb") as file:
        file.truncate(256 * 1024 * 1024)
    os.utime(oldest, (0, 0))
    other = directory / "unrelated"
    other.write_text("keep")
    write("hello.i", 'main = () { print("new") }\n')
    assert command("run", "hello.i")[0] == "new\n"
    assert not oldest.exists() and other.read_text() == "keep"
    before = compiled()
    assert command("run", "hello.i")[0] == "new\n" and before == compiled()


def cache_fallback():
    # A disabled or unusable cache must not prevent ordinary builds.
    target = root / "unused"
    target.mkdir()
    alias = root / "alias"
    alias.symlink_to(target, target_is_directory=True)
    assert command("run", "hello.i", I_CACHE=str(alias))[0] == "new\n"
    assert not list(target.iterdir())
    target.chmod(0o770)
    assert command("run", "hello.i", I_CACHE=str(target))[0] == "new\n"
    assert not list(target.iterdir())
    target.chmod(0o700)
    assert command("run", "hello.i", I_CACHE="unused")[0] == "new\n"
    assert not list(target.iterdir())


def replace_compiler():
    opts = dict(CC="test-cc", PATH=f"{root}:{env['PATH']}")
    cc = "/usr/bin/clang" if os.uname().sysname == "Darwin" else "clang"
    wrapper = write("test-cc", f'#!/bin/sh\nexec {cc} "$@"\n')
    wrapper.chmod(0o700)
    assert command("run", "hello.i", **opts)[0] == "new\n"
    wrapper.write_text("#!/bin/sh\necho 'replaced' >&2\nexit 1\n")
    assert "replaced" in command("run", "hello.i", status=1, **opts)[1]


def signals():
    write("stop/i.toml", 'name = "stop"\n')
    serve = """main = () <- (clock : #Clock) {
    ensure(() {
        server.serve((_ : #Request) { http.empty() }, (_address : String) {
            console.print_error("serving")
            clock.sleep(60000)
            print("slept through the signal")
        })
    }, () { print("cleaned up") })
}
"""
    wait = """main = () <- (clock : #Clock) {
    ensure(() {
        console.print_error("running")
        clock.sleep(60000)
    }, () {
        console.print_error("cleaning up")
        clock.sleep(60000)
    })
}
"""
    for source, signum, lines, expected in [
        (serve, signal.SIGTERM, ["serving"], "cleaned up\n"),
        (wait, signal.SIGINT, ["running", "cleaning up"], ""),
    ]:
        write("stop/src/main.i", source)
        with subprocess.Popen([compiler, "run", "stop"], cwd=root, env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True) as child:
            try:
                for line in lines:
                    assert select.select([child.stderr], [], [], 30)[0], line
                    actual = child.stderr.readline()
                    assert actual.strip() == line, actual
                    child.send_signal(signum)
                output, errors = child.communicate(timeout=10)
                assert child.returncode == 128 + signum and output == expected, (child.returncode, output, errors)
            finally:
                if child.poll() is None:
                    os.killpg(child.pid, signal.SIGKILL)

    # A signal can arrive while the processors still start.
    write("stop/src/main.i", serve)
    command("build", "stop")
    for _ in range(100):
        with subprocess.Popen([root / "stop/bin/stop"], env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as child:
            try:
                assert child.stderr.readline() == "serving\n"
                child.terminate()
                output, errors = child.communicate(timeout=10)
                assert child.returncode == 143 and output == "cleaned up\n", (child.returncode, output, errors)
            finally:
                child.kill()


with TemporaryDirectory(prefix="i native ") as temp:
    root = Path(temp).resolve()
    env = dict(os.environ, I_CACHE=str(root / "cache"), I_LEAKS="1", TMPDIR=str(root))
    assert command("--version") == (Path("VERSION").read_text(), "")
    signals()
    inputs()
    evaluators()
    external_functions()
    together()
    eviction()
    cache_fallback()
    replace_compiler()
    assert not list(root.glob(".i.*")), list(root.glob(".i.*"))
    print("Build inputs, concurrent output and signal handling passed")
