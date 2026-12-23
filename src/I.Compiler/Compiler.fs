// SPDX-License-Identifier: GPL-3.0-or-later

/// The pipeline: source text, syntax tree, macro expansion, type checking, and IL.
module I.Compiler.Compiler

open System
open System.Collections.Generic
open System.IO
open System.Text
open I.Compiler.Check

type Source =
    { Path: string
      Text: string
      /// The module path [3.13], or an empty string for a file that is a whole program.
      Module: string
      /// The packages whose modules this file can import.
      Packages: string list }

/// A file that is a whole program.
let script (path: string) (text: string) =
    { Path = path; Text = text; Module = ""; Packages = [] }

/// Reads a source file, which must be valid UTF-8 [3.1].
let load (path: string) : Source =
    let encoding = UTF8Encoding(encoderShouldEmitUTF8Identifier = false, throwOnInvalidBytes = true)
    let bytes = File.ReadAllBytes path
    try
        let start = if bytes.Length >= 3 && bytes[0] = 0xEFuy && bytes[1] = 0xBBuy && bytes[2] = 0xBFuy then 3 else 0
        script path (encoding.GetString(bytes, start, bytes.Length - start))
    with :? DecoderFallbackException ->
        raise (CompileError("3.1", $"'{path}' is not valid UTF-8.", None))

let private readResource (name: string) =
    use stream = nonNull (Reflection.Assembly.GetExecutingAssembly().GetManifestResourceStream name)
    use reader = new StreamReader(stream)
    reader.ReadToEnd()

// Negative file numbers mark the sources that are built in.
let private preludeStatements () = Parser.parseFile -1 Check.preludeSource

/// A module of the standard library, which is an ordinary package that is built into the compiler.
type private LibraryModule =
    { Number: int
      File: Lazy<SourceFile>
      Regions: Region list }

/// The modules of the standard library by their paths, such as 'std/arrays'.
let private standard =
    lazy
        let names =
            Reflection.Assembly.GetExecutingAssembly().GetManifestResourceNames()
            |> Array.filter (fun n -> n.StartsWith("std/", StringComparison.Ordinal))
            |> Array.sortWith (fun a b -> String.CompareOrdinal(a, b))
        readOnlyDict
            [ for index, name in Array.indexed names do
                  let path = name.Substring(0, name.Length - 2)
                  // The path of a region does not end in '.i', so that runtime errors name places of the program only.
                  let text, regions = Regions.split (path.Replace('/', ':')) (readResource name)
                  // Negative numbers, so that no diagnostic or debugging information refers to a file of the program.
                  let number = -10 - index
                  yield path, { Number = number; File = lazy Parser.parseModule number text; Regions = regions } ]

/// What every module imports without writing it.
let private preludeImports = lazy standard.Value["std/prelude"].File.Value.Imports

/// Formats a diagnostic in the form that MSBuild and editors recognize.
let render (sources: Source list) (rule: string) (message: string) (pos: Pos option) : string =
    let message = Modules.display message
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
    | Some p ->
        // A diagnostic in the standard library means that the compiler is wrong, so say where.
        match standard.Value |> Seq.tryFind (fun m -> m.Value.Number = p.File) with
        | Some m -> $"{m.Key}.i({p.Line},{p.Column}): error {id}: {message}"
        | None -> $"error {id}: {message}"
    | None -> $"error {id}: {message}"

type Checked =
    { Facts: Facts
      Algebra: Algebra
      WellKnown: IReadOnlyDictionary<Def, int>
      /// The scope of the top-level definitions of the program.
      Scope: Env
      /// A type as the program writes it in its entry module, with the names that 'Scope' knows.
      Resolve: TypeX -> TypeX
      /// The program as one expression: the prelude, then the library, then the files.
      Root: Expr }

/// The paths of the source files, by their numbers in positions, for the debugging information.
let private paths (sources: Source list) =
    [ for s in sources -> if s.Path = "" then "" else Path.GetFullPath s.Path ]

let private builtinPos = { File = -1; Line = 1; Column = 1 }

/// Checks definitions, and then a final expression in their scope. 'outer' adds blocks between the library and the files.
let private checkStatements (outer: Stmt list list) (statements: Stmt list) (final: Env -> Checker -> Expr) : Checked =
    let algebra = Algebra Interop.holds
    let facts = Facts()
    let checker = Checker(algebra, facts)
    let prelude = preludeStatements ()
    let root = Check.prelude checker prelude
    root.Names["%Syntax"] <- root.Names["#Syntax"]
    let enclosing =
        outer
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
        List.foldBack (fun block inner -> Expr(builtinPos, Block(block, inner))) (prelude :: outer @ [ statements ]) last
    { Facts = facts
      Algebra = algebra
      WellKnown = Collections.ObjectModel.ReadOnlyDictionary wellKnown
      Scope = scope
      Resolve = id
      Root = nested }

/// Debug code keeps the source places of runtime errors. Release code is optimized by the JIT.
type Configuration =
    | Debug
    | Release

let private emit name (configuration: Configuration) (sources: Source list) (c: Checked) =
    Emit.assembly name c.Facts c.Algebra c.WellKnown (paths sources) (configuration = Release) c.Root

type private Program =
    { Statements: Stmt list
      /// The name of the entry point [5.1].
      Main: string
      Resolve: TypeX -> TypeX }

/// The names that every program can use. A definition that uses other names can only use the program's own.
let private builtinNames () =
    set [ "panic"
          for statement in preludeStatements () do
              match statement with
              | Let(_, p, _) -> yield! Ast.patNames p
              | TypeDef(_, n, _, _) -> n
              | Do _ -> () ]

/// The statements that can be checked without the definitions after them: each uses only names that the list defines.
let private selfContained (builtins: Set<string>) (statements: Stmt list) : Stmt list =
    // Operators and the hidden names of the parser are not identifiers.
    let isBuiltin (n: string) =
        builtins.Contains n || not (Char.IsAsciiLetter n[0] || n[0] = '#')
    let rec shrink (statements: Stmt list) =
        let defined =
            set [ for s in statements do
                      match s with
                      | Let(_, p, _) -> yield! Ast.patNames p
                      | TypeDef(_, n, _, _) -> n
                      | Do _ -> () ]
        let kept =
            statements
            |> List.filter (function
                | Let(_, _, e) | Do(_, e) -> Ast.free e |> Set.forall (fun n -> defined.Contains n || isBuiltin n)
                | TypeDef _ -> true)
        if kept.Length = statements.Length then kept else shrink kept
    shrink statements

let private foreignName = Text.RegularExpressions.Regex("^[a-z][a-z0-9_]*$")

/// A region that calls i functions names the class of them.
let private callsImports = Text.RegularExpressions.Regex(@"\bI\s*\.\s*@?([A-Za-z][A-Za-z0-9]*)?")

/// Compiles the regions of one file and returns the statements that stand for them [6.4].
let private weave
    (outer: Stmt list list)
    (expand: Stmt list -> Stmt list)
    (references: string list)
    (regions: Region list)
    (file: int)
    (previous: Stmt list)
    (own: Stmt list)
    (visible: (string * string) list)
    (rename: string -> string)
    : Modules.Woven =
    let inserted = Collections.Generic.List<int * Stmt list>()
    let names = Collections.Generic.List<string>()
    let line statement = (Ast.stmtPos statement).Line
    /// Places the statements of each region after the statements above it.
    let place (statements: Stmt list) =
        let mutable remaining = statements
        [ for at, added in inserted do
              let above, below = remaining |> List.partition (fun s -> line s < at)
              remaining <- below
              yield! above
              yield! added
          yield! remaining ]
    for region in regions do
        let pos = { File = file; Line = region.Line - 1; Column = 1 }
        let add (name: string) =
            if not (foreignName.IsMatch name) then fail "6.4" pos $"'{name}' is not a valid name."
            if names.Contains name then fail "3.10" pos $"'{name}' is defined more than once."
            names.Add name
        let generated =
            match region.Language with
            | "HTML" ->
                if not (foreignName.IsMatch region.Argument) then
                    fail "6.4" pos "An HTML region needs a name, as in '--- HTML page'."
                add region.Argument
                [ Let(pos, Pattern(pos, PName(rename region.Argument)), Expr(pos, Lit(LStr region.Text))) ]
            | name ->
                let language =
                    match Languages.Find name with
                    | Some l -> l
                    | None -> fail "6.4" pos $"The language '{name}' is not known."
                let prefix = previous @ (place own |> List.filter (fun s -> line s < region.Line))
                let prefix = selfContained (builtinNames ()) prefix
                let candidates = visible @ [ for n in names -> n, rename n ]
                let imports, classes =
                    // Typing the definitions above a region takes time, so do it only for a region that calls them or
                    // names one of their nominal types.
                    let uses (name: string) =
                        name.StartsWith '#' && Text.RegularExpressions.Regex.IsMatch(region.Text, $@"\b{name.Substring 1}\b")
                    let refers = callsImports.IsMatch region.Text || candidates |> List.exists (fst >> uses)
                    if prefix.IsEmpty || not refers then [], []
                    else
                        let checked' = checkStatements outer (expand prefix) (fun _ _ -> Expr(builtinPos, Data []))
                        let checker = Checker(checked'.Algebra, Facts())
                        let classes = Collections.Generic.Dictionary<string, Records.Record option>()
                        /// The class of a nominal type whose fields all have .NET types.
                        let rec recordOf (d: Def) : Type option =
                            match classes.TryGetValue d.Name with
                            | true, r -> r |> Option.map (fun r -> r.Type)
                            | _ ->
                                classes[d.Name] <- None
                                match d.Body with
                                | Some(Con(Some _, keys, parts)) when d.Params.IsEmpty ->
                                    let field (key: Key) (part: Ty) =
                                        let name =
                                            match key with
                                            | KLab l -> Names.pascal l
                                            | KPos n -> $"Item{n + 1}"
                                        let clr =
                                            match checked'.Algebra.Members part with
                                            | [ Con(Some inner, _, _) ] when inner.Name <> "#True" && inner.Name <> "#False" ->
                                                recordOf inner
                                            | [ FunctionType([], [ a ]) ] when a.Needs = noNeed ->
                                                checker.ForeignSignature("", part, recordOf)
                                                |> Option.bind (fun s ->
                                                    let types = List.map ForeignTypes.erased s.Parameters
                                                    let shapes = List.map Interop.shapeOf types
                                                    match Interop.shapeOf (ForeignTypes.erased s.Result) with
                                                    | Some result when List.forall Option.isSome shapes ->
                                                        Interop.clrType (Interop.SFunction(List.choose id shapes, result))
                                                    | _ -> None)
                                            | _ ->
                                                checker.ForeignSignature(
                                                    "",
                                                    FunctionType([], [ { Input = unitType; Needs = noNeed; Output = part } ]),
                                                    recordOf)
                                                |> Option.map (fun s -> ForeignTypes.erased s.Result)
                                        clr |> Option.map (fun t -> name, t)
                                    let fields = List.map2 field keys parts
                                    let spelled = [ for f in fields do match f with Some(n, _) -> yield n | None -> () ]
                                    if (List.distinct spelled).Length < spelled.Length then
                                        fail "6.4" pos $"Two labels of '{Modules.display d.Name}' have the same .NET name."
                                    if List.forall Option.isSome fields then
                                        // The constructor takes the labels in the order of the definition.
                                        let written = List.zip keys (List.choose id fields)
                                        let ordered =
                                            d.Written |> List.map (fun key -> written |> List.find (fst >> (=) key) |> snd)
                                        let record = Records.declare d.Name ordered
                                        classes[d.Name] <- Some record
                                        Some record.Type
                                    else None
                                | _ -> None
                        // Declare the classes of the nominal types that the region can name.
                        for source, target in candidates do
                            if source.StartsWith '#' then
                                match checked'.Scope.TryType target with
                                | Some(Named d) -> recordOf d |> ignore
                                | _ -> ()
                        let imports =
                            [ for source, target in candidates do
                                  if foreignName.IsMatch source then
                                      match checked'.Scope.TryName target with
                                      | Some t ->
                                          match checker.ForeignSignature(source, t, recordOf) with
                                          | Some import -> yield import, target
                                          | None -> ()
                                      | None -> () ]
                        imports, [ for r in classes.Values do match r with Some r -> r.Path | None -> () ]
                for spelled, same in imports |> List.groupBy (fun (i, _) -> Names.pascal i.Name) do
                    if same.Length > 1 then
                        let written = String.Join(" and ", [ for i, _ in same -> $"'{i.Name}'" ])
                        fail "6.4" pos $"{written} have the same .NET name, '{spelled}'."
                let references = references @ classes
                Languages.Record(region, List.map fst imports)
                let compiled =
                    try language.Compile(region, List.map fst imports, references) with
                    | RegionError(message, line, column) ->
                        raise (CompileError("6.4", message, Some { File = file; Line = line; Column = column }))
                    | CompileError(rule, message, None) -> raise (CompileError(rule, message, Some pos))
                [ match compiled.Binder with
                  | Some binder ->
                      let arguments = [ for _, target in imports -> Expr(pos, Var target) ]
                      yield Let(pos, Pattern(pos, PWild), Expr(pos, Bind(binder, arguments)))
                  | None -> ()
                  for export in compiled.Exports do
                      match export with
                      | Function(written, method') ->
                          let name = Names.fromDotNet written
                          add name
                          yield Let(pos, Pattern(pos, PName(rename name)), Expr(pos, External method'))
                      | Text(name, value) ->
                          add name
                          yield Let(pos, Pattern(pos, PName(rename name)), Expr(pos, Lit(LStr value))) ]
        inserted.Add((region.Line, generated))
    { Names = Set.ofSeq names; Place = place }

/// The names that occur in a module, and that its regions call. They decide which items of the prelude it imports.
let private usedNames (text: string) (regions: Region list) =
    set [ for m in Text.RegularExpressions.Regex.Matches(text, "#?[A-Za-z][A-Za-z0-9_]*") -> m.Value
          for region in regions do
              for call in callsImports.Matches region.Text do
                  if call.Groups[1].Success then yield Names.fromDotNet call.Groups[1].Value ]

/// Parses the files of a program, links its modules, compiles their regions, and expands macros. The result is one
/// block.
let private frontEnd (outer: Stmt list list) (sources: Source list) : Program =
    let evaluate (needed: Stmt list) (value: Expr) =
        let checkNeeds (scope: Env) (checker: Checker) =
            // The value is the function that runs the macro, whose needs would have no provider.
            match checker.Algebra.Members(fst (checker.Expr(value, scope, None))) with
            | [ FunctionType(_, [ signature ]) ] when signature.Needs <> noNeed ->
                let needs = checker.Algebra.ShowNeed signature.Needs
                raise (CompileError("7.1", $"A macro cannot require services, but this one requires {needs}.", Some(Ast.exprPos value)))
            | _ -> value
        checkStatements outer needed checkNeeds |> emit ("Macro" + Guid.NewGuid().ToString "N") Release []
    let expand = Macro.expand evaluate
    let references = Interop.referencePaths ()
    let files = Dictionary<string, int * Region list>()
    let written =
        sources
        |> List.mapi (fun i s ->
            let text, regions = Regions.split s.Path s.Text
            files[s.Module] <- (i, regions)
            let m : Modules.ModuleSource =
                { Module = s.Module; Packages = "std" :: s.Packages; File = Parser.parseModule i text }
            Modules.withPrelude preludeImports.Value (usedNames text regions) m)
    // The modules of the standard library that the program imports, directly or through one another.
    let library = Collections.Generic.List<Modules.ModuleSource>()
    let rec need (import: Import) =
        match standard.Value.TryGetValue import.Path with
        | true, m when not (files.ContainsKey import.Path) ->
            files[import.Path] <- (m.Number, m.Regions)
            library.Add { Module = import.Path; Packages = [ "std" ]; File = m.File.Value }
            List.iter need m.File.Value.Imports
        | _ -> ()
    for m in written do List.iter need m.File.Imports
    let weave path previous own visible rename =
        let number, regions = files[path]
        weave outer expand references regions number previous own visible rename
    let statements, linked = Modules.link weave (written @ List.ofSeq library)
    // The entry point is in the module of a program that is one file, and otherwise in the 'main' module of the
    // first package, which is the package of the program.
    let root =
        match sources.Head.Module with
        | "" -> ""
        | path -> path.Split('/')[0] + "/main"
    { Statements = expand statements
      Main = (match linked.TryFind root with Some m -> m.Rename "main" | None -> "%none")
      Resolve = (match linked.TryFind root with Some m -> m.Resolve | None -> id) }

let private unitValue = Expr(builtinPos, Data [])

/// The entry point is 'main', if the program defines it [5.1].
let private entry (program: Program) (scope: Env) (checker: Checker) : Expr =
    let position =
        program.Statements |> List.tryPick (function
            | Let(p, pattern, _) when List.contains program.Main (Ast.patNames pattern) -> Some p
            | _ -> None)
    match scope.Names.TryGetValue program.Main with
    | true, t ->
        let algebra = checker.Algebra
        let result =
            match algebra.Members t with
            | [ FunctionType _ as f ] -> algebra.Apply(f, unitType)
            | _ -> None
        match result with
        | Some(r, need) when need = noNeed && algebra.Fits(r, Union [ unitType; tInt ]) -> ()
        | _ -> raise (CompileError("5.1", $"'main' must have the type () -> () or () -> Int, but it is {algebra.Show t}.", position))
        Expr(builtinPos, Call(Expr(builtinPos, Var program.Main), unitValue))
    | _ -> unitValue

let private build (outer: Source list) (sources: Source list) =
    let outer = outer |> List.map (fun s -> Parser.parseFile -3 s.Text)
    let program = frontEnd outer sources
    { checkStatements outer program.Statements (entry program) with Resolve = program.Resolve }

/// Parses, expands, and checks a program.
let check (outer: Source list) (sources: Source list) : Checked = build outer sources

/// Compiles a program to an assembly image.
let compile (configuration: Configuration) (name: string) (outer: Source list) (sources: Source list) : byte[] =
    build outer sources |> emit name configuration sources

/// Returns each top-level name of the program with its type, in order of definition. A name in a module has the
/// module path.
let types (sources: Source list) : (string * string) list =
    let result = check [] sources
    let qualify (name: string) =
        match name.Split '~' with
        | [| n |] -> Some n
        // The modules of the program come first. Those of the standard library are not listed.
        | [| n; number |] when int number < sources.Length -> Some $"{sources[int number].Module}.{n}"
        | _ -> None
    [ for pair in result.Scope.Names do
          match qualify pair.Key with
          | Some name -> yield name, Modules.display (result.Algebra.Show pair.Value)
          | None -> () ]

/// Writes the generated assemblies that a program references, directly or through one another.
let writeGenerated (directory: string) (image: byte[]) : unit =
    let written = Collections.Generic.HashSet<string>()
    let rec follow (image: byte[]) =
        use stream = new MemoryStream(image)
        use reader = new Reflection.PortableExecutable.PEReader(stream)
        let metadata = Reflection.Metadata.PEReaderExtensions.GetMetadataReader reader
        for handle in metadata.AssemblyReferences do
            let reference = metadata.GetString((metadata.GetAssemblyReference handle).Name)
            match Languages.TryImage reference with
            | Some generated when written.Add reference ->
                File.WriteAllBytes(Path.Combine(directory, reference + ".dll"), generated)
                follow generated
            | _ -> ()
    follow image

/// Writes the assembly and the files that 'dotnet' needs to run it. Returns the path of the assembly.
let write (directory: string) (name: string) (image: byte[]) (references: string list) : string =
    Directory.CreateDirectory directory |> ignore
    let path = Path.Combine(directory, name + ".dll")
    File.WriteAllBytes(path, image)
    let libraries =
        [ typeof<I.Runtime.Data>.Assembly.Location
          typeof<list<int>>.Assembly.Location ]
    writeGenerated directory image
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
