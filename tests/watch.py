# SPDX-License-Identifier: GPL-3.0-or-later
"""Observe changes to a test, a dependency and the files used by a macro."""

import os
from pathlib import Path
import select
import signal
import subprocess
import time
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


def write(name, text):
    file = root / name
    file.parent.mkdir(parents=True, exist_ok=True)
    stage = root / "next"
    stage.write_text(text, encoding="utf-8")
    stage.replace(file)


def source(body):
    return "(one)\none = () {\n    " + body + "\n}\n"


def expect(*messages):
    global unread
    deadline = time.monotonic() + 40
    for message in messages:
        while message not in unread:
            remaining = deadline - time.monotonic()
            assert remaining > 0 and select.select([child.stdout], [], [], remaining)[0], (message, unread)
            data = os.read(child.stdout.fileno(), 4096)
            assert data, (child.poll(), message, unread)
            unread += data.decode()
        unread = unread.split(message, 1)[1]


def change(name, text, *messages):
    write(name, text)
    expect("Changed: ", name, *messages)


waiting = "Waiting for a change."
with TemporaryDirectory() as folder:
    root = Path(folder).resolve() / "tried"
    write("i.toml", 'name = "tried"\n')
    test = "src/a_test.i"
    good = source("testing.equal(1, 1)")
    write(test, good)
    with subprocess.Popen([compiler, "test", "-w"], cwd=root, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, start_new_session=True) as child:
        unread = ""
        try:
            expect("1 passed", waiting)
            change("i.toml", "name = [", "I0313", waiting)
            change("i.toml", 'name = "tried"\n', "1 passed", waiting)
            change("src/part.h", "/* a header */\n", "1 passed", waiting)
            change("src/part.c", "/* a companion */\n", "1 passed", waiting)
            change(test, source("testing.equal(1, 2)"), "Expected 2, but got 1.", "1 failed", waiting)
            change(test, source("testing.equal(1, two)"), "I0310", "two", waiting)
            change(test, source('testing.real(() <- (clock : #Clock) { print("asleep")\nclock.sleep(600000) })'),
                   "asleep")
            change(test, good, "1 passed", waiting)
            second = "src/b_test.i"
            change(second, good, "2 passed", waiting)
            for item in ["data.txt", "../other.txt"]:
                reader = """(one)
text = (path : String) <- (files : #Files) -> String { files.read(path) }
one = () { testing.equal(@text("PATH"), "1") }
"""
                change(second, reader.replace("PATH", item), item, waiting)
                change(item, "1", "2 passed", waiting)
                change(item, "2", "1 failed", waiting)
            write("../other/i.toml", 'name = "other"\n')
            value = "../other/src/value.i"
            write(value, "(answer)\nanswer = 1\n")
            change("i.toml", 'name = "tried"\n[dependencies]\nother = { path = "../other" }\n', waiting)
            change(second, "(other/value)\n" + source("testing.equal(value.answer, 1)"), "2 passed", waiting)
            write(value, "(answer)\nanswer = 2\n")
            expect("Changed: ", "other/src/value.i", "1 failed", waiting)
            (root / second).unlink()
            expect("Changed: ", second, "1 passed", waiting)
        finally:
            child.send_signal(signal.SIGINT)
            child.wait(timeout=5)
        assert child.returncode == 130, child.returncode
    print("Watched tests, cancellation, compile-time inputs and local dependencies passed")
