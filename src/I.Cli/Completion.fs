// SPDX-License-Identifier: GPL-3.0-or-later

/// What can be written at a place, and the changes that an editor offers for an error. While somebody types, the program
/// is rarely complete. So a name is put at the cursor, and the module is analyzed with it, apart from the program.
module I.Cli.Completion

open System
open System.Collections.Generic
open I.Compiler
open I.Compiler.Index
open I.Cli.Workspace
open I.Cli.Editor

type Suggestion =
    { Name: string
      Kind: Kind
      /// The module that the name comes from.
      Module: string
      /// The type and the comment, which are looked up for the one that somebody looks at.
      Detail: Lazy<string>
      Docs: Lazy<string>
      /// What is written in place of the name at the cursor.
      Insert: string
      /// Changes elsewhere, which import the name.
      Edits: Edit list
      /// The names that are nearer to the cursor come first.
      Rank: int }

// ---- imports ----

/// The one change that makes a text another one, in whole lines.
let private difference (path: string) (before: string) (after: string) : Edit list =
    if before = after then []
    else
        let old, changed = before.Split '\n', after.Split '\n'
        let limit = min old.Length changed.Length
        let mutable first = 0
        while first < limit && old[first] = changed[first] do first <- first + 1
        let mutable last = 0
        while last < limit - first && old[old.Length - 1 - last] = changed[changed.Length - 1 - last] do last <- last + 1
        let replaced = changed[first .. changed.Length - 1 - last]
        let from, upTo = { Line = first + 1; Column = 1 }, { Line = old.Length - last + 1; Column = 1 }
        if last = 0 then
            // The last line has no line break after it.
            let final = { Line = old.Length; Column = old[old.Length - 1].Length + 1 }
            [ { Range = { Path = path; From = from; To = final }; Text = String.Join("\n", replaced) } ]
        else
            let text = String.Join("", [ for line in replaced -> line + "\n" ])
            [ { Range = { Path = path; From = from; To = upTo }; Text = text } ]

/// The end of the group of imports of a module, if it has one.
let private endOfImports (unit: Compiler.Unit) : Place option =
    let layout = unit.Layout.Value
    if unit.Parsed.File.Imports.IsEmpty || layout.Tokens.Length = 0 then None
    else
        let at, _ = layout.Tokens[layout.Closing 0]
        Some { Line = at.Line; Column = at.Column + 1 }

/// Changes the group of imports, and lays it out as 'i fmt' does.
let private changeImports (view: View) (edits: Edit list) : Edit list =
    let source = view.Unit.Parsed.Source
    match endOfImports view.Unit with
    | None -> edits
    | Some stop ->
        let lines = source.Text.Split '\n'
        let before = String.Join("\n", [ yield! lines[.. stop.Line - 2]; lines[stop.Line - 1].Substring(0, stop.Column - 1) ])
        let after = apply before edits
        let laidOut =
            try (Formatter.format 0 source.Path (after + "\n")).TrimEnd '\n'
            with CompileError _ -> after
        difference source.Path before laidOut

/// Imports a module, or one of its names.
let private import (view: View) (path: string) (name: string option) : Edit list =
    let unit = view.Unit
    let source = unit.Parsed.Source
    let insert (line: int) (column: int) (text: string) : Edit =
        let at = { Line = line; Column = column }
        { Range = { Path = source.Path; From = at; To = at }; Text = text }
    let item = match name with Some name -> $"({name}) = {path}" | None -> path
    match unit.Parsed.File.Imports |> List.tryFind (fun i -> i.Path = path), name with
    | Some _, None -> []
    | Some { Names = (at, _) :: _ }, Some name -> changeImports view [ insert at.Line at.Column $"{name}, " ]
    | Some import, Some name -> changeImports view [ insert import.At.Line import.At.Column $"({name}) = " ]
    | None, _ ->
        let layout = unit.Layout.Value
        if not unit.Parsed.File.Imports.IsEmpty then
            let at, _ = layout.Tokens[0]
            changeImports view [ insert at.Line (at.Column + 1) $"{item}, " ]
        else
            // Above the first definition or the exports, and above the comment of these.
            let lines = linesOf unit
            let first = if layout.Tokens.Length = 0 then lines.Length else (fst layout.Tokens[0]).Line
            let rec above (line: int) = if line > 1 && isComment lines[line - 2] then above (line - 1) else line
            [ insert (above first) 1 $"(\n\t{item},\n)\n\n" ]

/// The modules that a file can import.
let private importable (view: View) : Compiler.Parsed list =
    let own = view.Unit.Parsed.Source
    let packages = set ("std" :: own.Packages)
    [ for source in Compiler.withStandard view.Sources do
          let package = Project.packageOf source.Module
          // The modules below 'internal' are what a package is made of.
          let hidden = package <> Project.packageOf own.Module && Array.contains "internal" (source.Module.Split '/')
          if source.Module <> own.Module && packages.Contains package && not (Project.isTest source.Module) && not hidden then
              yield view.Session.Parse source ]

let private isImported (view: View) (path: string) = view.Unit.Parsed.File.Imports |> List.exists (fun i -> i.Path = path)

let private aliasOfPath (path: string) = Array.last (path.Split '/')

// ---- the place of the cursor ----

/// A module with a name at the cursor.
type private Attempt =
    { View: View
      At: Pos
      /// The bindings of functions and blocks that are visible.
      Scope: Scope
      /// The name stands where a type is expected.
      WantsType: bool }

/// The columns of a word, from 0: where it starts, and where it ends.
let private wordAt (line: string) (column: int) (isPart: char -> bool) : int * int =
    let column = min column line.Length
    let mutable first = column
    while first > 0 && isPart line[first - 1] do first <- first - 1
    let mutable last = column
    while last < line.Length && isPart line[last] do last <- last + 1
    first, last

let private isWord (c: char) = Char.IsAsciiLetterOrDigit c || c = '_'

/// Puts a name in place of the word at the cursor. What follows it may not parse yet, so another attempt leaves out the
/// rest of the definition and closes its brackets. In a region, the language reads its text with the name, and what it parses as
/// i code tells what the name is.
let private attempt (view: View) (at: Place) : Attempt option =
    let inRegion = (regionAt view at).IsSome
    let source = view.Unit.Parsed.Source
    let lines = linesOf view.Unit
    let line = lines[at.Line - 1]
    let first, last = wordAt line (at.Column - 1) (fun c -> isWord c || c = '#')
    let word = line.Substring(first, last - first)
    let place = { File = view.Unit.Parsed.Number; Line = at.Line; Column = first + 1 }
    let startsDefinition (line: string) = line <> "" && not (Char.IsWhiteSpace line[0]) && not (Seq.contains line[0] ")]}&|/")
    let whole (name: string) =
        [| yield! lines[.. at.Line - 2]
           yield line.Substring(0, first) + name + line.Substring last
           yield! lines[at.Line ..] |]
    let cut (name: string) =
        let from = seq { at.Line .. -1 .. 1 } |> Seq.tryFind (fun n -> startsDefinition lines[n - 1]) |> Option.defaultValue 1
        let next = seq { at.Line + 1 .. lines.Length } |> Seq.tryFind (fun n -> startsDefinition lines[n - 1])
        let kept = [| yield! lines[from - 1 .. at.Line - 2]; yield line.Substring(0, first) + name |]
        let opened = Stack<string>()
        for text in kept do
            for token in Tokens.ofLine text do
                if token.Kind <> Tokens.Comment then
                    if Tokens.opens token then opened.Push token.Text
                    elif Tokens.closes token && opened.Count > 0 then opened.Pop() |> ignore
        let closing = String.Join("", [ for bracket in opened -> match bracket with "(" -> ")" | "[" -> "]" | _ -> "}" ])
        [| yield! lines[.. from - 2]
           yield! kept[.. kept.Length - 2]
           yield kept[kept.Length - 1] + closing
           match next with
           | Some next ->
               for _ in at.Line + 1 .. next - 1 do yield ""
               yield! lines[next - 1 ..]
           | None -> () |]
    let names =
        if word.StartsWith '#' then [ "#Completion", "#Completion"; "#Completion", "#Completion()" ]
        elif isType word then [ "Completion", "Completion" ]
        else [ "completion_here", "completion_here"; "Completion", "Completion" ]
    seq {
        for name, _ as written in names do yield name, whole (snd written)
        if not inRegion then
            for name, _ as written in names do yield name, cut (snd written)
    }
    |> Seq.tryPick (fun (name, text) ->
        let unit = view.Session.Try(view.Sources, { source with Text = String.Join("\n", text) })
        let mutable scope = Map.empty
        let names = unit.Survey(fun at visible -> if at = place then scope <- visible)
        let written =
            names.Occurrences |> Seq.exists (fun o -> o.Pos = place && o.Text = name && not o.Defines)
            && (unit.Layout.Value.IndexOf place).IsSome
        if not written then None
        else
            let others = view.Program.Units |> List.filter (fun u -> u.Module.Module <> unit.Module.Module)
            let changed = { view with Unit = unit; Program = { view.Program with Units = others @ [ unit ] } }
            Some { View = changed; At = place; Scope = scope; WantsType = (name = "Completion") })

/// The call whose arguments surround a token.
type private Call =
    { /// The place of the name of what is called.
      Name: Pos
      /// The label of each argument up to the cursor.
      Arguments: string option list }

let private callAround (unit: Compiler.Unit) (at: Pos) : Call option =
    let tokens = unit.Layout.Value.Tokens
    let text (i: int) = if i >= 0 && i < tokens.Length then (snd tokens[i]).Text else ""
    /// The index of the bracket that opens the one that closes at an index.
    let opening (closer: int) =
        let mutable depth = 1
        let mutable i = closer - 1
        while i >= 0 && depth > 0 do
            if Tokens.closes (snd tokens[i]) then depth <- depth + 1
            elif Tokens.opens (snd tokens[i]) then depth <- depth - 1
            i <- i - 1
        i + 1
    let labelAt (i: int) = if Tokens.isName (text i) && text (i + 1) = "=" then Some(text i) else None
    /// Goes back to the bracket that is open here, past the arguments.
    let rec back (i: int) (labels: string option list) =
        if i < 0 then None
        elif Tokens.closes (snd tokens[i]) then back (opening i - 1) labels
        elif text i = "," then back (i - 1) (labelAt (i + 1) :: labels)
        elif Tokens.opens (snd tokens[i]) then Some(i, labelAt (i + 1) :: labels)
        else back (i - 1) labels
    match unit.Layout.Value.IndexOf at |> Option.bind (fun i -> back (i - 1) []) with
    | Some(opener, labels) when text opener = "(" && opener > 0 ->
        let callee = if text (opener - 1) = "]" then opening (opener - 1) - 1 else opener - 1
        if callee >= 0 && Tokens.isName (text callee) && (fst tokens[callee]).Line = (fst tokens[opener]).Line then
            let start = if text (callee - 1) = "." then callee - 2 else callee
            // 'a |> f(b)' is 'f(a, b)' [3.9].
            let piped = text (start - 1) = "|>"
            Some { Name = fst tokens[callee]; Arguments = (if piped then None :: labels else labels) }
        else None
    | _ -> None

/// The branches of the function that a call names.
let private branchesOf (view: View) (call: Call) : Signature list =
    view.Unit.Names.Value.Occurrences
    |> Seq.tryFind (fun o -> o.Pos = call.Name)
    |> Option.bind (typeAt view)
    |> Option.map (fun t -> [ for m in view.Program.Algebra.Members t do match m with FunctionType(_, arrows) -> yield! arrows | _ -> () ])
    |> Option.defaultValue []

// ---- completion ----

let private suggestion (view: View) (rank: int) (from: string) (name: string) (symbol: Symbol) (t: Ty option) : Suggestion =
    { Name = name
      Kind = kindOf view name symbol t
      Module = from
      Detail = lazy (match t with Some t when not (isType name) || Ast.isNominal name -> show view t | _ -> "")
      Docs = lazy docsOf view symbol
      Insert = name
      Edits = []
      Rank = rank }

/// A name of which only the kind is known.
let private plain (rank: int) (from: string) (name: string) (kind: Kind) : Suggestion =
    { Name = name; Kind = kind; Module = from; Detail = lazy ""; Docs = lazy ""; Insert = name; Edits = []; Rank = rank }

let private kindOfName (name: string) = if isType name then Type else Function

/// The name that a module exports, with what it stands for.
let private exportsOf (view: View) (unit: Compiler.Unit) : Suggestion list =
    let surface = unit.Linked.Surface
    [ for name in surface.Names do
          match surface.Values.TryFind name |> Option.orElse (surface.Types.TryFind name) with
          | Some found ->
              let symbol = Modules.symbol found
              yield suggestion view 0 surface.Path name symbol (typeOf view symbol)
          | None -> () ]

/// The labels of the values that a type holds.
let private labelsIn (view: View) (owner: Symbol option) (t: Ty) : Suggestion list =
    let algebra = view.Program.Algebra
    let labels =
        [ for m in algebra.Kinds t do
              match m with
              // A type that keeps its keys to its module [3.14].
              | Con(Some d, _, _) when d.Hidden >= 0 && d.Hidden <> view.Unit.Parsed.Number -> ()
              | Con(_, keys, _)
              | Open(keys, _, _, _, _) -> yield! labelsOf keys @ List.map fst (optionalOf m)
              | _ -> () ]
    [ for label in List.distinct labels do
          let symbol = match owner with Some owner -> Symbol.Label(owner, label) | None -> Unknown label
          yield suggestion view 0 "" label symbol (partOf view label t) ]

/// What follows 'name.'.
let private members (attempt: Attempt) (dot: Pos) : Suggestion list =
    let view = attempt.View
    let before = token view.Unit dot -1 |> Option.bind (fun (at, _) -> view.Unit.Names.Value.Occurrences |> Seq.tryFind (fun o -> o.Pos = at))
    // A name that follows another '.' is a label, even if there is a module with this name.
    let isLabel = (match token view.Unit dot -2 with Some(_, { Text = "." }) -> true | _ -> false)
    match before with
    | Some { Symbol = Symbol.Module path } -> unitAt view path |> Option.map (exportsOf view) |> Option.defaultValue []
    // The name of a module that is not imported yet.
    | Some { Symbol = Unknown alias } when not isLabel ->
        [ for other in importable view do
              let path = other.Source.Module
              if aliasOfPath path = alias then
                  let program = view.Session.Analyze(Compiler.withStandard view.Sources, only = path, waiting = patience)
                  let theirs = { view with Program = { view.Program with Units = program.Units } }
                  for found in exportsOf theirs (List.last program.Units) do yield { found with Edits = import view path None } ]
    | _ ->
        match noted view.Unit dot with
        | Some t ->
            let owner =
                match view.Program.Algebra.Members t |> List.map (function Con(Some d, _, _) -> Some d.Name | _ -> None) |> List.distinct with
                | [ Some name ] -> Some(Modules.symbol name)
                | _ -> None
            labelsIn view owner t
        | None -> []

/// The labels of a call that it does not have yet.
let private labelsOfCall (attempt: Attempt) : Suggestion list =
    let view = attempt.View
    match token view.Unit attempt.At -1, callAround view.Unit attempt.At with
    | Some(_, { Text = "(" | "," }), Some call ->
        let given = List.choose id call.Arguments
        let positions = (List.filter Option.isNone call.Arguments).Length - 1
        [ for branch in branchesOf view call do
              for key, text in view.Program.Algebra.ShowParameters branch do
                  let named = branch.Parameters |> List.tryFind (fun p -> p.Key = key) |> Option.bind _.Name
                  match key, named with
                  // '.. = T' has no label of its own.
                  | KLab label, _ when label <> "" -> yield label, text
                  | KPos position, Some name when position >= positions -> yield name, text
                  | _ -> () ]
        |> List.distinctBy fst
        |> List.filter (fun (label, _) -> not (List.contains label given))
        |> List.map (fun (label, text) ->
            { plain 0 "" label Label with Detail = lazy Modules.display text; Insert = label + " = " })
    | _ -> []

/// The names that are visible at the cursor.
let private visible (attempt: Attempt) : Suggestion list =
    let view = attempt.View
    let unit = view.Unit
    let linked = unit.Linked
    let own = unit.Module.Module
    [ for pair in attempt.Scope do
          let binding = pair.Value
          if not (pair.Key.StartsWith '_') then
              yield suggestion view 1 "" pair.Key binding.Symbol (bound unit binding.Pos)
      for pair in Seq.append linked.Values linked.Types do
          // The prelude adds names that the module mentions. They follow below, all of them.
          let symbol = Modules.symbol pair.Value
          let isOwn = (match symbol with Global(path, _) -> path = own | _ -> false)
          let isImported = unit.Parsed.File.Imports |> List.exists (fun i -> List.exists (snd >> (=) pair.Key) i.Names)
          if isOwn || isImported then
              let from = match symbol with Global(path, _) when path <> own -> path | _ -> ""
              yield suggestion view (if isOwn then 2 else 3) from pair.Key symbol (typeOf view symbol)
      for import in unit.Parsed.File.Imports ->
          suggestion view 4 import.Path (aliasOf import) (Symbol.Module import.Path) None
      for pair in predefined do
          if isType pair.Key || pair.Key = "panic" then
              yield { suggestion view 5 "" pair.Key (Builtin pair.Key) (unit.Scope.TryName pair.Key) with Docs = lazy pair.Value } ]

/// What every module imports without writing it [3.14].
let private prelude (view: View) : Suggestion list =
    match Compiler.withStandard view.Sources |> List.tryFind (fun s -> s.Module = "std/prelude") with
    | Some source when Project.packageOf view.Unit.Module.Module <> "std" ->
        [ for item in (view.Session.Parse source).File.Imports do
              let known = unitAt view item.Path
              yield
                  match known with
                  | Some _ -> suggestion view 5 item.Path (aliasOf item) (Symbol.Module item.Path) None
                  | None -> plain 5 item.Path (aliasOf item) Module
              for _, name in item.Names do
                  match known |> Option.map (fun unit -> exportsOf view unit |> List.tryFind (fun s -> s.Name = name)) with
                  | Some(Some found) -> yield { found with Rank = 5 }
                  | _ -> yield plain 5 item.Path name (kindOfName name) ]
    | _ -> []

/// Modules, and names of modules, that are not imported yet. They start with what is written already. 'known' has the
/// names that need no import, each with its module.
let private others (view: View) (word: string) (known: Set<string * string>) : Suggestion list =
    let starts (name: string) = name.StartsWith(word, StringComparison.OrdinalIgnoreCase)
    [ for other in importable view do
          let path = other.Source.Module
          if starts (aliasOfPath path) && not (isImported view path) && not (known.Contains((aliasOfPath path, path))) then
              yield { plain 6 path (aliasOfPath path) Module with Edits = import view path None }
          for export in other.File.Exports do
              if starts export.Name && not (known.Contains((export.Name, path))) then
                  yield { plain 6 path export.Name (kindOfName export.Name) with Edits = import view path (Some export.Name) } ]
    |> List.truncate 100

/// The paths and names that an import can have at the cursor, or the names that the module can export.
let private header (view: View) (at: Place) : (Range * Suggestion list) option =
    let unit = view.Unit
    let line = (linesOf unit)[at.Line - 1]
    let layout = unit.Layout.Value
    let tokens = layout.Tokens
    let text (index: int) = if index < tokens.Length then (snd tokens[index]).Text else ""
    /// The indexes of the brackets of a group that starts at an index. One that '=' or '{' follows is a definition [3.14].
    let group (index: int) =
        if text index <> "(" then None
        else
            let closer = layout.Closing index
            if text (closer + 1) = "=" || text (closer + 1) = "{" then None else Some(index, closer)
    let first = group 0
    let second = first |> Option.bind (fun (_, closer) -> group (closer + 1))
    let has (opener: int, closer: int) =
        let from, upTo = fst tokens[opener], fst tokens[closer]
        { Line = from.Line; Column = from.Column } < at && at <= { Line = upTo.Line; Column = upTo.Column }
    let range (start: int) = { Path = unit.Parsed.Source.Path; From = { at with Column = start + 1 }; To = at }
    let imports () =
        // '(a, b) = path': the names are those of the module.
        let after = Text.RegularExpressions.Regex.Match(line.Substring(at.Column - 1), @"^[^()]*\)\s*=\s*([\w/]+)")
        if after.Success then
            let start, _ = wordAt line (at.Column - 1) (fun c -> isWord c || c = '#')
            let path = after.Groups[1].Value
            match Compiler.withStandard view.Sources |> List.tryFind (fun s -> s.Module = path) with
            | Some source ->
                range start, [ for export in (view.Session.Parse source).File.Exports -> plain 0 path export.Name (kindOfName export.Name) ]
            | None -> range start, []
        else
            let start, _ = wordAt line (at.Column - 1) (fun c -> isWord c || c = '/')
            range start,
            [ for other in importable view do
                  if not (isImported view other.Source.Module) then yield plain 0 "" other.Source.Module Module ]
    let exports () =
        let start, _ = wordAt line (at.Column - 1) (fun c -> isWord c || c = '#')
        let exported = set [ for export in unit.Parsed.File.Exports -> export.Name ]
        range start,
        [ for statement in unit.Parsed.File.Statements do
              for _, name in Index.defined statement do
                  if not (exported.Contains name) then yield plain 0 "" name (kindOfName name) ]
    match first, second with
    | Some(opener, closer as group), _ when has group ->
        let isImports = second.IsSome || closer = opener + 1 || Seq.exists (fun i -> text i = "/") (seq { opener .. closer })
        Some(if isImports then imports () else exports ())
    | _, Some group when has group -> Some(exports ())
    | _ -> None

/// Whether a cursor is in a comment or in a string.
let private isProse (line: string) (column: int) : bool =
    Tokens.ofLine line
    |> List.exists (fun token ->
        let last = token.Column + token.Text.Length
        token.Kind = Tokens.Comment && column > token.Column
        || token.Text.StartsWith '"' && column > token.Column && (column < last || token.Text.Length = 1 || not (token.Text.EndsWith '"')))

/// What can be written at a place, the text that it replaces, and whether more is known when the word gets longer.
let complete (view: View) (at: Place) : Range * Suggestion list * bool =
    let line = (linesOf view.Unit)[at.Line - 1]
    let first, _ = wordAt line (at.Column - 1) (fun c -> isWord c || c = '#')
    let range = { Path = view.Unit.Parsed.Source.Path; From = { at with Column = first + 1 }; To = at }
    let region = regionAt view at
    match region with
    | Some(_, Some _) ->
        let found = served view at (fun service region imports references -> service.Complete(region, imports, references, at.Line, at.Column))
        let kind (name: string) =
            match name with
            | "function" -> Function
            | "type" -> Type
            | "keyword" -> Keyword
            | _ -> Label
        range,
        [ for item in Option.defaultValue [] found -> plain 0 "" item.Label (kind item.Kind) ],
        false
    | None when isProse line at.Column -> range, [], false
    | _ ->
        match (if region.IsNone then header view at else None) with
        | Some(range, found) -> range, found, false
        | None ->
            match attempt view at with
            | None -> range, [], false
            | Some attempt ->
                match token attempt.View.Unit attempt.At -1 with
                | Some(dot, { Text = "." }) -> range, members attempt dot, false
                | _ ->
                    let word = line.Substring(first, at.Column - 1 - first)
                    let near = labelsOfCall attempt @ visible attempt @ prelude attempt.View
                    let far = if word.Trim '#' = "" then [] else others attempt.View word (set [ for s in near -> s.Name, s.Module ])
                    let fits (found: Suggestion) =
                        found.Kind = Module || (if attempt.WantsType then isType found.Name else not (isType found.Name) || Ast.isNominal found.Name)
                    range, near @ far |> List.filter fits |> List.distinctBy (fun s -> s.Name, (if s.Edits.IsEmpty then "" else s.Module)), true

// ---- the parameters of a call ----

/// A branch of the function that is called.
type Shape =
    { Text: string
      /// Where each parameter starts and ends in the text.
      Parameters: (int * int) list
      Active: int option }

/// The branches of the function whose arguments are written at a place, and the one that fits these.
let signature (view: View) (at: Place) : (Shape list * int) option =
    match (if isDotNet view at then None else attempt view at) with
    | None -> None
    | Some attempt ->
        match callAround attempt.View.Unit attempt.At with
        | None -> None
        | Some call ->
            let view = attempt.View
            let algebra = view.Program.Algebra
            let name = match token view.Unit call.Name 0 with Some(_, token) -> token.Text | None -> ""
            let current = List.last call.Arguments
            let position = (call.Arguments |> List.filter Option.isNone).Length - 1
            let shown =
                [ for branch in branchesOf view call do
                      let parameters = algebra.ShowParameters branch |> List.map (fun (key, text) -> key, Modules.display text)
                      let text = Text.StringBuilder(name + "(")
                      let places =
                          [ for number, (_, parameter) in List.indexed parameters do
                                if number > 0 then text.Append ", " |> ignore
                                let start = text.Length
                                text.Append parameter |> ignore
                                yield start, text.Length ]
                      let needs = if branch.Needs = noNeed then "" else " <- " + Modules.display (algebra.ShowNeed branch.Needs)
                      text.Append(")").Append(needs).Append(" -> ").Append(show view branch.Output) |> ignore
                      let is (key: Key, shown: string) =
                          match current, key with
                          // What takes the other labels is the last parameter.
                          | Some label, KLab l -> l = label || l = ""
                          | Some label, _ -> shown = ".." || branch.Parameters |> List.exists (fun p -> p.Key = key && p.Name = Some label)
                          | None, KPos p -> p = position || p < position && shown.StartsWith ".."
                          | None, KLab _ -> false
                      yield { Text = string text; Parameters = places; Active = List.tryFindIndex is parameters } ]
            if shown.IsEmpty then None
            else
                let active = shown |> List.tryFindIndex (fun s -> s.Active.IsSome) |> Option.defaultValue 0
                Some(shown, active)

// ---- changes for errors ----

type Fix =
    { Title: string
      Changes: Edit list }

/// Removes imports and names of imports, by the places that the compiler reports.
let private withoutImports (view: View) (places: Set<Pos>) : Edit list =
    let unit = view.Unit
    let layout = unit.Layout.Value
    let path = unit.Parsed.Source.Path
    let imports = unit.Parsed.File.Imports
    /// The tokens from one place to the ',' that follows another, or to the bracket that closes the list.
    let remove (from: Pos) (upTo: Pos) : Edit list =
        match layout.IndexOf from, layout.IndexOf upTo with
        | Some first, Some last ->
            let mutable next = last
            while next < layout.Tokens.Length && (snd layout.Tokens[next]).Text <> "," && (snd layout.Tokens[next]).Text <> ")" do next <- next + 1
            let at, token = layout.Tokens[next]
            let column = if token.Text = "," then at.Column + 1 else at.Column
            let start = fst layout.Tokens[first]
            [ { Range = { Path = path; From = { Line = start.Line; Column = start.Column }; To = { Line = at.Line; Column = column } }; Text = "" } ]
        | _ -> []
    let kept = imports |> List.filter (fun i -> not (places.Contains i.At))
    if kept.IsEmpty && not imports.IsEmpty then
        // The group goes, with the blank line after it.
        match endOfImports unit with
        | Some stop ->
            let lines = linesOf unit
            let mutable next = stop.Line + 1
            while next <= lines.Length && lines[next - 1].Trim() = "" do next <- next + 1
            let start = fst layout.Tokens[0]
            [ { Range = { Path = path; From = { Line = start.Line; Column = 1 }; To = { Line = min next lines.Length; Column = 1 } }; Text = "" } ]
        | None -> []
    else
        changeImports view
            [ for import in imports do
                  if places.Contains import.At then yield! remove import.Pos import.At
                  elif not import.Names.IsEmpty && import.Names |> List.forall (fst >> places.Contains) then
                      // Only the module is used: '(a) = path' becomes 'path'.
                      let from = match layout.Near(fst import.Names.Head, -1) with Some at -> at | None -> import.At
                      yield
                          { Range =
                              { Path = path
                                From = { Line = from.Line; Column = from.Column }
                                To = { Line = import.At.Line; Column = import.At.Column } }
                            Text = "" }
                  else
                      for at, _ in import.Names do
                          if places.Contains at then yield! remove at at ]

/// The imports, and the names in imports, that a file does not use.
let private idleImports (view: View) : Occurrence list =
    let unit = view.Unit
    let unused = set [ for fault in view.Program.Unused do yield! Option.toList fault.Pos ]
    unit.Names.Value.Header |> List.filter (fun o -> unused.Contains o.Pos)

/// The changes that make an error between two places go away.
let fixes (view: View) (first: Place) (last: Place) : Fix list =
    let unit = view.Unit
    let isIn (at: Pos) (length: int) =
        { Line = at.Line; Column = at.Column + length } >= first && { Line = at.Line; Column = at.Column } <= last
    let unused = set [ for fault in view.Program.Unused do yield! Option.toList fault.Pos ]
    [ // A name that another module exports, or the name of such a module.
      for o in unit.Names.Value.Occurrences do
          match o.Symbol, token unit o.Pos -1 with
          | Unknown _, Some(_, { Text = "." }) -> ()
          | Unknown name, _ when isIn o.Pos o.Text.Length ->
              let isModule = (match token unit o.Pos 1 with Some(_, { Text = "." }) -> true | _ -> false)
              for other in importable view do
                  let path = other.Source.Module
                  if isModule then
                      if aliasOfPath path = name && not (isImported view path) then
                          yield { Title = $"Import '{path}'"; Changes = import view path None }
                  elif other.File.Exports |> List.exists (fun export -> export.Name = name) then
                      yield { Title = $"Import '{name}' from '{path}'"; Changes = import view path (Some name) }
          | _ -> ()
      for o in idleImports view do
          if isIn o.Pos o.Text.Length then
              yield { Title = "Remove the unused import"; Changes = withoutImports view (set [ o.Pos ]) }
      for _, survey in unit.Names.Value.Statements do
          for binding in survey.Bindings do
              if unused.Contains binding.Pos && isIn binding.Pos binding.Name.Length then
                  match rangeOf view binding.Pos binding.Name.Length with
                  | Some range ->
                      let name = if binding.Service then "_" else "_" + binding.Name
                      yield { Title = $"Write '{name}', which says that it is not used"; Changes = [ { Range = range; Text = name } ] }
                  | None -> () ]
    |> List.distinct

/// The change that gives a file its one layout. A file that does not parse stays as it is.
let laidOut (path: string) (text: string) : Edit list =
    try difference path text (Formatter.format 0 path text)
    with CompileError _ -> []

/// Removes every import that the file does not use.
let organize (view: View) : Edit list =
    match idleImports view with
    | [] -> []
    | idle -> withoutImports view (set [ for o in idle -> o.Pos ])
