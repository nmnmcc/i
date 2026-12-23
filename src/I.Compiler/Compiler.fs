// SPDX-License-Identifier: GPL-3.0-or-later

/// The pipeline: source text, syntax tree, macro expansion, type checking, and IL.
module I.Compiler.Compiler

open System
open System.Collections.Generic
open System.IO
open System.Text
open I.Compiler.Check

type Source = { Path: string; Text: string }

/// Reads a source file, which must be valid UTF-8 [3.1].
let load (path: string) : Source =
    let encoding = UTF8Encoding(encoderShouldEmitUTF8Identifier = false, throwOnInvalidBytes = true)
    let bytes = File.ReadAllBytes path
    try
        let start = if bytes.Length >= 3 && bytes[0] = 0xEFuy && bytes[1] = 0xBBuy && bytes[2] = 0xBFuy then 3 else 0
        { Path = path; Text = encoding.GetString(bytes, start, bytes.Length - start) }
    with :? DecoderFallbackException ->
        raise (CompileError("3.1", $"'{path}' is not valid UTF-8.", None))

/// Formats a diagnostic in the form that MSBuild and editors recognize.
let render (sources: Source list) (rule: string) (message: string) (pos: Pos option) : string =
    let id =
        match rule.Split '.' with
        | [| chapter; number |] -> $"I{int chapter:D2}{int number:D2}"
        | _ -> "I0000"
    match pos with
    | Some p when p.File >= 0 && p.File < sources.Length ->
        let source = sources[p.File]
        let header = $"{source.Path}({p.Line},{p.Column}): error {id}: {message}"
        let lines = source.Text.Split '\n'
        if p.Line <= lines.Length then
            let line = lines[p.Line - 1].TrimEnd '\r'
            let margin = String(line |> Seq.truncate (p.Column - 1) |> Seq.map (fun c -> if c = '\t' then '\t' else ' ') |> Array.ofSeq)
            $"{header}{Environment.NewLine}    {line}{Environment.NewLine}    {margin}^"
        else header
    | _ -> $"error {id}: {message}"

let private readResource (name: string) =
    use stream = nonNull (Reflection.Assembly.GetExecutingAssembly().GetManifestResourceStream name)
    use reader = new StreamReader(stream)
    reader.ReadToEnd()

// Negative file numbers mark the sources that are built in.
let private preludeStatements () = Parser.parseFile -1 Check.preludeSource
let private libraryStatements () = Parser.parseFile -2 (readResource "Library.i")

type Checked =
    { Facts: Facts
      Algebra: Algebra
      WellKnown: IReadOnlyDictionary<Def, int>
      /// The scope of the top-level definitions of the program.
      Scope: Env
      /// The program as one expression: the prelude, then the library, then the files.
      Root: Expr }

let private builtinPos = { File = -1; Line = 1; Column = 1 }

/// Checks definitions, and then a final expression in their scope. 'outer' adds blocks between the library and the files.
let private checkStatements (outer: Stmt list list) (statements: Stmt list) (final: Env -> Checker -> Expr) : Checked =
    let algebra = Algebra()
    let facts = Facts()
    let checker = Checker(algebra, facts)
    let prelude = preludeStatements ()
    let library = libraryStatements ()
    let root = Check.prelude checker prelude
    root.Names["%Syntax"] <- root.Names["#Syntax"]
    let blocks = library :: outer
    let enclosing =
        blocks
        |> List.fold (fun env block ->
            let inner, _, _ = checker.Block(block, None, env, None)
            inner) root
    let scope, _, need = checker.Block(statements, None, enclosing, None)
    let last = final scope checker
    let _, lastNeed = checker.Expr(last, scope, None)
    let need = algebra.Merge(need, lastNeed, None)
    if need <> noNeed then
        raise (CompileError("4.14", $"No provider for {algebra.ShowNeed need} at the top level.", None))
    let wellKnown =
        dict [ for statement in prelude do
                   match statement with
                   | TypeDef(_, ("#True" | "#False" | "#Syntax" as n), _, _) ->
                       yield facts.TypeDefs[statement], (match n with "#True" -> 1 | "#False" -> 2 | _ -> 3)
                   | _ -> () ]
    let nested =
        List.foldBack (fun block inner -> Expr(builtinPos, Block(block, inner))) (prelude :: blocks @ [ statements ]) last
    { Facts = facts
      Algebra = algebra
      WellKnown = Collections.ObjectModel.ReadOnlyDictionary wellKnown
      Scope = scope
      Root = nested }

let private emit name (c: Checked) = Emit.assembly name c.Facts c.Algebra c.WellKnown c.Root

/// Parses the files of a program and expands their macros. The files form one block.
let private frontEnd (outer: Stmt list list) (sources: Source list) : Stmt list =
    let statements = sources |> List.mapi (fun i s -> Parser.parseFile i s.Text) |> List.concat
    let evaluate (needed: Stmt list) (value: Expr) =
        checkStatements outer needed (fun _ _ -> value) |> emit ("Macro" + Guid.NewGuid().ToString "N")
    Macro.expand evaluate statements

let private unitValue = Expr(builtinPos, Data [])

/// The entry point is 'main', if the program defines it [5.1].
let private entry (statements: Stmt list) (scope: Env) (checker: Checker) : Expr =
    let position =
        statements |> List.tryPick (function
            | Let(p, pattern, _) when List.contains "main" (Ast.patNames pattern) -> Some p
            | _ -> None)
    match scope.Names.TryGetValue "main" with
    | true, t ->
        let algebra = checker.Algebra
        let result =
            match algebra.Members t with
            | [ FunctionType _ as f ] -> algebra.Apply(f, unitType)
            | _ -> None
        match result with
        | Some(r, need) when need = noNeed && algebra.Fits(r, Union [ unitType; tInt ]) -> ()
        | _ -> raise (CompileError("5.1", $"'main' must have the type () -> () or () -> Int, but it is {algebra.Show t}.", position))
        Expr(builtinPos, Call(Expr(builtinPos, Var "main"), unitValue))
    | _ -> unitValue

/// Parses, expands, and checks a program.
let check (outer: Source list) (sources: Source list) : Checked =
    let outer = outer |> List.map (fun s -> Parser.parseFile -3 s.Text)
    let statements = frontEnd outer sources
    checkStatements outer statements (entry statements)

/// Compiles a program to an assembly image.
let compile (name: string) (outer: Source list) (sources: Source list) : byte[] =
    let outer = outer |> List.map (fun s -> Parser.parseFile -3 s.Text)
    let statements = frontEnd outer sources
    checkStatements outer statements (entry statements) |> emit name

/// Returns each top-level name with its type, in order of definition.
let types (sources: Source list) : (string * string) list =
    let result = check [] sources
    [ for pair in result.Scope.Names -> pair.Key, result.Algebra.Show pair.Value ]

/// Writes the assembly and the files that 'dotnet' needs to run it. Returns the path of the assembly.
let write (directory: string) (name: string) (image: byte[]) (references: string list) : string =
    Directory.CreateDirectory directory |> ignore
    let path = Path.Combine(directory, name + ".dll")
    File.WriteAllBytes(path, image)
    let libraries =
        [ typeof<I.Runtime.Data>.Assembly.Location
          typeof<list<int>>.Assembly.Location ]
    for file in libraries @ references do
        File.Copy(file, Path.Combine(directory, string (Path.GetFileName file)), true)
    let version = Environment.Version
    let configuration =
        $$"""{
  "runtimeOptions": {
    "tfm": "net{{version.Major}}.{{version.Minor}}",
    "framework": { "name": "Microsoft.NETCore.App", "version": "{{version.Major}}.{{version.Minor}}.0" }
  }
}
"""
    File.WriteAllText(Path.Combine(directory, name + ".runtimeconfig.json"), configuration)
    path
