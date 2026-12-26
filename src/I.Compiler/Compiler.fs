// SPDX-License-Identifier: GPL-3.0-or-later

/// The pipeline: source text, syntax tree, macro expansion, type checking, and IL.
module I.Compiler.Compiler

open System
open System.Collections.Generic
open System.IO
open System.Security.Cryptography
open System.Text
open I.Compiler.Check

type private Source = Project.Source

// Negative file numbers mark the sources that are built in.
let private preludeStatements () = Parser.parseFile -1 Check.preludeSource

/// The same, for a reader that does not check them.
let private basics = lazy preludeStatements ()

/// The modules of the standard library, which lies beside the compiler.
let private standard = lazy (Project.load false (Project.bundled "std")).Sources

/// Every package depends on 'std' [3.14]. A project lists it like any dependency; a program that is one file gets it
/// here.
let withStandard (sources: Source list) =
    if sources |> List.exists (fun s -> Project.packageOf s.Module = "std") then sources
    else sources @ standard.Value

/// The module that runs programs [5.1].
let private hostModule = "std/host"

/// The module that runs tests [5.7].
let private testingModule = "std/testing"

/// The identifier of the errors of a rule, such as 'I0407' for Section 4.7.
let identifier (rule: string) : string =
    match rule.Split '.' with
    | [| chapter; number |] -> $"I{int chapter:D2}{int number:D2}"
    | _ -> "I0000"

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

/// Formats an error in the form that MSBuild and editors recognize.
let private renderOne (sources: Source list) (fault: Fault) : string =
    let message = Modules.display fault.Message
    let id = identifier fault.Rule
    match fault.Pos with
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

/// The errors that a report shows, as that of Go.
[<Literal>]
let private Shown = 10

/// Formats errors for people, and for the tools that start the compiler.
let render (sources: Source list) (faults: Fault list) : string =
    let sources = withStandard sources
    let shown = faults |> List.truncate Shown |> List.map (renderOne sources)
    let more = faults.Length - shown.Length
    let rest = if more = 0 then [] else [ $"error: {more} more errors are not shown." ]
    String.Join(Environment.NewLine, shown @ rest)

/// The errors of a program that an exception reports.
let (|Rejected|_|) (e: exn) : Fault list option =
    match e with
    | CompileErrors faults -> Some faults
    | CompileError(rule, message, pos) -> Some [ { Rule = rule; Message = message; Pos = pos } ]
    | _ -> None

/// The paths of the source files, by their numbers in positions, for the debugging information, which has no places in
/// the packages of the toolchain.
let private paths (sources: Source list) =
    [ for s in sources ->
          if s.Path = "" then Some ""
          elif Project.isBundled s.Path then None
          else Some(Path.GetFullPath s.Path) ]

let private builtinPos = { File = -1; Line = 1; Column = 1 }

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

/// The statements that can be checked without the definitions after them: each uses only names that the list defines, or
/// that are 'known' to be defined elsewhere.
let private selfContained (known: string -> bool) (statements: Stmt list) : Stmt list =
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
                | Let(_, _, e) | Do(_, e) -> Ast.free e |> Set.forall (fun n -> defined.Contains n || known n)
                | TypeDef _ -> true)
        if kept.Length = statements.Length then kept else shrink kept
    shrink statements

/// The statements of a module that the types of some names depend on: all types, which cost little, and the definitions
/// of the names and of what these use.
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

/// The i functions that a region defines and calls, and the nominal types whose structs it uses, with their places. 'name'
/// tells what a name means there.
let private foreignNames (path: string) (file: int) (name: string -> Index.Symbol) (region: Region) : Index.Occurrence list =
    let occurrence line column (text: string) symbol defines : Index.Occurrence =
        { Pos = { File = file; Line = line; Column = column }; Text = text; Symbol = symbol; Defines = defines; Takes = None }
    [ match Languages.Find region.Language with
      | Some(:? ILanguageService as service) ->
          for written, line, column in service.Definitions region do
              yield occurrence line column written (Index.Global(path, Names.fromDotNet written)) true
          for written, line, column in service.Types region do
              match name ("#" + written) with
              | Index.Global _ as symbol -> yield occurrence line column written symbol false
              | _ -> ()
      | _ -> ()
      for line, text in Array.indexed (region.Text.Split '\n') do
          for call in callsImports.Matches text do
              let written = call.Groups[1]
              if written.Success then
                  let symbol = name (Names.fromDotNet written.Value)
                  yield occurrence (region.Line + line) (written.Index + 1) written.Value symbol false ]

/// The names of the i functions that a region calls. One is empty if it is not written yet.
let private calledBy (region: Region) : string list =
    [ for call in callsImports.Matches region.Text ->
          if call.Groups[1].Success then Names.fromDotNet call.Groups[1].Value else "" ]

/// What every program is checked in: the predefined names, and then the definitions of 'outer'.
type private Foundation =
    { Algebra: Algebra
      Facts: Facts
      WellKnown: IReadOnlyDictionary<Def, int>
      Blocks: Stmt list list
      Scope: Env }

let private foundationOf (outer: Stmt list list) : Foundation =
    let algebra = Algebra Interop.holds
    let facts = Facts()
    let checker = Checker(algebra, facts, Faults())
    let prelude = preludeStatements ()
    let root = Check.prelude checker prelude
    root.Names["%Syntax"] <- root.Names["#Syntax"]
    let scope =
        outer
        |> List.fold (fun env block ->
            let inner, _, _ = checker.Block(block, None, env, None)
            inner) root
    let wellKnown =
        dict [ for statement in prelude do
                   match statement with
                   | TypeDef(_, name, _, _) ->
                       match Map.tryFind name Emit.Numbers with
                       | Some number -> yield facts.TypeDefs[statement], number
                       | None -> ()
                   | _ -> () ]
    { Algebra = algebra
      Facts = facts
      WellKnown = Collections.ObjectModel.ReadOnlyDictionary wellKnown
      Blocks = prelude :: outer
      Scope = scope }

/// Generates the program that evaluates the definitions and then an expression.
let private emit
    (name: string)
    (configuration: Configuration)
    (paths: string option list)
    (covered: string option list)
    (reached: Set<Pos>)
    (foundation: Foundation)
    (statements: Stmt list)
    (last: Expr)
    : byte[] * Pos[] =
    let root = List.foldBack (fun block inner -> Expr(builtinPos, Block(block, inner))) (foundation.Blocks @ [ statements ]) last
    let release = (configuration = Release)
    Emit.assembly name foundation.Facts foundation.Algebra foundation.WellKnown paths release covered reached root

/// The names that every program has. Operators and the hidden names of the parser are not identifiers.
let private isBuiltin : string -> bool =
    let known =
        lazy
            let rec names (scope: Env) : string seq =
                if isNull scope then Seq.empty
                else Seq.concat [ Seq.cast<string> scope.Names.Keys; Seq.cast scope.Types.Keys; names scope.Up ]
            HashSet<string>(names (foundationOf []).Scope)
    fun name -> not (Char.IsAsciiLetter name[0] || name[0] = '#') || known.Value.Contains name

/// Compiles the regions of a module and returns the statements that stand for them [6.4]. 'own' has the statements of
/// the module, and 'visible' the names that it can use, as it writes them and as the program does. 'define' checks some
/// definitions of the module apart from the others, and returns their scope if they have no error.
let private weave
    (faults: Faults)
    (algebra: Algebra)
    (define: Stmt list -> Env option)
    (references: string list)
    (path: string)
    (file: int)
    (regions: Region list)
    (own: Stmt list)
    (visible: (string * string) list)
    : Modules.Woven =
    let rename = Modules.unique path
    let inserted = List<int * Stmt list>()
    let names = List<string>()
    let missing = HashSet<string>()
    /// Whether a name of the program is one of another module, or every program has it.
    let elsewhere (name: string) = isBuiltin name || name.Contains '~' && rename (Modules.display name) <> name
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
        let compile () =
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
                // Without the types of the functions that it calls, the errors of a region would only be consequences.
                let unknown () : 'a = giveUp pos
                let imports, structs =
                    // Typing the definitions above a region takes time, so only those count that the region mentions.
                    let every =
                        [ yield! visible
                          for n in names -> n, rename n
                          if not (List.exists (fst >> (=) "#Foreign") visible) then yield "#Foreign", "#Foreign" ]
                    let called = [ for name in calledBy region -> Names.pascal name ]
                    // Somebody who types a name wants to choose from all.
                    let unfinished = called |> List.exists (fun name -> not (List.exists (fst >> Names.pascal >> (=) name) every))
                    let mentioned (name: string) =
                        if name.StartsWith '#' then
                            // A qualified name, such as 'System.Console', is not the struct of '#Console'.
                            Text.RegularExpressions.Regex.IsMatch(region.Text, $@"(?<![\w.]){name.Substring 1}\b")
                        else unfinished || List.contains (Names.pascal name) called
                    let candidates = every |> List.filter (fst >> mentioned)
                    if candidates.IsEmpty then [], []
                    else
                        let scope =
                            place own
                            |> List.filter (fun s -> line s < region.Line)
                            |> reaching (List.map snd candidates)
                            |> selfContained elsewhere
                            |> define
                            |> Option.defaultWith unknown
                        let checker = Checker(algebra, Facts(), Faults())
                        let structs = Dictionary<string, Records.Record option>()
                        /// The struct of a nominal type whose fields all have .NET types. The keys that another module
                        /// does not show have no place in a region [3.14].
                        let rec recordOf (d: Def) : Type option =
                            match structs.TryGetValue d.Name with
                            | true, r -> r |> Option.map (fun r -> r.Type)
                            | _ ->
                                structs[d.Name] <- None
                                match d.Body with
                                | Some(Con(Some _, keys, parts)) when
                                    d.Params.IsEmpty && (keys.IsEmpty || d.Hidden < 0 || d.Hidden = file)
                                    ->
                                    let field (key: Key) (part: Ty) =
                                        let name =
                                            match key with
                                            | KLab l -> Names.pascal l
                                            | KPos n -> $"Item{n + 1}"
                                        let clr =
                                            match algebra.Kinds part with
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
                                        structs[d.Name] <- Some record
                                        Some record.Type
                                    else None
                                | _ -> None
                        // Declare the structs of the nominal types that the region can name.
                        for source, target in candidates do
                            if source.StartsWith '#' then
                                match scope.TryType target with
                                | Some(Named d) -> recordOf d |> ignore
                                | Some Unknown -> unknown ()
                                | _ -> ()
                        let imports =
                            [ for source, target in candidates do
                                  if foreignName.IsMatch source then
                                      match scope.TryName target with
                                      | Some t when algebra.IsEmpty t -> unknown ()
                                      | Some t ->
                                          match checker.ForeignSignature(source, t, recordOf) with
                                          | Some import -> yield import, target
                                          | None -> ()
                                      | None -> () ]
                        imports, [ for r in structs.Values do match r with Some r -> r.Path | None -> () ]
                for spelled, same in imports |> List.groupBy (fun (i, _) -> Names.pascal i.Name) do
                    if same.Length > 1 then
                        let written = String.Join(" and ", [ for i, _ in same -> $"'{i.Name}'" ])
                        fail "6.4" pos $"{written} have the same .NET name, '{spelled}'."
                let references = references @ structs
                Languages.Record(region, List.map fst imports)
                let frameworks = language.Frameworks region
                for framework in frameworks do
                    if framework <> Languages.AspNet then
                        fail "6.4" pos $"The framework '{framework}' is not available. A region can use '{Languages.AspNet}' in addition to .NET."
                let compiled =
                    try language.Compile(region, List.map fst imports, references) with
                    | RegionError errors ->
                        for error in errors do
                            faults.Report("6.4", { File = file; Line = error.Line; Column = error.Column }, error.Message)
                        giveUp pos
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
                          yield Let(pos, Pattern(pos, PName(rename name)), Expr(pos, External(method', region.IsPure)))
                      | Text(name, value) ->
                          add name
                          yield Let(pos, Pattern(pos, PName(rename name)), Expr(pos, Lit(LStr value))) ]
        let otherwise () =
            for word in Text.RegularExpressions.Regex.Matches(region.Argument + " " + region.Text, "[A-Za-z][A-Za-z0-9]*") do
                missing.Add(Names.fromDotNet word.Value) |> ignore
            []
        inserted.Add((region.Line, faults.Attempt(otherwise, compile)))
    { Names = Set.ofSeq names; Place = place; Missing = missing }

/// The names of i functions that regions call.
let private calledByRegions (regions: Region list) =
    List.collect calledBy regions |> List.filter ((<>) "")

/// What a module binds, imports, or defines and never uses, with the rule and the message about each. A module without
/// a path is a program that is one file: it has no importers, so its top-level definitions are not looked at.
let private idle (names: Index.Module) (file: SourceFile) (calls: string list) (entry: string list) =
    let imports = [ for pos, message in Unused.imports names file calls -> "3.14", pos, None, message ]
    let bindings = [ for binding, message in Unused.bindings names -> "3.10", binding.Pos, Some binding, message ]
    let definitions =
        if names.Path = "" then
            []
        else
            [ for pos, name in Unused.definitions names file (entry @ calls) ->
                  "3.14", pos, None, $"'{name}' is neither exported nor used. Remove it, or export it." ]
    imports @ bindings @ definitions

/// The names that occur in a module, and that its regions call. They decide which items of the prelude it imports.
let private usedNames (text: string) (regions: Region list) =
    set [ for m in Text.RegularExpressions.Regex.Matches(text, "#?[A-Za-z][A-Za-z0-9_]*") -> m.Value
          yield! calledByRegions regions ]

let private unitValue = Expr(builtinPos, Set [])

/// The services that a function of the library provides. Its last parameter, a function, states them.
let private providedBy (algebra: Algebra) (scope: Env) (library: string) : (Def * Ty) list =
    match algebra.Kinds (scope.TryName library).Value with
    | [ FunctionType(_, [ { Input = Con(_, _, parameters) } ]) ] ->
        match List.last parameters with
        | FunctionType(_, [ parameter ]) -> parameter.Needs.Services
        | _ -> invalidOp $"The last parameter of '{library}' is not a function."
    | _ -> invalidOp $"'{library}' is not a function."

/// The names of services, for a message. The name of a nominal type starts with '#' already.
let private listed (services: (Def * Ty) list) =
    services |> List.map (fun (service, _) -> service.Name) |> String.concat ", "

/// Checks a function that the library calls with '()', and returns the names of the services that it needs. The function
/// 'library' provides them. 'shape' tells what it must be.
let private callable
    (rule: string)
    (scope: Env)
    (algebra: Algebra)
    (library: string)
    (host: string)
    (results: Ty list)
    (shape: string)
    (name: string, shown: string, pos: Pos option)
    : string list =
    let provided = providedBy algebra scope library
    let fail message = raise (CompileError(rule, message, pos))
    let t =
        match scope.TryName name with
        | Some t -> t
        | None -> fail $"'{shown}' is a type. {shape}"
    let result =
        match algebra.Kinds t with
        // Nobody would give an argument for a parameter that can go without one.
        | [ FunctionType(_, arrows) as f ] when arrows |> List.forall (fun arrow -> arrow.Input = unitType) ->
            algebra.Apply(f, unitType)
        | _ -> None
    match result with
    | Some(r, need) when need.Variables.IsEmpty && algebra.Fits(r, Union results) ->
        match need.Services |> List.tryFind (fun (service, _) -> not (List.exists (fst >> (=) service) provided)) with
        | Some(_, service) -> fail $"'{shown}' cannot need {algebra.Show service}. {host} provides only {listed provided}."
        | None -> [ for service, _ in need.Services -> service.Name ]
    | _ -> fail $"'{shown}' is of type {algebra.Show t}. {shape}"

let private call pos (f: string) (arguments: Expr list) =
    Expr(pos, Call(Expr(pos, Var f), Expr(pos, Set(List.map Elem arguments))))

/// What running a program evaluates after its definitions. A program calls 'std/host.run(main)' [5.1]. With the modules
/// that hold its tests, it runs these instead [5.7]:
///
///     run(() { testing.main(arrays.of(testing.case("shop/prices_test/discounts", code, discounts), ...)) })
///
/// 'code' identifies the code of the module of a test, and of all that the module uses. It is empty for a test that needs
/// '#Foreign': nobody knows what such a test reads, so it always runs again.
let private entry
    (definesMain: bool)
    (tests: (string * string * Pos) list)
    (code: string -> string)
    (root: string)
    (position: Pos option)
    (scope: Env)
    (checker: Checker)
    : Expr =
    let algebra = checker.Algebra
    let run = lazy Modules.unique hostModule "run"
    /// Only this call gives the permission to call a foreign function that is not pure.
    let hosted pos (main: Expr) =
        let permission = Expr(pos, Call(Expr(pos, Var "%Foreign"), unitValue))
        Expr(pos, Give(call pos run.Value [ main ], Expr(pos, Set [ Elem permission ])))
    let main =
        if not definesMain then unitValue
        else
            let main = Modules.unique root "main"
            callable "5.1" scope algebra run.Value "The host" [ unitType; tInt ]
                "It must be a function of type () -> () or () -> Int. The service '#Process' has the arguments of the program."
                (main, "main", position)
            |> ignore
            // The call has the position of 'main', so that a report of an error that 'main' raises in a tail call,
            // which leaves no frame of its own, points at 'main' rather than at the last definition that ran before it.
            let at = defaultArg position builtinPos
            hosted at (Expr(at, Var main))
    match tests with
    | [] -> main
    | tests ->
        let case = Modules.unique testingModule "case"
        let cases =
            [ for path, shown, pos in tests do
                  let name = Modules.unique path shown
                  let needs =
                      callable "5.7" scope algebra case "A test module" [ unitType ]
                          "A test module exports only tests, which are functions of type () -> ()."
                          (name, shown, Some pos)
                  let text value = Expr(pos, Lit(LStr value))
                  let code = if List.contains "#Foreign" needs then "" else code path
                  call pos case [ text $"{path}/{shown}"; text code; Expr(pos, Var name) ] ]
        let runner =
            call builtinPos (Modules.unique testingModule "main") [ call builtinPos (Modules.unique "std/arrays" "of") cases ]
        let body =
            { BPos = builtinPos
              Pat = Pattern(builtinPos, PSet([], Others.none))
              Guard = None
              Services = []
              Result = None
              Body = runner }
        hosted builtinPos (Expr(builtinPos, Fn([], [ body ])))

/// Identifies texts by their content.
let private digest (texts: string list) : string =
    use hash = IncrementalHash.CreateHash HashAlgorithmName.SHA256
    for text in texts do
        hash.AppendData(BitConverter.GetBytes text.Length)
        hash.AppendData(Encoding.UTF8.GetBytes text)
    Convert.ToHexString(hash.GetHashAndReset(), 0, 16)

/// A module as it is written.
type Parsed =
    { Source: Source
      /// Identifies the text.
      Digest: string
      /// The number of the file in positions.
      Number: int
      File: SourceFile
      Regions: Region list
      /// The names of the i functions that the regions call.
      Calls: string list
      Faults: Fault list
      /// Whether a name can be missing only because its definition does not parse.
      Excuses: string -> bool }

/// What the names mean that a definition of a module does not bind. 'receiver' gives the type of the value before a '.'.
let private meanings (receiver: Pos -> Index.Symbol option) (facts: Facts) (linked: Modules.Linked) : Index.Outer =
    let find (values: Map<string, string>) (types: Map<string, string>) (name: string) =
        match values.TryFind name |> Option.orElse (types.TryFind name) with
        | Some found -> Modules.symbol found
        | None when isBuiltin name -> Index.Builtin name
        | None -> Index.Unknown name
    { Name = find linked.Values linked.Types
      Module = fun alias -> linked.Modules.TryFind alias |> Option.map (fun s -> s.Path, find s.Values s.Types)
      Receiver = receiver
      Label = fun at -> match facts.Labels.TryGetValue at with | true, label -> Some label | _ -> None }

/// A module after every step before the code is generated. It does not change. It is replaced when its text or a module
/// that it imports changes.
[<ReferenceEquality>]
type Unit =
    { Parsed: Parsed
      /// What the module is made of after the library has lost what the program does not reach.
      Module: Modules.ModuleSource
      Regions: Region list
      /// The modules that this one imports, and the one that provides the services of calls of '@' [7.1].
      Imports: Unit option list
      /// The modules that this one depends on, in the order in which they are evaluated.
      Before: Unit list
      Linked: Modules.Linked
      Expander: Macro.Expander
      /// The statements with internal names, the regions, and without macros.
      Statements: Stmt list
      Scope: Env
      /// What the checker has learned about the module, in a session that lasts.
      Facts: Facts
      Faults: Fault list
      /// What calls of '@' in the module have read.
      Reads: Reads.Read list
      /// The tokens of the i code of the module.
      Layout: Lazy<Tokens.Layout>
      /// Finds the names of the module as it is written, and tells what is visible where one is mentioned.
      Survey: (Pos -> Index.Scope -> unit) -> Index.Module
      Names: Lazy<Index.Module> }

type Program =
    { /// The modules in the order in which they are evaluated.
      Units: Unit list
      Algebra: Algebra
      /// The scope of the module that runs, which is that of the file if the program is one.
      Scope: Env
      /// A type as the program writes it in the module that runs, with the names that 'Scope' knows.
      Resolve: TypeX -> TypeX
      Faults: Fault list
      /// The names that a module without other errors never uses.
      Unused: Fault list }

    /// What is wrong with the program, in the order of its text. Unused names come last, because another error can be why
    /// a name is not used.
    member x.Errors : Fault list =
        List.sortBy (fun fault -> fault.Pos) (if x.Faults.IsEmpty then x.Unused else x.Faults)

    /// What the program has read while it was compiled.
    member x.Reads : Reads.Read list = List.collect (fun unit -> unit.Reads) x.Units |> List.distinct

/// The definitions that a program runs, without the functions that only the calls of '@' have used [7.1]. To define a function
/// does nothing, so that nobody can tell. Every other definition stays.
let private used (statements: Stmt list) (last: Expr) : Stmt list =
    let functions = Dictionary<string, Stmt * Expr>()
    /// The statement that gives a region the functions that it calls, by the module of the region.
    let binders = Dictionary<Reflection.Module, Stmt * Expr>(HashIdentity.Reference)
    let kept = HashSet<Stmt>(HashIdentity.Reference)
    let pending = Stack<Expr>()
    let keep (statement: Stmt, value: Expr) = if kept.Add statement then pending.Push value
    for statement in statements do
        match statement with
        // Any value of the module can be shown, also one that a region makes [5.8].
        | Let(_, Pattern(_, PName name), value) when Modules.display name = Modules.sourceFunction -> keep (statement, value)
        | Let(_, Pattern(_, PName name), (Expr(_, (Fn _ | External _)) as value)) -> functions[name] <- (statement, value)
        | Let(_, _, (Expr(_, Bind(binder, _)) as value)) -> binders[binder.Module] <- (statement, value)
        | Let(_, _, value)
        | Do(_, value) -> keep (statement, value)
        | TypeDef _ -> kept.Add statement |> ignore
    pending.Push last
    while pending.Count > 0 do
        let value = pending.Pop()
        match value with
        | Expr(_, External(method', _)) ->
            match binders.TryGetValue method'.Module with
            | true, binder -> keep binder
            | _ -> ()
        | _ ->
            for name in Ast.free value do
                match functions.TryGetValue name with
                | true, found -> keep found
                | _ -> ()
    List.filter kept.Contains statements

/// The modules that make a program.
type private Loaded =
    { Modules: (Modules.ModuleSource * Region list) list
      Parsed: Dictionary<string, Parsed>
      /// The module with the host of the program, if anything needs one, and those that it depends on.
      Hosts: Set<string>
      DefinesMain: bool
      /// The tests of the package, each with its module, its name, and where it is exported [5.7].
      Tests: (string * string * Pos) list
      /// The module with the entry point.
      Root: string }

/// Analyzes programs. A module that has not changed since the last time is not analyzed again. If the session is not
/// 'lasting', it is for one program, and the library loses what the program does not reach. 'covered' has the files whose
/// statements are noted when they run, by the numbers of the files.
type Session(outer: Source list, covered: string option list, lasting: bool) =
    let outer = outer |> List.map (fun s -> Parser.parseFile -3 s.Text)
    let foundation = foundationOf outer
    let algebra = foundation.Algebra
    let shared = Env foundation.Scope
    let numbers = Dictionary<struct (string * string), int>()
    let known = Dictionary<int, Parsed>()
    let units = Dictionary<int, Unit>()
    /// The paths of the modules whose definitions are in 'shared'.
    let defined = HashSet<string>()
    /// What macros have run while the program was compiled, with the places that they note.
    let macros = List<Reflection.Assembly * Pos[]>()
    /// The module that 'Try' analyzes. Its definitions stay apart from those that other modules see.
    let mutable tried : int option = None

    /// Whether an internal name is of a module.
    let isOf (path: string) (name: string) = path <> "" && name.EndsWith("~" + path, StringComparison.Ordinal)

    let numberOf (source: Source) =
        let key = struct (source.Path, source.Module)
        match numbers.TryGetValue key with
        | true, number -> number
        | _ ->
            let number = numbers.Count
            numbers[key] <- number
            number

    let parse (source: Source) : Parsed =
        let number = numberOf source
        match known.TryGetValue number with
        | true, parsed when parsed.Source = source -> parsed
        | _ ->
            // A region of a package of the toolchain is named after its module, which is not the path of an i file, so
            // that runtime errors leave it out as they leave out the rest of the package.
            let name =
                if source.Path <> "" && Project.isBundled source.Path then source.Module.Replace('/', ':') else source.Path
            let text, regions = Regions.split name source.Text
            let faults = Faults()
            let file, excuses = Parser.parseParts faults number text
            let parsed =
                { Source = source
                  Digest = digest [ source.Text ]
                  Number = number
                  File = file
                  Regions = regions
                  Calls = calledByRegions regions
                  Faults = faults.All
                  Excuses = excuses }
            known[number] <- parsed
            parsed

    let load (faultsOf: string -> Faults) (sources: Source list) : Loaded =
        let sources = withStandard sources
        // The program's files come first in positions, in the order of the sources.
        for source in sources do numberOf source |> ignore
        let parsed = Dictionary<string, Parsed>()
        // The entry point is in the module of a program that is one file, and otherwise in the 'main' module of the
        // first package, which is the package of the program.
        let package = Project.packageOf sources.Head.Module
        let root = if package = "" then "" else package + "/main"
        let available = Dictionary<string, Source>()
        for source in sources do available.TryAdd(source.Module, source) |> ignore
        // What every module imports without writing it [3.14]. The modules of 'std' are what it is made of.
        let prelude =
            match available.TryGetValue "std/prelude" with
            | true, source -> (parse source).File.Imports
            | _ -> []
        let read (source: Source) : Modules.ModuleSource =
            let own = parse source
            parsed[source.Module] <- own
            let m : Modules.ModuleSource =
                { Module = source.Module; Packages = "std" :: source.Packages; File = own.File }
            if Project.packageOf source.Module = "std" then m
            else Modules.withPrelude prelude (usedNames source.Text own.Regions) m
        // Every module of the package of the program is part of it.
        let written = [ for source in sources do if Project.packageOf source.Module = package then yield read source ]
        // The modules of its dependencies that the program imports, directly or through one another.
        let library = List<Modules.ModuleSource>()
        let rec need (path: string) =
            match available.TryGetValue path with
            | true, source when not (parsed.ContainsKey path) ->
                let m = read source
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
                              let message = $"'{import.Path}' is a test module, which only 'i test' reads."
                              (faultsOf m.Module).Report("5.7", import.At, message) ]
        /// The modules that a module depends on, and the module itself.
        let rec needed (found: Set<string>) (path: string) =
            match available.TryGetValue path with
            | true, source when not (found.Contains path) ->
                (parse source).File.Imports |> List.fold (fun found import -> needed found import.Path) (found.Add path)
            | _ -> found
        let hosts = lazy needed Set.empty hostModule
        // A call of '@' can need services, which the library has to provide. Whether it does is known too late.
        let calls =
            Seq.append written library
            |> Seq.exists (fun m -> parsed[m.Module].Source.Text.Contains '@' && not (hosts.Value.Contains m.Module))
        // Only a program with an entry point needs what runs it.
        let runs =
            [ if definesMain || not tests.IsEmpty then yield hostModule, "run"
              if calls then yield hostModule, "expand"
              if not tests.IsEmpty then
                  yield testingModule, "main"
                  yield testingModule, "case"
                  yield "std/arrays", "of" ]
        for path, _ in runs do need path
        let regionsOf (m: Modules.ModuleSource) = parsed[m.Module].Regions
        let library =
            if lasting then [ for m in library -> m, regionsOf m ]
            else
                [ for m in library ->
                      let library : Modules.LibrarySource =
                          { Source = m; Calls = parsed[m.Module].Calls; HasRegions = not (regionsOf m).IsEmpty }
                      library ]
                |> Modules.prune isBuiltin runs written
                |> List.map (fun m -> m.Source, if m.HasRegions then regionsOf m.Source else [])
        { Modules = [ for m in written -> m, regionsOf m ] @ library
          Parsed = parsed
          Hosts = if runs.IsEmpty then Set.empty else hosts.Value
          DefinesMain = definesMain
          Tests = tests
          Root = root }

    /// Checks the definitions that a call of '@' needs, apart from the program that makes it. 'provided' are the services
    /// that the call can need.
    let defineEarly (provided: (Def * Ty) list) (statements: Stmt list) (place: Pos) : Macro.Definitions =
        let own = foundationOf outer
        let algebra = own.Algebra
        let faults = Faults()
        let checker = Checker(algebra, own.Facts, faults)
        let scope = Env own.Scope
        checker.Define(statements, scope, (fun _ _ -> ()))
        // An error in the definitions is reported where the module that has them is checked.
        if faults.Count > 0 then giveUp place
        let isSyntax (t: Ty) =
            match algebra.Kinds t with
            | [ Con(Some d, _, _) ] -> own.WellKnown.ContainsKey d && Emit.numberOf own.WellKnown d = Emit.SyntaxNumber
            | _ -> false
        let callee (name: string) : Macro.Callee =
            let parameters, arrows =
                match scope.TryName name |> Option.map algebra.Kinds with
                | Some [ FunctionType(parameters, arrows) ] -> parameters, arrows
                | _ -> [], []
            let receives (key: Key) : Macro.Receives =
                let types =
                    [ for arrow in arrows do
                          let named = arrow.Parameters |> List.tryFind (fun p -> match key with KLab l -> p.Name = Some l | KPos _ -> false)
                          let key = match named with Some parameter -> parameter.Key | None -> key
                          for input in algebra.Kinds arrow.Input do
                              let t = typeAt key input
                              if t <> never then yield t ]
                // The check of the call reports an argument that the function does not take.
                if List.forall isSyntax types then Macro.Itself
                else Macro.Its(fun atom -> types |> List.forall (fun t -> algebra.Fits(Atom atom, t)))
            { IsGeneric = not parameters.IsEmpty; Receives = receives }
        let check (value: Expr) : TypeX option * bool =
            let place = Ast.exprPos value
            let faults = Faults()
            let t, _ = Checker(algebra, own.Facts, faults).Expr(value, scope, None)
            for fault in faults.All do raise (CompileError(fault.Rule, fault.Message, fault.Pos))
            // The value is a function that makes the call, and needs what the call does.
            let output, need =
                match algebra.Members t with
                | [ FunctionType(_, [ signature ]) ] -> signature.Output, signature.Needs
                | _ -> invalidOp "The call is not a function."
            for service, _ as needed in need.Services do
                if not (provided |> List.exists (fun (other, _) -> other.Name = service.Name)) then
                    let offer =
                        if provided.IsEmpty then $"It provides nothing in a module on which '{hostModule}' depends."
                        else $"It provides only {listed provided}."
                    fail "7.1" place $"'@' cannot call a function that needs {algebra.Show(snd needed)}. {offer}"
            let written = if algebra.Fits(output, Data) then algebra.Written(output, place) else None
            if written.IsNone && not (isSyntax output) then
                fail "7.1" place
                    $"The result of this call is {algebra.Show output}. It must be '#Syntax', or data, which can be written into the program."
            (if isSyntax output then None else written), need <> noNeed
        let run (value: Expr) : obj =
            let place = Ast.exprPos value
            checker.Expr(value, scope, None) |> ignore
            let image, noted = emit ("Macro" + Guid.NewGuid().ToString "N") Release [] covered Set.empty own statements value
            let assembly = Reflection.Assembly.Load image
            // The value has the place where the program makes the call, which has not run yet.
            macros.Add((assembly, [| for at in noted -> if at = place then builtinPos else at |]))
            let run = nonNull ((nonNull (assembly.GetType "$Program")).GetMethod "Run")
            I.Runtime.Scheduler.Complete(fun () -> nonNull (run.Invoke(null, null)) :?> Threading.Tasks.Task<obj>)
        let constructors =
            lazy
                dict [ for pair in own.WellKnown -> pair.Value, pair.Key.Name
                       for statement in statements do
                           match statement with
                           | TypeDef(_, name, _, _) when Ast.isNominal name ->
                               yield Emit.numberOf own.WellKnown own.Facts.TypeDefs[statement], name
                           | _ -> () ]
        { Callee = callee
          Check = check
          Value = run
          Constructor = fun id -> match constructors.Value.TryGetValue id with | true, name -> Some name | _ -> None }

    /// Analyzes a module. 'host' provides the services of its calls of '@', if the program has it.
    let analyze (parsed: Parsed) (m: Modules.ModuleSource) (regions: Region list) (host: Unit option) (imports: (Import * Unit option) list) : Unit =
        let faults = Faults()
        let provider = Modules.unique hostModule "expand"
        let reads = List<Reads.Read>()
        let expanderHost : Macro.Host =
            { Define =
                defineEarly (
                    match host with
                    | Some unit when (unit.Scope.TryName provider).IsSome -> providedBy algebra unit.Scope provider
                    | _ -> [])
              Basics = basics.Value
              IsBuiltin = isBuiltin
              Provider = provider
              Directory = Project.directoryOf(parsed.Source).Replace(Path.DirectorySeparatorChar, '/')
              Note =
                fun path ->
                    let path = Path.GetFullPath path
                    // The tasks of a call can read at the same time. What was there before the first look counts, so that a
                    // change in the meantime is noticed.
                    lock reads (fun () ->
                        if not (reads.Exists(fun read -> read.Path = path)) then reads.Add(Reads.look path)) }
        // The names of a program that is one file are not unique, so they have a scope of their own.
        let apart = m.Module = "" || tried = Some parsed.Number
        // A region must not see what the module defined before it changed.
        if not apart && not (defined.Add m.Module) then shared.Forget(isOf m.Module)
        let before = List<Unit>()
        for import in host :: List.map snd imports do
            match import with
            | Some unit ->
                for other in unit.Before @ [ unit ] do
                    if not (before.Contains other) then before.Add other
            | None -> ()
        let before = List.ofSeq before
        /// The nominal types whose constructors other modules can use.
        let shown = set [ for export in parsed.File.Exports do if export.Constructor then yield Modules.unique m.Module export.Name ]
        let expand (faults: Faults) (statements: Stmt list) =
            Macro.Expander(faults, expanderHost, [ for unit in before -> unit.Expander ], shown, statements)
        let define (statements: Stmt list) =
            let apart = Faults()
            let scope = Env shared
            Checker(algebra, Facts(), apart).Define((expand apart statements).Statements, scope, (fun _ _ -> ()))
            if apart.Count = 0 then Some scope else None
        let weave = weave faults algebra define (Interop.referencePaths ()) m.Module parsed.Number regions
        let surfaces = [ for import, unit in imports -> import, unit |> Option.map (fun unit -> unit.Linked.Surface) ]
        let names = set [ for export in parsed.File.Exports -> export.Name ]
        let linked = Modules.link faults isBuiltin weave parsed.Excuses names surfaces m
        let expander = expand faults linked.Statements
        let statements = expander.Statements
        let scope = if apart then Env shared else shared
        let facts = if lasting then Facts true else foundation.Facts
        let refuse (need: Need) (place: Pos) =
            if need <> noNeed then
                let message =
                    $"A top-level value cannot use a service, but this needs {algebra.ShowNeed need}. Use the service in a function."
                faults.Report("4.14", place, message)
        Checker(algebra, facts, faults).Define(statements, scope, refuse)
        // Other modules follow. They can use the keys of a nominal type if they can use its constructor [3.14].
        for pair in facts.TypeDefs do
            match pair.Key with
            | TypeDef(at, name, _, _) when at.File = parsed.Number && pair.Value.IsNominal && not (shown.Contains name) ->
                pair.Value.Hidden <- parsed.Number
            | _ -> ()
        /// The nominal type of the value before a '.', if it has one.
        let receiver (at: Pos) =
            match facts.Types.TryGetValue at with
            | true, t ->
                match algebra.Kinds t |> List.map (function Con(Some d, _, _) -> Some d.Name | _ -> None) |> List.distinct with
                | [ Some name ] when name.Contains '~' || m.Module = "" -> Some(Modules.symbol name)
                | _ -> None
            | _ -> None
        let layout =
            lazy
                let text, _ = Regions.split "" parsed.Source.Text
                Tokens.Layout(parsed.Number, text)
        let survey (probe: Pos -> Index.Scope -> unit) =
            let names = meanings receiver facts linked
            // Only an editor asks for the names in regions.
            let foreign =
                if lasting then List.collect (foreignNames m.Module parsed.Number names.Name) parsed.Regions else []
            Index.build layout.Value names probe m.Module parsed.File foreign
        { Parsed = parsed
          Module = m
          Regions = regions
          Imports = host :: List.map snd imports
          Before = before
          Linked = linked
          Expander = expander
          Statements = statements
          Scope = scope
          Facts = facts
          Faults = faults.All
          Reads = List.ofSeq reads
          Layout = layout
          Survey = survey
          Names = lazy survey (fun _ _ -> ()) }

    /// The names of a module without errors that it binds, imports, or defines and never uses [3.10] [3.14]. A name that a
    /// pattern binds counts as used if it is mentioned as it is written, or after expansion: a macro can drop an
    /// argument, and can use a name of its caller.
    let unused (unit: Unit) (entry: string list) : Fault list =
        let expanded = lazy Unused.mentioned unit.Statements
        [ for rule, pos, bound, message in idle unit.Names.Value unit.Parsed.File unit.Parsed.Calls entry do
              match bound with
              | Some binding when expanded.Value.Contains(struct (binding.Node, binding.Name)) -> ()
              | _ -> yield { Rule = rule; Message = message; Pos = Some pos } ]

    /// The entry point or the tests, checked and called, after the definitions of the program.
    let mutable last = unitValue

    /// A module as it is written, also one that the program does not import.
    member _.Parse(source: Source) : Parsed = parse source

    /// The source whose number is in a position.
    member _.SourceOf(file: int) : Source option =
        match known.TryGetValue file with
        | true, parsed -> Some parsed.Source
        | _ -> None

    /// Analyzes one module with another text. What the session knows about the program does not change.
    member x.Try(sources: Source list, changed: Source) : Unit =
        let number = numberOf changed
        let is (source: Source) = source.Path = changed.Path && source.Module = changed.Module
        let keep (table: Dictionary<int, 'a>) =
            match table.TryGetValue number with
            | true, value -> fun () -> table[number] <- value
            | _ -> fun () -> table.Remove number |> ignore
        let restore = [ keep known; keep units ]
        tried <- Some number
        try
            shared.Without(
                isOf changed.Module,
                fun () ->
                    let program = x.Analyze([ for s in sources -> if is s then changed else s ], only = changed.Module)
                    List.last program.Units)
        finally
            tried <- None
            for step in restore do step ()

    /// Analyzes a program, whose sources are those of its package and then those of its dependencies. With 'only', the
    /// modules that this one does not need are left out. 'proceed' is asked before each module, and ends the analysis if
    /// it is false. The next one goes on from there.
    member _.Analyze(sources: Source list, ?only: string, ?proceed: unit -> bool) : Program =
        let proceed = defaultArg proceed (fun () -> true)
        let found = Dictionary<string, Faults>()
        let faultsOf (path: string) =
            match found.TryGetValue path with
            | true, faults -> faults
            | _ ->
                let faults = Faults()
                found[path] <- faults
                faults
        let loaded = load faultsOf sources
        let regions = dict [ for m, regions in loaded.Modules -> m.Module, regions ]
        let current = Dictionary<string, Unit>()
        let arranged =
            // Any other module can have calls that need the host. It depends on none of them.
            let hosts, others =
                Modules.order (fun m -> faultsOf m.Module) (List.map fst loaded.Modules)
                |> List.partition (fun (m, _) -> loaded.Hosts.Contains m.Module)
            hosts @ others
        let arranged =
            match only with
            | None -> arranged
            | Some path ->
                // Each module follows those that it imports, so that walking backwards meets who needs a module first.
                let needed = HashSet<string>([ path; if not (loaded.Hosts.Contains path) then hostModule ])
                let reached =
                    [ for m, imports in List.rev arranged do
                          if needed.Contains m.Module then
                              for _, target in imports do target |> Option.iter (fun t -> needed.Add t.Module |> ignore)
                              yield m, imports ]
                List.rev reached
        let ordered =
            [ for m, imports in arranged do
                  let parsed = loaded.Parsed[m.Module]
                  let imports = [ for import, target in imports -> import, target |> Option.map (fun t -> current[t.Module]) ]
                  let host =
                      match current.TryGetValue hostModule with
                      | true, unit when not (loaded.Hosts.Contains m.Module) -> Some unit
                      | _ -> None
                  let unit =
                      match units.TryGetValue parsed.Number with
                      | true, unit when
                          obj.ReferenceEquals(unit.Parsed, parsed)
                          && unit.Module.File.Imports = m.File.Imports
                          && unit.Imports = host :: List.map snd imports
                          && List.forall Reads.isCurrent unit.Reads
                          -> unit
                      | _ ->
                          if not (proceed ()) then raise (OperationCanceledException())
                          analyze parsed m regions[m.Module] host imports
                  units[parsed.Number] <- unit
                  current[m.Module] <- unit
                  yield unit ]
        // Of a program without a 'main' module, the last module is as good as any.
        let root = match current.TryGetValue loaded.Root with | true, unit -> unit | _ -> List.last ordered
        let own = [ for unit in ordered -> unit, unit.Parsed.Faults @ (faultsOf unit.Module.Module).All @ unit.Faults ]
        let faults = List.collect snd own
        let unused =
            [ for unit, faults in own do
                  let path = unit.Module.Module
                  // The prelude is a list of imports for other modules.
                  if faults.IsEmpty && path <> "std/prelude"
                     && Project.packageOf path = Project.packageOf sources.Head.Module then
                      yield! unused unit (if path = loaded.Root then [ "main"; Modules.sourceFunction ] else [ Modules.sourceFunction ]) ]
        let faults =
            if not faults.IsEmpty || only.IsSome then faults
            else
                let entered = Faults()
                let checker = Checker(algebra, foundation.Facts, entered)
                let position =
                    root.Parsed.File.Statements |> List.tryPick (function
                        | Let(p, pattern, _) when List.contains "main" (Ast.patNames pattern) -> Some p
                        | _ -> None)
                let toolchain =
                    lazy
                        [ yield string Environment.Version
                          for t in [ typeof<Faults>; typeof<I.Runtime.SetValue> ] do
                              yield string t.Assembly.ManifestModule.ModuleVersionId
                          yield! Languages.Identities
                          yield! Interop.referenceIdentities () ]
                /// What a test runs is the code of its module, of the modules that this one uses, and of those that run it.
                let codes = Dictionary<string, string>()
                let codeOf (path: string) =
                    match codes.TryGetValue path with
                    | true, code -> code
                    | _ ->
                        let used =
                            [ for path in [ path; testingModule; hostModule ] do
                                  yield! current[path].Before
                                  yield current[path] ]
                            |> List.map (fun unit ->
                                let reads = [ for read in unit.Reads do yield! [ read.Path; read.Held ] ]
                                $"{unit.Module.Module} {digest (unit.Parsed.Digest :: reads)}")
                            |> List.distinct
                            |> List.sort
                        let code = digest (toolchain.Value @ used)
                        codes[path] <- code
                        code
                let start () = entry loaded.DefinesMain loaded.Tests codeOf loaded.Root position root.Scope checker
                last <- entered.Attempt((fun () -> unitValue), start)
                checker.Expr(last, root.Scope, None) |> ignore
                entered.All
        { Units = ordered
          Algebra = algebra
          Scope = root.Scope
          Resolve = root.Linked.Resolve
          Faults = faults
          Unused = unused }

    /// Generates the assembly of the program that was analyzed last, which has no errors.
    member _.Emit(name: string, configuration: Configuration, sources: Source list, program: Program) : byte[] =
        let reached =
            set [ for assembly, noted in macros do
                      if noted.Length > 0 then
                          let notes = nonNull ((nonNull (assembly.GetType "$Shapes")).GetField "Notes")
                          for place, hasRun in Array.zip noted (nonNull (notes.GetValue null) :?> bool[]) do
                              if hasRun then place ]
        let statements = [ for unit in program.Units do yield! unit.Statements ]
        let statements = if configuration = Release then used statements last else statements
        emit name configuration (paths (withStandard sources)) covered reached foundation statements last |> fst

    /// The languages of the regions of a program, each with its region.
    member _.Regions(sources: Source list) : Region list =
        [ for _, regions in (load (fun _ -> Faults()) sources).Modules do yield! regions ]

/// Checks a program. The exception has all of its errors.
let check (outer: Source list) (sources: Source list) : Program =
    let program = Session(outer, [], false).Analyze sources
    if program.Errors.IsEmpty then program else raise (CompileErrors program.Errors)

/// Compiles a program to an assembly image. 'note' receives what it has read, also if it has errors: when any of that has
/// changed, the program has to be compiled again.
let compileNoting (note: Reads.Read list -> unit) (configuration: Configuration) (name: string) (outer: Source list) (sources: Source list) : byte[] =
    let session = Session(outer, covered configuration sources, false)
    let program = session.Analyze sources
    note program.Reads
    if not program.Errors.IsEmpty then raise (CompileErrors program.Errors)
    session.Emit(name, configuration, sources, program)

/// Compiles a program to an assembly image.
let compile (configuration: Configuration) = compileNoting ignore configuration

/// Returns each top-level name of a program with its type, in the order of the text. A name in a module has the module
/// path. 'package' is that of the program.
let types (package: string) (program: Program) : (string * string) list =
    [ for unit in program.Units do
          let path = unit.Module.Module
          if Project.packageOf path = package then
              for statement in unit.Statements do
                  let names =
                      match statement with
                      | Let(_, pattern, _) -> Ast.patNames pattern
                      | TypeDef(_, name, _, _) when Ast.isNominal name -> [ name ]
                      | _ -> []
                  for name in names do
                      let shown = Modules.display name
                      yield
                          (if path = "" then shown else $"{path}.{shown}"),
                          Modules.display (program.Algebra.Show unit.Scope.Names[name]) ]

/// The shared frameworks that the regions of a program use in addition to .NET, without compiling the program. A
/// build needs them before it compiles.
let frameworks (sources: Source list) : string list =
    [ for region in Session([], [], false).Regions sources do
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
