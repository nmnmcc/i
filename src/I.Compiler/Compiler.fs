// SPDX-License-Identifier: GPL-3.0-or-later

/// The pipeline: source text, syntax tree, macro expansion, type checking, and IL.
module I.Compiler.Compiler

open System
open System.Collections.Generic
open System.IO
open System.Text
open I.Compiler.Check

type private Source = Project.Source

// Negative file numbers mark the sources that are built in.
let private preludeStatements () = Parser.parseFile -1 Check.preludeSource

/// The modules of the standard library, which lies beside the compiler.
let private standard = lazy (Project.load false (Project.bundled "std")).Sources

/// Every package depends on 'std' [3.14]. A project lists it like any dependency; a program that is one file gets it
/// here.
let private withStandard (sources: Source list) =
    if sources |> List.exists (fun s -> Project.packageOf s.Module = "std") then sources
    else sources @ standard.Value

/// The module that runs programs [5.1].
let private hostModule = "std/host"

/// The module that runs tests [5.7].
let private testingModule = "std/testing"

/// The compiler is recursive, so run it on a thread with a large stack.
let onLargeStack (work: unit -> 'a) : 'a =
    let mutable result = None
    let thread =
        Threading.Thread(
            (fun () ->
                result <-
                    Some(
                        try Ok(work ())
                        with e -> Error e)),
            256 * 1024 * 1024)
    thread.Start()
    thread.Join()
    match result.Value with
    | Ok value -> value
    | Error e -> raise e

/// Formats a diagnostic in the form that MSBuild and editors recognize.
let render (sources: Source list) (rule: string) (message: string) (pos: Pos option) : string =
    let sources = withStandard sources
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
    | _ -> $"error {id}: {message}"

type Checked =
    { Facts: Facts
      Algebra: Algebra
      WellKnown: IReadOnlyDictionary<Def, int>
      /// The scope of the top-level definitions of the program.
      Scope: Env
      /// A type as the program writes it in its entry module, with the names that 'Scope' knows.
      Resolve: TypeX -> TypeX
      /// The program as one expression: the prelude, then the library, then the files.
      Root: Expr
      /// The names that the files of the program bind or import and never use, in the order of the files.
      Unused: (string * string * Pos) list
      /// The statements of the program that macros ran while it was compiled, if the program notes what runs.
      Reached: Set<Pos> }

/// The paths of the source files, by their numbers in positions, for the debugging information, which has no places in
/// the packages of the toolchain.
let private paths (sources: Source list) =
    [ for s in sources ->
          if s.Path = "" then Some ""
          elif Project.isBundled s.Path then None
          else Some(Path.GetFullPath s.Path) ]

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
        // The place of the first value that uses a service. Writing a function uses none.
        let position =
            statements |> List.tryPick (function
                | Let(_, _, Expr(_, Fn _))
                | TypeDef _ -> None
                | Let(p, _, value)
                | Do(p, value) ->
                    try if snd (checker.Expr(value, scope, None)) <> noNeed then Some p else None
                    with :? CompileError -> None)
        let message =
            $"A top-level value cannot use a service, but this needs {algebra.ShowNeed need}. Use the service in a function."
        raise (CompileError("4.14", message, position))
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
      Root = nested
      Unused = []
      Reached = Set.empty }

/// Debug code keeps the source places of runtime errors. Release code is optimized by the JIT.
type Configuration =
    | Debug
    | Release

/// The files of whose statements a program notes that they have run. A debug build of the tests does so for the files of
/// the package, but not for those of the tests [5.7].
let private covered (configuration: Configuration) (sources: Source list) : string option list =
    match configuration, sources with
    | Debug, root :: _ when sources |> List.exists (fun s -> Project.isTest s.Module) ->
        [ for s in sources ->
              let package = Project.packageOf s.Module
              if package <> Project.packageOf root.Module || Project.isTest s.Module then None
              else Some $"src/{s.Module.Substring(package.Length + 1)}.i" ]
    | _ -> []

let private emit name (configuration: Configuration) (sources: Source list) (covered: string option list) (c: Checked) =
    Emit.assembly name c.Facts c.Algebra c.WellKnown (paths sources) (configuration = Release) covered c.Reached c.Root

type private Program =
    { Statements: Stmt list
      /// The statements that macros ran, among those of which the program notes it.
      Reached: Set<Pos>
      /// The name of the entry point, if the program has one [5.1].
      Entry: string option
      /// The tests of the package [5.7]: how each is called in a report, its name, and where it is exported.
      Tests: (string * string * Pos) list
      /// The name of an export of a library module that runs the program or its tests.
      Linked: string -> string -> string
      Resolve: TypeX -> TypeX
      /// The files of the program as they are written, each with its module path and the names that its regions call.
      Written: (string * SourceFile * string list) list
      /// The module with the entry point.
      Root: string }

/// The names that every program can use. A definition that uses other names can only use the program's own.
let private builtinNames () =
    set [ "panic"
          for statement in preludeStatements () do
              match statement with
              | Let(_, p, _) -> yield! Ast.patNames p
              | TypeDef(_, n, _, _) -> n
              | Do _ -> () ]

/// Whether every program has a name. Operators and the hidden names of the parser are not identifiers.
let private isBuiltin (builtins: Set<string>) (name: string) =
    builtins.Contains name || not (Char.IsAsciiLetter name[0] || name[0] = '#')

/// The statements that can be checked without the definitions after them: each uses only names that the list defines.
let private selfContained (builtins: Set<string>) (statements: Stmt list) : Stmt list =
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
                | Let(_, _, e) | Do(_, e) -> Ast.free e |> Set.forall (fun n -> defined.Contains n || isBuiltin builtins n)
                | TypeDef _ -> true)
        if kept.Length = statements.Length then kept else shrink kept
    shrink statements

/// The statements that the types of some names depend on: all types, which cost little, and the definitions of the
/// names and of what these use.
let private reaching (names: string list) (statements: Stmt list) : Stmt list =
    let definitions =
        dict [ for s in statements do
                   match s with
                   | Let(_, p, _) -> for n in Ast.patNames p -> n, s
                   | _ -> () ]
    let reached = Collections.Generic.HashSet<Stmt>(HashIdentity.Reference)
    let rec reach (name: string) =
        match definitions.TryGetValue name with
        | true, (Let(_, _, value) as s) when reached.Add s -> Seq.iter reach (Ast.free value)
        | _ -> ()
    List.iter reach names
    statements |> List.filter (function TypeDef _ -> true | s -> reached.Contains s)

let private foreignName = Text.RegularExpressions.Regex("^[a-z][a-z0-9_]*$")

/// A call of an i function from a region, such as 'I.Name'. The namespace 'I.Runtime' is not one.
let private callsImports =
    Text.RegularExpressions.Regex(@"(?<![\w.:]|\busing\s+|\bstatic\s+|\bopen\s+)I\s*\.\s*@?([A-Za-z][A-Za-z0-9]*)?")

/// The names of the i functions that a region calls. One is empty if it is not written yet.
let private calledBy (region: Region) : string list =
    [ for call in callsImports.Matches region.Text ->
          if call.Groups[1].Success then Names.fromDotNet call.Groups[1].Value else "" ]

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
                let imports, classes =
                    // Typing the definitions above a region takes time, so only those count that the region mentions.
                    let every = visible @ [ for n in names -> n, rename n ]
                    let called = [ for name in calledBy region -> Names.pascal name ]
                    // Somebody who types a name wants to choose from all.
                    let unfinished = called |> List.exists (fun name -> not (List.exists (fst >> Names.pascal >> (=) name) every))
                    let mentioned (name: string) =
                        if name.StartsWith '#' then
                            // A qualified name, such as 'System.Console', is not the class of '#Console'.
                            Text.RegularExpressions.Regex.IsMatch(region.Text, $@"(?<![\w.]){name.Substring 1}\b")
                        else unfinished || List.contains (Names.pascal name) called
                    let candidates = every |> List.filter (fst >> mentioned)
                    let prefix =
                        if candidates.IsEmpty then []
                        else
                            previous @ (place own |> List.filter (fun s -> line s < region.Line))
                            |> reaching (List.map snd candidates)
                            |> selfContained (builtinNames ())
                    if prefix.IsEmpty then [], []
                    else
                        let checked' = checkStatements outer (expand prefix) (fun _ _ -> Expr(builtinPos, Set []))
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
                                                    FunctionType([], [ { Input = unitType; Needs = noNeed; Output = part; Parameters = [] } ]),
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
                let frameworks = language.Frameworks region
                for framework in frameworks do
                    if framework <> Languages.AspNet then
                        fail "6.4" pos $"The framework '{framework}' is not available. A region can use '{Languages.AspNet}' in addition to .NET."
                let compiled =
                    try language.Compile(region, List.map fst imports, references) with
                    | RegionError(message, line, column) ->
                        raise (CompileError("6.4", message, Some { File = file; Line = line; Column = column }))
                    | CompileError(rule, message, None) -> raise (CompileError(rule, message, Some pos))
                let generated =
                    [ match compiled.Binder with
                      | Some binder -> yield binder
                      | None -> ()
                      for export in compiled.Exports do
                          match export with
                          | Function(_, method') -> yield method'
                          | Text _ -> () ]
                for method' in generated do
                    let assembly = (nonNull method'.DeclaringType).Assembly
                    Languages.Require(string (assembly.GetName().Name), frameworks)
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

/// The names of i functions that regions call.
let private calledByRegions (regions: Region list) =
    List.collect calledBy regions |> List.filter ((<>) "")

/// What a module binds, imports, or defines and never uses, with the rule and the message about each. A module without
/// a path is a program that is one file: it has no importers, so its top-level definitions are not looked at.
let private idle (path: string) (file: SourceFile) (calls: string list) (entry: string list) =
    let imports = [ for pos, message in Unused.imports file calls -> "3.14", pos, None, message ]
    let bindings = [ for pos, name, message in Unused.bindings file.Statements -> "3.10", pos, Some name, message ]
    let definitions =
        if path = "" then
            []
        else
            [ for pos, name in Unused.definitions file (entry @ calls) ->
                  "3.14", pos, None, $"'{name}' is neither exported nor used. Remove it, or export it." ]
    imports @ bindings @ definitions

/// The names that occur in a module, and that its regions call. They decide which items of the prelude it imports.
let private usedNames (text: string) (regions: Region list) =
    set [ for m in Text.RegularExpressions.Regex.Matches(text, "#?[A-Za-z][A-Za-z0-9_]*") -> m.Value
          yield! calledByRegions regions ]

/// The modules of a program and of the standard library that it uses, with their regions.
type private Loaded =
    { Files: Dictionary<string, int * Region list>
      /// The files of the program as they are written, each with its module path and the names that its regions call.
      Parsed: (string * SourceFile * string list) list
      Written: Modules.ModuleSource list
      Library: Modules.LibrarySource list
      DefinesMain: bool
      /// The tests of the package, each with its module, its name, and where it is exported [5.7].
      Tests: (string * string * Pos) list
      /// The module with the entry point.
      Root: string }

let private loadModules (sources: Source list) : Loaded =
    let sources = withStandard sources
    let files = Dictionary<string, int * Region list>()
    let parsed = Collections.Generic.List<string * SourceFile * string list>()
    // The entry point is in the module of a program that is one file, and otherwise in the 'main' module of the
    // first package, which is the package of the program.
    let package = Project.packageOf sources.Head.Module
    let root = if package = "" then "" else package + "/main"
    let available = Dictionary<string, int * Source>()
    for i, s in List.indexed sources do
        available.TryAdd(s.Module, (i, s)) |> ignore
    // What every module imports without writing it [3.14]. The modules of 'std' are what it is made of.
    let prelude =
        match available.TryGetValue "std/prelude" with
        | true, (i, s) -> (Parser.parseModule i s.Text).Imports
        | _ -> []
    let parse (i: int) (s: Source) : Modules.ModuleSource =
        // A region of a package of the toolchain is named after its module, which is not the path of an i file, so that
        // runtime errors leave it out as they leave out the rest of the package.
        let name = if s.Path <> "" && Project.isBundled s.Path then s.Module.Replace('/', ':') else s.Path
        let text, regions = Regions.split name s.Text
        files[s.Module] <- (i, regions)
        let m : Modules.ModuleSource =
            { Module = s.Module; Packages = "std" :: s.Packages; File = Parser.parseModule i text }
        parsed.Add((s.Module, m.File, calledByRegions regions))
        if Project.packageOf s.Module = "std" then m
        else Modules.withPrelude prelude (usedNames text regions) m
    // Every module of the package of the program is part of it.
    let written =
        [ for i, s in List.indexed sources do
              if Project.packageOf s.Module = package then yield parse i s ]
    // The modules of its dependencies that the program imports, directly or through one another.
    let library = Collections.Generic.List<Modules.ModuleSource>()
    let rec need (path: string) =
        match available.TryGetValue path with
        | true, (i, s) when not (files.ContainsKey path) ->
            let m = parse i s
            library.Add m
            for import in m.File.Imports do need import.Path
        | _ -> ()
    let definesMain =
        written |> List.exists (fun m ->
            m.Module = root
            && m.File.Statements |> List.exists (function
                | Let(_, pattern, _) -> List.contains "main" (Ast.patNames pattern)
                | _ -> false))
    for m in written do
        for import in m.File.Imports do need import.Path
    let tests =
        [ for m in written do
              if Project.isTest m.Module then
                  for export in m.File.Exports -> m.Module, export.Name, export.Pos
              else
                  for import in m.File.Imports do
                      if Project.isTest import.Path then
                          raise (CompileError("5.7", $"'{import.Path}' is a test module, which only 'i test' reads.", Some import.Pos)) ]
    // Only a program with an entry point needs what runs it.
    let runs =
        [ if definesMain || not tests.IsEmpty then yield hostModule, "run"
          if not tests.IsEmpty then
              yield testingModule, "main"
              yield testingModule, "case"
              yield "std/arrays", "of" ]
    for path, _ in runs do need path
    let builtins = builtinNames ()
    let pruned =
        Modules.prune
            (isBuiltin builtins)
            runs
            written
            [ for m in library ->
                { Source = m; Calls = calledByRegions (snd files[m.Module]); HasRegions = not (snd files[m.Module]).IsEmpty } ]
    for m in pruned do
        if not m.HasRegions then files[m.Source.Module] <- (fst files[m.Source.Module], [])
    { Files = files
      Parsed = List.ofSeq parsed
      Written = written
      Library = pruned
      DefinesMain = definesMain
      Tests = tests
      Root = root }

/// Parses the files of a program, links its modules, compiles their regions, and expands macros. The result is one
/// block.
let private frontEnd (outer: Stmt list list) (covered: string option list) (sources: Source list) : Program =
    let macros = List<Reflection.Assembly * Pos[]>()
    let evaluate (needed: Stmt list) (value: Expr) =
        let checkNeeds (scope: Env) (checker: Checker) =
            // The value is the function that runs the macro, whose needs would have no provider.
            match checker.Algebra.Members(fst (checker.Expr(value, scope, None))) with
            | [ FunctionType(_, [ signature ]) ] when signature.Needs <> noNeed ->
                let needs = checker.Algebra.ShowNeed signature.Needs
                raise (CompileError("7.1", $"A macro cannot require services, but this one requires {needs}.", Some(Ast.exprPos value)))
            | _ -> value
        let name = "Macro" + Guid.NewGuid().ToString "N"
        let image, noted = checkStatements outer needed checkNeeds |> emit name Release [] covered
        let assembly = Reflection.Assembly.Load image
        // The value has the place where the program uses the macro, which has not run yet.
        macros.Add((assembly, [| for place in noted -> if place = Ast.exprPos value then builtinPos else place |]))
        assembly
    let expand = Macro.expand evaluate
    let references = Interop.referencePaths ()
    let loaded = loadModules sources
    let files = loaded.Files
    let weave path previous own visible rename =
        let number, regions = files[path]
        weave outer expand references regions number previous own visible rename
    let statements, linked = Modules.link weave (loaded.Written @ [ for m in loaded.Library -> m.Source ])
    let expanded = expand statements
    let reached =
        set [ for assembly, noted in macros do
                  if noted.Length > 0 then
                      let notes = nonNull ((nonNull (assembly.GetType "$Shapes")).GetField "Notes")
                      for place, hasRun in Array.zip noted (nonNull (notes.GetValue null) :?> bool[]) do
                          if hasRun then place ]
    { Statements = expanded
      Reached = reached
      Entry = (if loaded.DefinesMain then Some(linked[loaded.Root].Rename "main") else None)
      Tests = [ for path, name, pos in loaded.Tests -> $"{path}/{name}", linked[path].Rename name, pos ]
      Linked = fun path name -> linked[path].Rename name
      Resolve = (match linked.TryFind loaded.Root with Some m -> m.Resolve | None -> id)
      Written = loaded.Parsed
      Root = loaded.Root }

let private unitValue = Expr(builtinPos, Set [])

/// Checks a function that the library calls with '()'. The last parameter of the function 'library' states which
/// services it can need. 'shape' tells what it must be.
let private callable
    (rule: string)
    (scope: Env)
    (algebra: Algebra)
    (library: string)
    (host: string)
    (results: Ty list)
    (shape: string)
    (name: string, shown: string, pos: Pos option)
    =
    let provided =
        match algebra.Members scope.Names[library] with
        | [ FunctionType(_, [ { Input = Con(_, _, parameters) } ]) ] ->
            match List.last parameters with
            | FunctionType(_, [ parameter ]) -> parameter.Needs.Services
            | _ -> invalidOp $"The last parameter of '{library}' is not a function."
        | _ -> invalidOp $"'{library}' is not a function."
    let fail message = raise (CompileError(rule, message, pos))
    let t =
        match scope.TryName name with
        | Some t -> t
        | None -> fail $"'{shown}' is a type. {shape}"
    let result =
        match algebra.Members t with
        | [ FunctionType _ as f ] -> algebra.Apply(f, unitType)
        | _ -> None
    match result with
    | Some(r, need) when need.Variables.IsEmpty && algebra.Fits(r, Union results) ->
        match need.Services |> List.tryFind (fun (service, _) -> not (List.exists (fst >> (=) service) provided)) with
        | Some(_, service) ->
            // The name of a nominal type starts with '#' already.
            let offered = provided |> List.map (fun (service, _) -> service.Name) |> String.concat ", "
            fail $"'{shown}' cannot need {algebra.Show service}. {host} provides only {offered}."
        | None -> ()
    | _ -> fail $"'{shown}' is of type {algebra.Show t}. {shape}"

let private call pos (f: string) (arguments: Expr list) =
    Expr(pos, Call(Expr(pos, Var f), Expr(pos, Set(List.map Elem arguments))))

/// What running a program evaluates after its definitions. A program calls 'std/host.run(main)' [5.1]. With the modules
/// that hold its tests, it runs these instead [5.7]:
///
///     run(() { testing.main(arrays.of(testing.case("shop/prices_test/discounts", discounts), ...)) })
let private entry (program: Program) (scope: Env) (checker: Checker) : Expr =
    let algebra = checker.Algebra
    let run = lazy program.Linked hostModule "run"
    let main =
        match program.Entry with
        | None -> unitValue
        | Some main ->
            let position =
                program.Statements |> List.tryPick (function
                    | Let(p, pattern, _) when List.contains main (Ast.patNames pattern) -> Some p
                    | _ -> None)
            callable "5.1" scope algebra run.Value "The host" [ unitType; tInt ]
                "It must be a function of type () -> () or () -> Int." (main, "main", position)
            // The call has the position of 'main', so that a report of an error that 'main' raises in a tail call,
            // which leaves no frame of its own, points at 'main' rather than at the last definition that ran before it.
            let at = defaultArg position builtinPos
            call at run.Value [ Expr(at, Var main) ]
    match program.Tests with
    | [] -> main
    | tests ->
        let case = program.Linked testingModule "case"
        let cases =
            [ for title, name, pos in tests do
                  callable "5.7" scope algebra case "A test module" [ unitType ]
                      "A test module exports only tests, which are functions of type () -> ()."
                      (name, Seq.last (title.Split '/'), Some pos)
                  call pos case [ Expr(pos, Lit(LStr title)); Expr(pos, Var name) ] ]
        let runner = call builtinPos (program.Linked testingModule "main") [ call builtinPos (program.Linked "std/arrays" "of") cases ]
        let body =
            { BPos = builtinPos
              Pat = Pattern(builtinPos, PSet([], false, None))
              Guard = None
              Services = []
              Result = None
              Body = runner }
        call builtinPos run.Value [ Expr(builtinPos, Fn([], [ body ])) ]

/// The names that the files of a program bind, import, or define and never use [3.10] [3.14]. A name that a pattern
/// binds counts as used if it is mentioned as it is written, or after expansion: a macro can drop an argument, and can
/// use a name of its caller.
let private unused (program: Program) : (string * string * Pos) list =
    let expanded = lazy Unused.mentioned program.Statements
    [ for path, file, calls in program.Written do
          // The prelude is a list of imports for other modules.
          if path = "std/prelude" then () else
          let entry = if path = program.Root then [ "main" ] else []
          for rule, pos, bound, message in idle path file calls entry do
              match bound with
              | Some name when expanded.Value.Contains(struct (pos, name)) -> ()
              | _ -> yield rule, message, pos ]
    |> List.sortBy (fun (_, _, pos) -> pos.File, pos.Line, pos.Column)

/// Parses, expands, and checks the types of a program. 'Unused' tells what else is wrong with it.
let private build (outer: Source list) (covered: string option list) (sources: Source list) =
    let outer = outer |> List.map (fun s -> Parser.parseFile -3 s.Text)
    let program = frontEnd outer covered sources
    let result = checkStatements outer program.Statements (entry program)
    { result with Resolve = program.Resolve; Unused = unused program; Reached = program.Reached }

/// Stops at the first name that is never used. Errors of types come first, since they can be why a name is not used.
let private complete (result: Checked) =
    match result.Unused with
    | (rule, message, pos) :: _ -> raise (CompileError(rule, message, Some pos))
    | [] -> result

/// Parses, expands, and checks a program.
let check (outer: Source list) (sources: Source list) : Checked = build outer [] sources |> complete

/// Compiles a program to an assembly image.
let compile (configuration: Configuration) (name: string) (outer: Source list) (sources: Source list) : byte[] =
    let covered = covered configuration sources
    build outer covered sources |> complete |> emit name configuration (withStandard sources) covered |> fst

/// Returns each top-level name of the program with its type, in order of definition. A name in a module has the
/// module path.
/// The types of the top-level names, and the names that are never used, which do not keep the types from being known.
let types (sources: Source list) : (string * string) list * (string * string * Pos) list =
    let result = build [] [] sources
    let listed (source: Source) =
        Project.packageOf source.Module <> "std" || Project.packageOf sources.Head.Module = "std"
    let qualify (name: string) =
        match name.Split '~' with
        | [| n |] -> Some n
        // The modules of the program come first. Those of the standard library are listed only when it is the program.
        | [| n; number |] when int number < sources.Length && listed sources[int number] ->
            Some $"{sources[int number].Module}.{n}"
        | _ -> None
    [ for pair in result.Scope.Names do
          match qualify pair.Key with
          | Some name -> yield name, Modules.display (result.Algebra.Show pair.Value)
          | None -> () ],
    result.Unused

/// The shared frameworks that the regions of a program use in addition to .NET, without compiling the program. A
/// build needs them before it compiles.
let frameworks (sources: Source list) : string list =
    let loaded = loadModules sources
    let modules = loaded.Written @ [ for m in loaded.Library -> m.Source ]
    [ for m in modules do
          for region in snd loaded.Files[m.Module] do
              match Languages.Find region.Language with
              | Some language -> yield! language.Frameworks region
              | None -> () ]
    |> List.distinct

/// Writes the generated assemblies that a program references, directly or through one another. Returns the shared
/// frameworks that they need.
let writeGenerated (directory: string) (image: byte[]) : string list =
    let needed = Collections.Generic.HashSet<string>()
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
                needed.UnionWith(Languages.FrameworksOf reference)
                follow generated
            | _ -> ()
    follow image
    List.ofSeq needed

/// Writes the assembly and the files that 'dotnet' needs to run it. Returns the path of the assembly.
let write (directory: string) (name: string) (image: byte[]) (references: string list) : string =
    Directory.CreateDirectory directory |> ignore
    let path = Path.Combine(directory, name + ".dll")
    File.WriteAllBytes(path, image)
    let libraries =
        [ typeof<I.Runtime.SetValue>.Assembly.Location
          typeof<list<int>>.Assembly.Location ]
    // The framework of ASP.NET includes that of .NET.
    let framework =
        if List.contains Languages.AspNet (writeGenerated directory image) then Languages.AspNet
        else "Microsoft.NETCore.App"
    for file in libraries @ references do
        File.Copy(file, Path.Combine(directory, string (Path.GetFileName file)), true)
    let version = Environment.Version
    let configuration =
        $$"""{
  "runtimeOptions": {
    "tfm": "net{{version.Major}}.{{version.Minor}}",
    "framework": { "name": "{{framework}}", "version": "{{version.Major}}.{{version.Minor}}.0" }
  }
}
"""
    File.WriteAllText(Path.Combine(directory, name + ".runtimeconfig.json"), configuration)
    path
