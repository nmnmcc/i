# SPDX-License-Identifier: GPL-3.0-or-later
"""Read the portable core independently of the compiler and check its references."""

import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory


compiler = Path(os.environ.get("I_COMPILER", "bin/i")).absolute()
token = re.compile(r'\(|\)|"(?:[^"\\\n]|\\.)*"|[^\s()"]+')
arity = dict(Program=5, Constructor=3, Place=3, Constant=1, Variable=1, Primitive=1,
             Set=2, Element=1, Field=2, Spread=2, Call=3, Function=3, Branch=4, Block=2,
             Bind=2, Run=1, Get=2, Provide=2, Name=1, Ignore=0, Equal=1, Is=2, Keys=6,
             Part=4, Anything=0, Nothing=0, IsInt=0, IsFloat=0, IsString=0, IsBytes=0,
             IsFunction=0, IsHandle=0, IsData=0, IsLiteral=1, IsArray=1, IsSet=4,
             AnyOf=1, AllOf=1, Not=1, Named=1, Some=1)


def read(source):
    stack, nodes, last = [[]], [], 0
    for item in token.finditer(source):
        assert not source[last:item.start()].strip()
        last = item.end()
        word = item.group()
        if word == "(":
            stack.append([])
        elif word == ")":
            node = stack.pop()
            head = node[0]
            if head in arity:
                assert len(node) == arity[head] + 1, node
            elif head != "Array":
                assert len(node) == 2 and (head.startswith('"') or head.isdigit()), node
            nodes.append(node)
            stack[-1].append(node)
        else:
            stack[-1].append(word)
    assert not source[last:].strip()
    [program], = stack
    return program, nodes


def check(file):
    def exported(*options):
        return subprocess.check_output([compiler, "core", *options, file],
                                       text=True, timeout=90)

    source = exported()
    assert source == exported("--native")
    program, nodes = read(source)
    head, files, constructors, tests, statements, result = program
    assert head == "Program" and result[0] == "Provide"
    assert len(source.splitlines()) == len(statements)
    constructors = {n: name for _, n, name, _ in constructors[1:]}
    assert [constructors[str(i)] for i in range(1, 7)] == [
        '"#True"', '"#False"', '"#Syntax"', '"#Foreign"', '"#Compiler"', '"#Fail"']
    questions = {key for key, _ in tests[1:]}
    assert len(questions) == len(tests) - 1
    variables, declarations = set(), []
    for node in nodes:
        kind = node[0]
        if kind in ("Set", "Keys", "IsSet"):
            assert node[1] == "0" or node[1] in constructors, node
        elif kind == "Name":
            declarations.append(node[1])
        elif kind == "Is" and node[1] != "None":
            declarations.append(node[1][1])
        elif kind == "Branch":
            for name, service in node[3][1:]:
                declarations.append(name)
                assert service in constructors
        elif kind == "Variable":
            variables.add(node[1])
        elif kind == "Named":
            assert node[1] in questions, node
        elif kind == "Place":
            assert -1 <= int(node[1]) < len(files) - 1
        elif kind == "Constructor" and node[3] != "None":
            variables.add(node[3][1])
    assert len(declarations) == len(set(declarations)), file
    assert not variables.difference(declarations), (file, variables.difference(declarations))
    return source


with TemporaryDirectory() as directory:
    file = Path(directory) / "core.i"
    file.write_text(r'''
#Link = (Int, Chain)
Chain = #Link | #None
#Scale = (factor = Int)
times = (n : Int, count : Int = 2) <- (s : #Scale) { n * count * s.factor }
kind = (xs : Any) { xs |> (_ : Chain) { "chain" } & (_) { "other" } }
main = () {
    print(kind(#Link(1, #None())))
    print(show(@if(1 < 2 && 0 == 0, times(3) <- (#Scale(factor = 4)), 0)))
    print("string \"\n\\🌿")
}
''')
    code = check(file)
    assert "(Named " in code and "(Some (Constant 2))" in code
    for name in ("hello", "types", "other_keys", "external", "any"):
        code = check(Path("tests/run") / (name + ".i"))
        if name == "external":
            assert '(Primitive "person_older")' in code
    for name in ("macros", "languages", "lisp"):
        check(Path("examples") / name)
print("Core language passed")
