// SPDX-License-Identifier: GPL-3.0-or-later

/// What an editor asks about a program: what a name means, where it is defined and used, what can be written at a place,
/// and how to change a name everywhere. The answers come from the index of names and from the checker. The language
/// server puts them into the form of its protocol.
module I.Cli.Editor

open System
open System.Collections.Generic
open System.IO
open System.Text.RegularExpressions
open I.Compiler
open I.Compiler.Index
open I.Cli.Workspace

/// What a name denotes, for the icon or the color that an editor gives it.
type Kind =
    | Function
    | Value
    | Parameter
    | Type
    | Module
    | Label
    | Keyword

/// The reason why a change is refused.
exception Refused of string

// ---- what a name means ----

let internal rangeOf (view: View) (at: Pos) (length: int) : Range option =
    view.Session.SourceOf at.File
    |> Option.map (fun source ->
        { Path = source.Path
          From = { Line = at.Line; Column = at.Column }
          To = { Line = at.Line; Column = at.Column + length } })

let internal unitAt (view: View) (path: string) =
    if view.Unit.Module.Module = path then Some view.Unit
    else view.Program.Units |> List.tryFind (fun unit -> unit.Module.Module = path)

/// The token that is 'distance' tokens after the one at a place.
let token (unit: Compiler.Unit) (at: Pos) (distance: int) : (Pos * Tokens.Token) option =
    let layout = unit.Layout.Value
    layout.IndexOf at
    |> Option.map ((+) distance)
    |> Option.filter (fun i -> i >= 0 && i < layout.Tokens.Length)
    |> Option.map (fun i -> layout.Tokens[i])

/// The name at a place. The end of a name belongs to it, because a cursor stands there after typing.
let internal nameAt (unit: Compiler.Unit) (at: Place) : Occurrence option =
    unit.Names.Value.Occurrences
    |> Seq.filter (fun o ->
        o.Pos.Line = at.Line && o.Pos.Column <= at.Column && at.Column <= o.Pos.Column + o.Text.Length)
    |> Seq.sortBy (fun o -> -o.Pos.Column)
    |> Seq.tryHead

/// The module that a symbol belongs to. What a function or a block binds has none.
let rec private homeOf (symbol: Symbol) : string option =
    match symbol with
    | Global(path, _)
    | Symbol.Module path -> Some path
    | Symbol.Label(owner, _) -> homeOf owner
    | Local _
    | Builtin _
    | Unknown _ -> None

/// The type at a label of a set, or that of a parameter of a function.
let internal partOf (view: View) (name: string) (t: Ty) : Ty option =
    let algebra = view.Program.Algebra
    let found =
        [ for m in algebra.Kinds t do
              match m with
              | FunctionType(_, arrows) ->
                  for arrow in arrows do
                      let key =
                          match arrow.Parameters |> List.tryFind (fun p -> p.Name = Some name) with
                          | Some parameter -> parameter.Key
                          | None -> KLab name
                      for input in algebra.Kinds arrow.Input do
                          match partAt key input, furtherAt key input with
                          | Some t, _ -> yield t
                          | None, t -> if t <> never then yield t
              | m -> yield! Option.toList (partAt (KLab name) m) ]
    if found.IsEmpty then None else Some(algebra.UnionOf found)

let internal noted (unit: Compiler.Unit) (at: Pos) : Ty option =
    match unit.Facts.Types.TryGetValue at with
    | true, t -> Some t
    | _ -> None

/// The type of what a function or a block binds at a place. That of a service has the place of the type, 'name : #Type'.
let internal bound (unit: Compiler.Unit) (at: Pos) : Ty option =
    match noted unit at, token unit at 1, token unit at 2 with
    | None, Some(_, { Text = ":" }), Some(place, _) -> noted unit place
    | found, _, _ -> found

let rec internal typeOf (view: View) (symbol: Symbol) : Ty option =
    match symbol with
    | Local at -> bound view.Unit at
    | Global(path, name) ->
        unitAt view path
        |> Option.bind (fun unit ->
            let name = Modules.unique path name
            // A nominal type has its constructor, and another type has what it stands for.
            unit.Scope.TryName name
            |> Option.orElseWith (fun () ->
                match unit.Scope.TryType name with
                | Some(Check.Named definition) -> definition.Body
                | _ -> None))
    | Builtin name -> view.Unit.Scope.TryName name
    | Symbol.Label(owner, name) -> typeOf view owner |> Option.bind (partOf view name)
    | Symbol.Module _
    | Unknown _ -> None

/// Whether a function takes labels that it does not write [3.8].
let private takesLabels (view: View) (owner: Symbol) : bool =
    match typeOf view owner |> Option.map view.Program.Algebra.Kinds with
    | Some [ FunctionType(_, arrows) ] ->
        arrows |> List.exists (fun arrow -> view.Program.Algebra.Kinds arrow.Input |> List.exists (fun t -> furtherAt (KLab "") t <> never))
    | _ -> false

/// The module and the place where a symbol gets its meaning.
let rec internal definitionOf (view: View) (symbol: Symbol) : (Compiler.Unit * Occurrence) option =
    match symbol with
    | Builtin _
    | Unknown _ -> None
    | Symbol.Module path ->
        unitAt view path
        |> Option.map (fun unit ->
            let start = { File = unit.Parsed.Number; Line = 1; Column = 1 }
            unit, { Pos = start; Text = ""; Symbol = symbol; Defines = true; Takes = None })
    | _ ->
        let unit = match homeOf symbol with Some path -> unitAt view path | None -> Some view.Unit
        unit
        |> Option.bind (fun unit ->
            match unit.Names.Value.Definitions.Value.TryGetValue symbol with
            | true, o -> Some(unit, o)
            | _ -> None)
        |> Option.orElseWith (fun () ->
            match symbol with
            // A label that a function takes with '.. =' has no other definition.
            | Symbol.Label(owner, _) when takesLabels view owner -> definitionOf view owner
            | _ -> None)

/// The type of a name where it is written. After a '.', the checker has noted the value before it, or what the module
/// before it exports.
let internal typeAt (view: View) (o: Occurrence) : Ty option =
    let direct =
        match o.Symbol, token view.Unit o.Pos -1 with
        | Symbol.Module _, _ -> None
        | (Symbol.Label _ | Unknown _), Some(dot, { Text = "." }) -> noted view.Unit dot |> Option.bind (partOf view o.Text)
        | _, Some(dot, { Text = "." }) -> noted view.Unit dot
        | _ -> noted view.Unit o.Pos
    direct |> Option.orElseWith (fun () -> typeOf view o.Symbol)

let internal show (view: View) (t: Ty) : string =
    try Modules.display (view.Program.Algebra.Show t)
    with CompileError _ -> "_"

let internal isFunction (view: View) (t: Ty) : bool =
    match view.Program.Algebra.Members t with
    | FunctionType _ :: _ -> true
    | _ -> false

let internal isType (name: string) = name <> "" && (Char.IsAsciiLetterUpper name[0] || Ast.isNominal name)

let internal kindOf (view: View) (name: string) (symbol: Symbol) (t: Ty option) : Kind =
    match symbol with
    | Symbol.Module _ -> Module
    | Global(_, name) when isType name -> Type
    | Local _
    | Builtin _
    | Unknown _ when isType name -> Type
    | _ when Option.exists (isFunction view) t -> Function
    | Symbol.Label(owner, _) ->
        // The name of a parameter is a label of the calls.
        match typeOf view owner with
        | Some t when isFunction view t && not (owner |> function Global(_, n) -> isType n | _ -> false) -> Parameter
        | _ -> Label
    | Unknown _ -> Label
    | _ -> Value

// ---- the text around a definition ----

let internal linesOf (unit: Compiler.Unit) : string[] =
    unit.Parsed.Source.Text.Split '\n' |> Array.map _.TrimEnd('\r')

let internal isComment (line: string) = line.TrimStart().StartsWith("//", StringComparison.Ordinal)

let private proseOf (comment: string seq) : string =
    let lines =
        [ for line in comment do
              let text = line.TrimStart().TrimStart '/'
              if text.StartsWith ' ' then text.Substring 1 else text ]
    if lines |> List.exists _.Contains("SPDX-License-Identifier") then "" else String.Join("\n", lines)

/// The comment on the lines directly above a line.
let private commentAbove (lines: string[]) (line: int) : string =
    let rec first (n: int) = if n > 1 && isComment lines[n - 2] then first (n - 1) else n
    proseOf lines[first line - 1 .. line - 2]

/// The comments at the start of a module that no line of code follows directly.
let private commentOfModule (lines: string[]) : string =
    let rec blocks (from: int) =
        [ if from < lines.Length then
              if lines[from].Trim() = "" then yield! blocks (from + 1)
              elif isComment lines[from] then
                  let mutable upTo = from
                  while upTo < lines.Length && isComment lines[upTo] do upTo <- upTo + 1
                  if upTo = lines.Length || lines[upTo].Trim() = "" then
                      yield proseOf lines[from .. upTo - 1]
                      yield! blocks upTo ]
    String.Join("\n\n", blocks 0 |> List.filter ((<>) ""))

/// The first and the last token of a statement of a module, by its number.
let internal extent (unit: Compiler.Unit) (number: int) : (Pos * Pos) option =
    let layout = unit.Layout.Value
    let statements = unit.Parsed.File.Statements
    let index (n: int) = layout.IndexOf(Ast.stmtPos statements[n])
    let last = if number + 1 < statements.Length then index (number + 1) else Some layout.Tokens.Length
    match index number, last with
    | Some first, Some next when next > first ->
        // A region can follow the statement, with i code in it.
        let isOutside (i: int) =
            let line = (fst layout.Tokens[i]).Line
            unit.Parsed.Regions |> List.forall (fun r -> line < r.Line - 1 || line >= r.Line + r.Text.Split('\n').Length)
        let last = seq { next - 1 .. -1 .. first } |> Seq.find (fun i -> i = first || isOutside i)
        let at, final = layout.Tokens[last]
        Some(fst layout.Tokens[first], { at with Column = at.Column + final.Text.Length })
    | _ -> None

/// The number of the statement that defines a name at the top level.
let internal statementOf (unit: Compiler.Unit) (name: string) : int option =
    unit.Parsed.File.Statements |> List.tryFindIndex (fun s -> Index.defined s |> List.exists (snd >> (=) name))

/// The comment of a union of the module that lists a type, which explains a case that has none of its own.
let private unionComment (unit: Compiler.Unit) (lines: string[]) (name: string) : string =
    unit.Parsed.File.Statements
    |> List.tryPick (function
        | TypeDef(at, _, _, TypeX(_, TOr members)) when
            members |> List.exists (function TypeX(_, TName(case, _)) -> case = name | _ -> false)
            ->
            match commentAbove lines at.Line with
            | "" -> None
            | comment -> Some comment
        | _ -> None)
    |> Option.defaultValue ""

let internal docsOf (view: View) (symbol: Symbol) : string =
    match definitionOf view symbol with
    | None -> ""
    | Some(unit, o) ->
        let lines = linesOf unit
        match symbol with
        | Symbol.Module _ -> commentOfModule lines
        | Global(_, name) ->
            let line =
                match statementOf unit name with
                | Some n -> (Ast.stmtPos unit.Parsed.File.Statements[n]).Line
                // A region defines it.
                | None -> o.Pos.Line
            match commentAbove lines line with
            | "" -> unionComment unit lines name
            | comment -> comment
        // A comment describes what starts the line after it.
        | _ when lines[o.Pos.Line - 1].Substring(0, o.Pos.Column - 1).Trim() = "" -> commentAbove lines o.Pos.Line
        | _ -> ""

/// What the types and functions that every program has are [4.15].
let internal predefined =
    dict
        [ "Int", "Whole numbers of 64 bits."
          "Float", "Binary floating-point numbers of 64 bits."
          "String", "Text."
          "Array", "Values of one type in order, read by their index."
          "Data", "The values without functions and .NET objects in them. They can be compared."
          "Any", "Every value. A pattern has to say what a value is before anything else can be done with it."
          "Never", "No value."
          "Bool", "`#True` or `#False`."
          "#True", "The value of a condition that holds."
          "#False", "The value of a condition that does not hold."
          "#Fail", "The service that a function requires to raise an error of the type `E`."
          "#Syntax", "A piece of a program, which macros receive and return."
          "#Foreign", "Permission to call a function of a foreign region that is not `pure`: its type does not say all that it does. Only `main` receives it."
          "#Compiler", "The service of the compiler, which a macro can require to read code, place it, and compile a foreign region. No program has it while it runs."
          "panic", "Stops the program with a message. Use it for mistakes in the program, and `#Fail` for errors that a caller can handle." ]

/// The definition of a type as it is written, without its end if it is long.
let private typeText (unit: Compiler.Unit) (name: string) : string option =
    match statementOf unit name with
    | Some n when (match unit.Parsed.File.Statements[n] with TypeDef _ -> true | _ -> false) ->
        extent unit n
        |> Option.map (fun (first, last) ->
            let lines = (linesOf unit)[first.Line - 1 .. last.Line - 1]
            lines[lines.Length - 1] <- lines[lines.Length - 1].Substring(0, last.Column - 1)
            let shown = if lines.Length <= 40 then lines else Array.append lines[.. 38] [| "\t..." |]
            String.Join("\n", shown))
    | _ -> None

/// The i code and the text that describe a name.
let internal describe (view: View) (name: string) (symbol: Symbol) (t: Ty option) : string * string =
    let typed () =
        match t with
        | Some t -> $"{name} : {show view t}"
        | None -> name
    let code =
        match symbol with
        | Symbol.Module path -> path
        // The definition of a type in a block.
        | Local at when isType name && (match token view.Unit at 1 with Some(_, { Text = "=" }) -> true | _ -> false) ->
            let line = (linesOf view.Unit)[at.Line - 1]
            line.Trim()
        | Global(path, name) when isType name ->
            unitAt view path |> Option.bind (fun unit -> typeText unit name) |> Option.defaultWith typed
        | _ -> typed ()
    let docs =
        match symbol with
        | Builtin name when name.Contains '.' -> "A type of .NET."
        | Builtin name -> match predefined.TryGetValue name with | true, text -> text | _ -> ""
        | Local _ when isType name && code = name -> "A type parameter."
        | _ -> docsOf view symbol
    code, docs

/// The region at a line, with the language that serves it.
let internal regionAt (view: View) (at: Place) : (Region * ILanguageService option) option =
    view.Unit.Parsed.Regions
    |> List.tryFind (fun r -> at.Line >= r.Line && at.Line < r.Line + r.Text.Split('\n').Length)
    |> Option.map (fun region ->
        match Languages.CompilerOf region with
        | Some(:? ILanguageService as service) -> region, Some service
        | _ -> region, None)

/// Whether a place is in a region whose language spells names as .NET does [6.4]. Other languages spell them as i does.
let internal isDotNet (view: View) (at: Place) : bool =
    match regionAt view at with
    | Some(_, service) -> service.IsSome
    | None -> false

let internal served (view: View) (at: Place) (ask: ILanguageService -> Region -> ImportedFunction list -> string list -> 'a) : 'a option =
    match regionAt view at with
    | Some(region, Some service) -> Some(ask service region (Languages.ImportsOf region) (Interop.referencePaths () @ Languages.TypesOf region))
    | _ -> None

// ---- hover, definition, references ----

type Hover =
    { /// The language of 'Code', as Markdown names it.
      Language: string
      Code: string
      Text: string
      Range: Range option }

let hover (view: View) (at: Place) : Hover option =
    let known = nameAt view.Unit at
    let own =
        known
        |> Option.bind (fun o ->
            let code, docs = describe view o.Text o.Symbol (typeAt view o)
            // A name without a type or a comment says no more than what is written.
            if code = o.Text && docs = "" then None
            else Some { Language = "i"; Code = code; Text = docs; Range = rangeOf view o.Pos o.Text.Length })
    match regionAt view at, known with
    // An i function that a region calls. The language knows the most about what the region defines.
    | Some _, Some o when not o.Defines -> own
    | Some(region, Some _), _ ->
        served view at (fun service region imports references -> service.Hover(region, imports, references, at.Line, at.Column))
        |> Option.flatten
        |> Option.map (fun code ->
            let language =
                match region.Language with
                | "C#" -> "csharp"
                | "F#" -> "fsharp"
                | other -> other
            { Language = language; Code = code; Text = ""; Range = None })
    | _ -> own

let definition (view: View) (at: Place) : Range option =
    let place (symbol: Symbol) =
        definitionOf view symbol |> Option.bind (fun (_, o) -> rangeOf view o.Pos o.Text.Length)
    match nameAt view.Unit at with
    | Some o when not (o.Defines && isDotNet view at) -> place o.Symbol
    | _ ->
        served view at (fun service region imports references -> service.Definition(region, imports, references, at.Line, at.Column))
        |> Option.flatten
        |> Option.bind (function
            | InRegion(line, column) -> rangeOf view { File = view.Unit.Parsed.Number; Line = line; Column = column } 0
            | Imported name -> place (Global(view.Unit.Module.Module, name)))

/// The places in a region where the function that it defines at a place is written.
let internal inRegion (view: View) (unit: Compiler.Unit) (at: Place) : (int * int) list =
    served { view with Unit = unit } at (fun service region imports references ->
        service.References(region, imports, references, at.Line, at.Column))
    |> Option.defaultValue []

/// A place where a name is written.
type private Use =
    { Range: Range
      Text: string
      Defines: bool
      /// The place is in a region that spells names as .NET does [6.4].
      Foreign: bool
      /// The name in a pattern stands for a label too [4.16], and the symbol is that of the name or that of the label.
      Pair: (bool * string) option }

/// Every place where a symbol is written. A region can also mention the functions that it defines.
let private uses (view: View) (symbol: Symbol) : Use list =
    let at (pos: Pos) (o: Occurrence) (foreign: bool) =
        rangeOf view pos o.Text.Length
        |> Option.map (fun range ->
            let isLabel = o.Symbol <> symbol
            let pair =
                match o.Takes with
                | Some(Symbol.Label(_, name) | Unknown name) -> Some(isLabel, name)
                | _ -> None
            { Range = range; Text = o.Text; Defines = o.Defines && pos = o.Pos && not isLabel; Foreign = foreign; Pair = pair })
        |> Option.toList
    [ for unit in view.Program.Units do
          let names = unit.Names.Value
          for o in Seq.append names.Header (names.Statements |> Seq.collect (fun (_, survey) -> survey.Occurrences)) do
              if o.Symbol = symbol || o.Takes = Some symbol then yield! at o.Pos o false
          for o in names.Regions do
              if o.Symbol = symbol then
                  let isForeign = isDotNet { view with Unit = unit } { Line = o.Pos.Line; Column = o.Pos.Column }
                  yield! at o.Pos o isForeign
                  if o.Defines then
                      for line, column in inRegion view unit { Line = o.Pos.Line; Column = o.Pos.Column } do
                          yield! at { o.Pos with Line = line; Column = column } o true ]
    |> List.distinct

/// The places of a name that a region has for itself.
let private localToRegion (view: View) (at: Place) : Range list =
    let lines = linesOf view.Unit
    [ for line, column in inRegion view view.Unit at do
          let length = lines[line - 1].Substring(column - 1) |> Seq.takeWhile (fun c -> Char.IsLetterOrDigit c || c = '_') |> Seq.length
          yield! Option.toList (rangeOf view { File = view.Unit.Parsed.Number; Line = line; Column = column } length) ]

/// Looks up the programs in which the name at a place can be written: only the file has what a function or a block
/// binds, or what a region has for itself.
let private around (workspace: Workspace) (path: string) (at: Place) : unit -> View list =
    match workspace.View path with
    | None -> fun () -> []
    | Some view ->
        let rec isLocal (symbol: Symbol) =
            match symbol with
            | Local _
            | Symbol.Module _ -> true
            | Symbol.Label(owner, _) -> isLocal owner
            | _ -> false
        match nameAt view.Unit at with
        | Some o when not (isLocal o.Symbol) -> fun () -> workspace.Views path
        | _ -> fun () -> Option.toList (workspace.View path)

/// Where the name at a place is written, in every program of the workspace that has the file. 'definitions' says whether
/// its definition counts.
let references (workspace: Workspace) (path: string) (at: Place) (definitions: bool) : Range list =
    [ for view in around workspace path at () do
          match nameAt view.Unit at with
          | Some { Symbol = Unknown _ } -> ()
          | Some o ->
              for place in uses view o.Symbol do
                  if definitions || not place.Defines then yield place.Range
          | None -> yield! localToRegion view at ]
    |> List.distinct
    |> List.sort

/// The same name in the file, each with whether it is defined there.
let highlights (view: View) (at: Place) : (Range * bool) list =
    match nameAt view.Unit at with
    | Some { Symbol = Unknown _ } -> []
    | Some o ->
        let file = { view with Program = { view.Program with Units = [ view.Unit ] } }
        [ for place in uses file o.Symbol -> place.Range, place.Defines ]
    | None -> [ for range in localToRegion view at -> range, false ]

// ---- rename ----

/// The name at a place that can get another one. The change is refused where the name is not that of the program.
let renamed (view: View) (at: Place) : Range * string =
    match nameAt view.Unit at with
    | None ->
        let place = localToRegion view at |> List.tryFind (fun r -> r.From <= at && at <= r.To)
        match place with
        | Some range ->
            let line = (linesOf view.Unit)[at.Line - 1]
            range, line.Substring(range.From.Column - 1, range.To.Column - range.From.Column)
        | None -> raise (Refused "There is no name here.")
    | Some o ->
        let written = o.Text.TrimStart '_'
        match o.Symbol with
        | Unknown _ -> raise (Refused $"It is not known where '{written}' is defined.")
        | Builtin _ -> raise (Refused $"Every program has '{written}'.")
        | Symbol.Module _ when o.Text.Contains '/' -> raise (Refused "The path of a module is that of its file.")
        | Symbol.Module path when not (view.Unit.Parsed.File.Imports |> List.exists (fun i -> i.Path = path)) ->
            raise (Refused $"Every module has '{written}'. Import '{path}' to give it another name.")
        | Symbol.Module _ -> ()
        | symbol ->
            match definitionOf view symbol with
            | Some(_, o) when o.Symbol <> symbol -> raise (Refused $"'{written}' has no definition, because '{o.Text}' takes every label.")
            | Some(unit, _) when Project.isBundled unit.Parsed.Source.Path ->
                let package = Project.packageOf unit.Module.Module
                raise (Refused $"'{written}' is defined in the package '{package}', which comes with the toolchain.")
            | Some(unit, _) when Project.isCached unit.Parsed.Source.Path ->
                let package = Project.packageOf unit.Module.Module
                raise (Refused $"'{written}' is defined in the package '{package}', which comes from a git repository.")
            | _ -> ()
        match rangeOf view o.Pos o.Text.Length with
        | Some range -> range, written
        | None -> raise (Refused "There is no name here.")

/// Applies changes to a text. They do not overlap.
let apply (text: string) (edits: Edit list) : string =
    let lines = text.Split '\n'
    let starts = Array.scan (fun at (line: string) -> at + line.Length + 1) 0 lines
    let offset (place: Place) = starts[place.Line - 1] + place.Column - 1
    edits
    |> List.sortByDescending (fun e -> e.Range.From)
    |> List.fold (fun (text: string) e ->
        let first, last = offset e.Range.From, offset e.Range.To
        text.Substring(0, first) + e.Text + text.Substring last) text

/// Which names of a program mean the same: each name in the order of the text, by the number of its meaning. A change of
/// a name leaves this as it is, unless another name now means something else.
let private meanings (view: View) : string list =
    let numbers = Dictionary<Symbol, string>()
    let number (symbol: Symbol) =
        match symbol with
        | Unknown name
        | Builtin name -> name
        | _ ->
            match numbers.TryGetValue symbol with
            | true, number -> number
            | _ ->
                let number = string numbers.Count
                numbers[symbol] <- number
                number
    [ for unit in view.Program.Units do
          let names = unit.Names.Value
          for o in names.Header do
              // A module can get an alias, which is another name in the import.
              if not o.Symbol.IsModule || o.Text.Contains '/' then yield number o.Symbol
          for _, survey in names.Statements do
              for o in survey.Occurrences do
                  yield! o.Takes |> Option.map number |> Option.toList
                  yield number o.Symbol
          for o in names.Regions -> number o.Symbol ]

let private validName = Regex(@"^(#[A-Z][A-Za-z0-9_]*|[A-Z][A-Za-z0-9_]*|[a-z][a-z0-9_]*)$")

/// Gives the name at a place another one everywhere. The change is tried first: it is refused if the program gets an error,
/// or if any name would mean something else.
let rename (workspace: Workspace) (path: string) (at: Place) (name: string) : Edit list =
    let programs = around workspace path at
    let views = programs ()
    let change (view: View) : Edit list =
        renamed view at |> ignore
        match nameAt view.Unit at with
        | None -> [ for range in localToRegion view at -> { Range = range; Text = name } ]
        | Some o ->
            let inRegions = (regionAt view at).IsSome
            /// The name as i writes it. A region writes 'HttpGet' for 'http_get', and 'Clock' for '#Clock'.
            let written =
                match o.Symbol with
                | Symbol.Global(_, name)
                | Symbol.Label(_, name) when inRegions -> name
                | _ -> o.Text.TrimStart '_'
            let name = if Ast.isNominal written && not (Ast.isNominal name) then "#" + name else name
            let own = if isDotNet view at && not (isType written) then Names.fromDotNet name else name
            if not (validName.IsMatch own) || isType written <> isType own || Ast.isNominal written <> Ast.isNominal own then
                let kind =
                    if Ast.isNominal written then "'#' and an uppercase letter"
                    elif isType written then "an uppercase letter"
                    else "a lowercase letter and has no others"
                raise (Refused $"'{name}' cannot take the place of '{written}', whose kind of name starts with {kind}.")
            match o.Symbol with
            | Symbol.Module target ->
                // The name of a module is an alias in this file.
                let import = view.Unit.Parsed.File.Imports |> List.find (fun i -> i.Path = target)
                [ if import.Alias.IsNone then
                      for range in Option.toList (rangeOf view import.Pos 0) do yield { Range = range; Text = own + " = " }
                  for o in view.Unit.Names.Value.Occurrences do
                      if o.Symbol = Symbol.Module target && not (o.Text.Contains '/') then
                          for range in Option.toList (rangeOf view o.Pos o.Text.Length) do yield { Range = range; Text = own } ]
            | symbol ->
                [ for place in uses view symbol ->
                      let text =
                          if place.Foreign && Ast.isNominal own then own.Substring 1
                          elif place.Foreign && Char.IsAsciiLetterUpper place.Text[0] then Names.pascal own
                          elif place.Foreign then Names.camel own
                          // A language can write the name of a nominal type without the '#'.
                          elif Ast.isNominal own && not (place.Text.StartsWith '#') then own.Substring 1
                          elif place.Text.StartsWith '_' then "_" + own
                          else
                              match place.Pair with
                              | Some(true, _) -> $"{own} = {place.Text}"
                              | Some(false, label) -> $"{label} = {own}"
                              | None -> own
                      { Range = place.Range; Text = text } ]
    let edits = List.collect change views |> List.distinct
    let texts =
        [ for file, edits in edits |> List.groupBy (fun e -> e.Range.Path) -> file, apply (workspace.Text file) edits ]
    // The sessions answer for the changed program then, so what the old one was is found out before.
    let before = [ for view in views -> view.Program.Errors.Length, meanings view ]
    let after = workspace.With(texts, fun () -> [ for view in programs () -> view.Program.Errors, meanings view ])
    for (errors, meant), (errors', meant') in List.zip before after do
        if errors'.Length > errors then
            // What is wrong with a name [3.10] is the cause of other errors, and a branch [4.7] that nothing reaches follows
            // from a type that does not fit.
            let cause = errors' |> List.sortBy (fun fault -> fault.Rule <> "3.10", fault.Rule = "4.7") |> List.head
            raise (Refused $"With the name '{name}', the program would have an error: {Modules.display cause.Message}")
        if meant <> meant' then
            raise (Refused $"Another name would mean something else, because '{name}' is defined already.")
    edits

/// The changes of imports that keep a program as it is when a file or a directory gets another path.
let moved (workspace: Workspace) (from: string) (upTo: string) : Edit list =
    let files =
        if Directory.Exists from then List.ofArray (Directory.GetFiles(from, "*.i", SearchOption.AllDirectories)) else [ from ]
    match files with
    | [] -> []
    | first :: _ ->
        [ for view in workspace.Views first do
              /// The new path of each module that moves inside the source directory of its package.
              let modules =
                  dict
                      [ for source in view.Sources do
                            if source.Module <> "" && List.contains source.Path files then
                                let package = Project.packageOf source.Module
                                let below = source.Module.Substring(package.Length + 1) + ".i"
                                let root = source.Path.Substring(0, source.Path.Length - below.Length)
                                let path = upTo + source.Path.Substring from.Length
                                if path.StartsWith(root, StringComparison.Ordinal) && path.EndsWith(".i", StringComparison.Ordinal) then
                                    let relative = Path.GetRelativePath(root, path).Replace('\\', '/')
                                    yield source.Module, $"{package}/{relative.Substring(0, relative.Length - 2)}" ]
              for unit in view.Program.Units do
                  for import in unit.Parsed.File.Imports do
                      match modules.TryGetValue import.Path with
                      | true, target ->
                          let change (at: Pos) (length: int) (text: string) =
                              [ for range in Option.toList (rangeOf view at length) -> { Range = range; Text = text } ]
                          yield! change import.At import.Path.Length target
                          let alias = Array.last (target.Split '/')
                          if import.Alias.IsNone && alias <> aliasOf import then
                              for o in unit.Names.Value.Occurrences do
                                  if o.Symbol = Symbol.Module import.Path && not (o.Text.Contains '/') then
                                      yield! change o.Pos o.Text.Length alias
                      | _ -> () ]
        |> List.distinct

// ---- symbols, colors, and hints ----

type Outline =
    { Name: string
      Kind: Kind
      Detail: string
      Whole: Range
      Selection: Range
      Children: Outline list }

/// The definitions of a file. Those of a type have its labels below them.
let outline (view: View) : Outline list =
    let unit = view.Unit
    let path = unit.Module.Module
    let names = unit.Names.Value
    let entry (whole: Range) (o: Occurrence) (children: Outline list) =
        let t = typeOf view o.Symbol
        rangeOf view o.Pos o.Text.Length
        |> Option.map (fun selection ->
            { Name = o.Text
              Kind = kindOf view o.Text o.Symbol t
              Detail = (if isType o.Text then "" else t |> Option.map (show view) |> Option.defaultValue "")
              Whole = whole
              Selection = selection
              Children = children })
        |> Option.toList
    [ for number, (statement, survey) in List.indexed names.Statements do
          match extent unit number with
          | None -> ()
          | Some(first, last) ->
              let whole =
                  { Path = unit.Parsed.Source.Path
                    From = { Line = first.Line; Column = first.Column }
                    To = { Line = last.Line; Column = last.Column } }
              for at, name in Index.defined statement do
                  let symbol = Global(path, name)
                  let children =
                      [ if statement.IsTypeDef then
                            for o in survey.Occurrences do
                                if o.Defines && (match o.Symbol with Symbol.Label(owner, _) -> owner = symbol | _ -> false) then
                                    match rangeOf view o.Pos o.Text.Length with
                                    | Some place -> yield! entry place o []
                                    | None -> () ]
                  yield! entry whole { Pos = at; Text = name; Symbol = symbol; Defines = true; Takes = None } children
      for o in names.Regions do
          if o.Defines then
              match rangeOf view o.Pos o.Text.Length with
              // The rest of the program knows it by its i name.
              | Some place -> for found in entry place o [] -> { found with Name = Names.fromDotNet o.Text }
              | None -> () ]
    |> List.sortBy (fun entry -> entry.Selection.From)

/// The definitions of the projects of the workspace whose names contain the letters of a text in their order.
let search (workspace: Workspace) (text: string) : (string * Kind * string * Range) list =
    let matches (name: string) =
        let mutable at = 0
        for c in name do
            if at < text.Length && Char.ToLowerInvariant c = Char.ToLowerInvariant text[at] then at <- at + 1
        at = text.Length
    [ for source in workspace.Own do
          let body, _ = Regions.split source.Path source.Text
          let file, _ = Parser.parseParts (Faults()) 0 body
          for statement in file.Statements do
              let kind =
                  match statement with
                  | TypeDef _ -> Type
                  | Let(_, _, Expr(_, Fn _)) -> Function
                  | _ -> Value
              for at, name in Index.defined statement do
                  if matches name then
                      let from = { Line = at.Line; Column = at.Column }
                      yield name, kind, source.Module, { Path = source.Path; From = from; To = { from with Column = at.Column + name.Length } } ]
    |> List.distinct

/// The names of the i code of a file, in their order, each with what it denotes and whether it is defined there.
let colors (view: View) : (Place * int * Kind * bool) list =
    let names = view.Unit.Names.Value
    [ for o in names.Occurrences do
          let at = { Line = o.Pos.Line; Column = o.Pos.Column }
          // An editor has the grammars of the languages of .NET.
          if not (isDotNet view at) then yield at, o.Text.Length, kindOf view o.Text o.Symbol (typeAt view o), o.Defines ]
    |> List.distinctBy (fun (at, _, _, _) -> at)
    |> List.sortBy (fun (at, _, _, _) -> at)

/// The types of the names between two lines that are bound without one.
let hints (view: View) (first: int) (last: int) : (Place * string) list =
    [ for _, survey in view.Unit.Names.Value.Statements do
          for binding in survey.Bindings do
              if binding.Pos.Line >= first && binding.Pos.Line <= last && not (binding.Name.StartsWith '_') then
                  match token view.Unit binding.Pos 1, noted view.Unit binding.Pos with
                  | Some(_, { Text = ":" }), _ -> ()
                  | _, Some t -> yield { Line = binding.Pos.Line; Column = binding.Pos.Column + binding.Name.Length }, show view t
                  | _ -> () ]
    |> List.sort

/// What a file can run, its entry point or its tests: the place of each, a title, and the arguments of 'i'.
let runs (view: View) : (Range * string * string list) list =
    let unit = view.Unit
    let path = unit.Module.Module
    let place (name: string) =
        definitionOf view (Global(path, name)) |> Option.bind (fun (_, o) -> rangeOf view o.Pos o.Text.Length)
    if Project.isTest path then
        [ for export in unit.Parsed.File.Exports do
              match place export.Name with
              | Some range -> yield range, "Run test", [ "test"; view.Root; "--filter"; $"{path}/{export.Name}" ]
              | None -> () ]
    elif path = "" || path.EndsWith("/main", StringComparison.Ordinal) then
        [ for range in Option.toList (place "main") -> range, "Run", [ "run"; view.Root ] ]
    else []
