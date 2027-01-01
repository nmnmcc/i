# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the type algebra with two independent, finite models."""

from itertools import product
from math import prod
from pathlib import Path
from random import Random
import os
import subprocess

base = "#Leaf=();#Box=[A](value=A);#Two=[A,B](A,B)"
random = Random(1)
# "2" and "y" represent all other integers and strings. A single
# function, marked "!", suffices to distinguish Data from Any.
atoms = [
    ("Int", {"0", "1", "2"}), ("String", {"x", "y"}), ("0", {"0"}),
    ("1", {"1"}), ('"x"', {"x"}), ("Never", set()), ("#Leaf", {"leaf"}),
    ("{() -> ()}", {"!"}),
]


def records(name, fields):
    parts = [values for _, values in fields]
    if prod(map(len, parts)) > 50000:
        raise OverflowError
    return {
        name + "(" + ",".join(key + value for (key, _), value in zip(fields, row) if value) + ")"
        for row in product(*parts)
    }


def make(depth):
    def part():
        return make(depth - 1)

    def small():
        return random.choice([atoms[2], atoms[3], atoms[4], ("{0 | 1}", {"0", "1"})])

    kind = random.randrange(20 if depth else len(atoms))
    if kind < len(atoms):
        return atoms[kind]
    if kind in (10, 11):
        name = "#Box" if kind == 10 else "#Two"
        items = [part() for _ in range(kind - 9)]
        return name + "[" + ", ".join(t for t, _ in items) + "]", records(name, [("", v) for _, v in items])
    if 12 <= kind <= 14:
        a, left = part()
        b, right = part()
        op = "|&-"[kind - 12]
        return "{" + a + " " + op + " " + b + "}", {"|": left | right, "&": left & right, "-": left - right}[op]
    if kind >= 18:
        a, left = part()
        op = "&" if kind == 18 else "-"
        return "{" + a + " " + op + " Data}", {v for v in left if ("!" in v) == (op == "-")}

    # Two positions and the labels a and b can be required. Include
    # witnesses with a further position and labels no type requires.
    items = []
    prefix = []
    for _ in range(random.randrange(2 if kind in (9, 16) else 3)):
        t, values = part()
        prefix.append(("", values))
        items.append(t)
    fields = []
    extras = small() if kind in (15, 16) else None
    for key in "abcd":
        if key in "ab" and random.randrange(3) == 0:
            t, values = part()
            fields.append((key + "=", values))
            items.append(f"{key} = {t}")
        elif key != "d" and kind >= 15 and random.randrange(3) == 0:
            t, values = small() if random.randrange(3) else atoms[5]
            fields.append((key + "=", {""} | values))
            items.append(f"{key} = {t} = _")
        elif extras:
            fields.append((key + "=", {""} | extras[1]))
    result = records("", prefix + fields)
    if kind in (9, 16):
        t, values = make(0) if kind == 9 else small()
        items.append(".." + t)
        for n in range(len(prefix) + 1, 4):
            prefix.append(("", values))
            result.update(records("", prefix + fields))
    if extras:
        items.append(".. = " + extras[0])
    return "(" + ", ".join(items) + ")", result


def question(a, b, *answers, normalize=False):
    code = "".join("." if v is None else str(int(v)) for v in answers).ljust(6, ".")
    return (code + ("+" if normalize else "")) + f"\t{a}\t{b}"


def finite(count):
    tests = []
    fitting = meeting = 0
    for i in range(count):
        if i % 100 == 0:
            tests.append("@" + base)
        while True:
            try:
                a, left = make(2)
                b, right = make(2)
                break
            except OverflowError:
                continue
        data = {v for v in left if "!" not in v}
        fitting += left <= right
        meeting += bool(left & right)
        tests.append(question(a, b, not left, left <= right, bool(left & right),
                              left == data, bool(data), left <= data | right, normalize=True))
    assert not count or 0 < fitting < count and 0 < meeting < count
    return tests


def recursive(count):
    # A value has one of 16 possible answers to "which of T0 through T3
    # contain me?" Close these sets under the three constructors. This
    # enumerates answers for trees of every finite depth, including cases
    # where a type has no finite inhabitants.
    def show(branch):
        kind, a, b = branch
        return ("#Leaf", f"#Box[T{a} - T{b}]", f"#Two[T{a}, T{b}]")[kind]

    names = range(4)
    tests = []
    for _ in range(count):
        shapes = [[(min(2, random.randrange(5)), random.randrange(4), random.randrange(4))
                   for _ in range(random.randrange(1, 5))] for i in names]

        def holding(kind, a=(), b=()):
            return frozenset(i for i in names if any(
                k == kind and (k == 0 or x in a and (y not in a if k == 1 else y in b))
                for k, x, y in shapes[i]))

        found = {holding(0)}
        while True:
            more = found | {holding(1, a) for a in found} | {holding(2, a, b) for a in found for b in found}
            if more == found:
                break
            found = more
        defs = [f"T{i}=" + " | ".join(map(show, shapes[i])) for i in names]
        tests.append("@" + ";".join([base, *defs]))
        for a, b in product(names, repeat=2):
            left = {v for v in found if a in v}
            right = {v for v in found if b in v}
            tests.append(question(f"T{a}", f"T{b}", not left, left <= right, bool(left & right), normalize=True))
            for c in names:
                fits = all(b in v or c in v for v in left)
                tests.append(question(f"T{a}", f"T{b} | T{c}", None, fits))
    return tests


def large():
    defs = [base, "L0=Int", "R0=Int"]
    for name in "LR":
        for depth in range(1, 65):
            inner = f"{name}{depth - 1}"
            defs.append(f"{name}{depth}=({inner},{inner}) | #Box[{inner}]")
    yield "@" + ";".join(defs)
    yield question("L64", "R64", False, True, True)
    yield question("L64", "(R64,R64)", None, False)

    yield "@" + base
    bits = "(" + ",".join(["0 | 1"] * 8) + ")"
    rows = ["(" + ",".join(row) + ")" for row in product("01", repeat=8)]
    yield question(bits, " | ".join(rows), None, True)
    yield question(bits, " | ".join(rows[1:]), None, False)

    yield "@" + base
    for last in ["String", "Int"]:
        labels = [f"l{i} = String = _" for i in range(10, 49)] + [f"l49 = {last} = _"]
        yield question("(.. = String)", "(" + ", ".join(labels + [".. = String"]) + ")",
                       False, last == "String", True)


def boundaries():
    # Include both values outside Data and data outside the family of constructors.
    yield "@" + base + ";Tree=#Leaf | #Two[Tree, Tree];Empty=#Box[Empty]"
    yield question("Tree", "Data", False, True, True, True, True, normalize=True)
    yield question("Tree", "Any - Data", False, False, False, normalize=True)
    yield question("Data", "Tree", False, False, True)
    yield question("Any", "Tree", False, False, True)
    yield question("Empty", "Tree", True, True, False)
    yield question("Tree", "#Two[Tree, Tree] | #Leaf", False, True, True)
    yield question("Tree", "#Two[Tree, Int]", False, False, False)
    # A recursive type can have more tests than there are bits in a word.
    names = [f"#C{i}" for i in range(70)]
    yield "@" + ";".join(name + "=()" for name in names) + ";#Wrap=[A](A);T=#Wrap[T] | " + " | ".join(names)
    yield question("T", "#C69", False, False, True)
    yield question("T", "Data", False, True, True)
    yield question("#Wrap[#C0]", "T", False, True, True)


def models():
    random.seed(1)
    yield finite(4000)
    random.seed(1)
    yield recursive(500)
    yield list(large())
    yield list(boundaries())


def run(lines, command=None):
    if not lines:
        return
    program = command or [os.getenv("I_RELATIONS", "bin/relations")]
    subprocess.run(program, input="\n".join(lines) + "\n", text=True, check=True, timeout=60,
                   env=dict(os.environ, I_LEAKS="1"))


if __name__ == "__main__":
    for batch in models():
        run(batch)
