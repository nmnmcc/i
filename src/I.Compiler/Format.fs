// SPDX-License-Identifier: GPL-3.0-or-later

/// The one layout of i source text, which 'i fmt' writes. As in Go, there is nothing to configure: tabs indent, and
/// spaces align.
///
/// The author chooses where a long line breaks, and so whether a set, a block, a pipeline, or a chain of branches
/// stands on one line. The formatter decides everything else: first which tokens start a line, then where each line
/// stands. It works on tokens, not on the syntax tree, which has no comments and no longer shows how an operator was
/// written. Foreign regions are kept as they are.
module I.Compiler.Formatter

open System
open System.Collections.Generic
open System.Text

type private Kind =
    /// A name, a number, or a string.
    | Word
    | Symbol
    | Comment

type private Token = { Kind: Kind; Text: string }

/// The tokens of one line. A token cannot cross a line.
let private tokens (line: string) : Token list =
    let result = List<Token>()
    let mutable i = 0
    let take (kind: Kind) (length: int) =
        result.Add { Kind = kind; Text = line.Substring(i, length) }
        i <- i + length
    let run (start: int) (holds: char -> bool) =
        let mutable j = start
        while j < line.Length && holds line[j] do j <- j + 1
        j
    let isWord (c: char) = Char.IsAsciiLetterOrDigit c || c = '_'
    let digit (c: char) = Char.IsAsciiDigit c
    while i < line.Length do
        let c = line[i]
        if c = ' ' || c = '\t' then i <- i + 1
        elif c = '/' && i + 1 < line.Length && line[i + 1] = '/' then take Comment (line.Length - i)
        elif c = '"' then
            let mutable j = i + 1
            while line[j] <> '"' do j <- j + (if line[j] = '\\' then 2 else 1)
            take Word (j + 1 - i)
        elif digit c then
            let mutable j = run i digit
            // The digits after '.' are a key, so they are never the start of a float [3.2].
            let afterDot = result.Count > 0 && result[result.Count - 1].Text = "."
            if not afterDot && j + 1 < line.Length && line[j] = '.' && digit line[j + 1] then
                j <- run (j + 1) digit
                if j < line.Length && line[j] = 'e' then
                    let exponent = if j + 1 < line.Length && line[j + 1] = '-' then j + 2 else j + 1
                    j <- run exponent digit
            take Word (j - i)
        elif isWord c || c = '#' then take Word (run (i + 1) isWord - i)
        else
            let symbol =
                Parser.symbols
                |> Array.find (fun s -> String.CompareOrdinal(line, i, s, 0, s.Length) = 0)
            take Symbol symbol.Length
    List.ofSeq result

let private opens (t: Token) = t.Text = "(" || t.Text = "[" || t.Text = "{"
let private closes (t: Token) = t.Text = ")" || t.Text = "]" || t.Text = "}"

/// Whether a token can be the last one of an expression or a type.
let private endsValue (t: Token) = t.Kind = Word || closes t

/// Whether a line break between two tokens ends a statement, where statements can end [3.4].
let private separates (previous: Token) (next: Token) =
    endsValue previous && not (Parser.continuations.Contains next.Text)

/// The index of the bracket that matches each bracket, and -1 for the other tokens.
let private partners (tokens: Token[]) : int[] =
    let result = Array.create tokens.Length -1
    let stack = Stack<int>()
    for i in 0 .. tokens.Length - 1 do
        if opens tokens[i] then
            stack.Push i
        elif closes tokens[i] then
            let opener = stack.Pop()
            result[opener] <- i
            result[i] <- opener
    result

type private Line =
    { /// The code, without the comment that ends the line.
      Code: Token list
      Comment: Token option
      /// The line of a foreign region or a divider, as it is written.
      Verbatim: string option
      mutable Indent: int
      /// The spaces after the tabs that align a line.
      mutable Pad: int
      /// The text of the code with its spaces, without indentation.
      mutable Text: string
      /// The innermost bracket at the start of the line, and whether the line ends at the depth where it starts.
      mutable Inside: string
      mutable Complete: bool
      /// For a line that starts with closing brackets, the line that opened the innermost one.
      mutable Closes: int option
      /// For a line that starts with '&', the '(' of the first branch: its line and its token.
      mutable Align: (int * int) option }

    member x.Blank = x.Code.IsEmpty && x.Comment.IsNone && x.Verbatim.IsNone

let private lineOf (code: Token list) (comment: Token option) (verbatim: string option) : Line =
    { Code = code
      Comment = comment
      Verbatim = verbatim
      Indent = 0
      Pad = 0
      Text = ""
      Inside = ""
      Complete = false
      Closes = None
      Align = None }

let private read (source: string) : Line[] =
    let lines = source.Split '\n'
    // A final line break does not start another line.
    let lines = if lines.Length > 0 && lines[lines.Length - 1] = "" then lines[.. lines.Length - 2] else lines
    let mutable foreign = false
    [| for raw in lines do
           let raw = raw.TrimEnd '\r'
           let divider = Regions.divider raw
           let verbatim =
               match divider with
               | Some language ->
                   foreign <- language <> "i"
                   Some(raw.TrimEnd())
               | None -> if foreign then Some raw else None
           let all = if verbatim.IsSome then [] else tokens raw
           let comment = all |> List.tryLast |> Option.filter (fun t -> t.Kind = Comment)
           yield
               lineOf
                   (if comment.IsSome then List.truncate (all.Length - 1) all else all)
                   (comment |> Option.map (fun c -> { c with Text = c.Text.TrimEnd() }))
                   verbatim |]

// ---- which tokens start a line ----

/// A token with its place: whether it starts a line, and the comments around it.
type private Node =
    { Token: Token
      mutable Break: bool
      /// A blank line stands between the comments above and the token.
      mutable Blank: bool
      /// The comments on the lines above, each with whether a blank line precedes it.
      mutable Above: (bool * Token) list
      /// The comment that ends the line.
      mutable After: Token option }

/// The tokens of lines of i code, the comments after the last token, and whether a blank line ends them.
let private nodes (lines: Line seq) : List<Node> * (bool * Token) list * bool =
    let result = List<Node>()
    let above = List<bool * Token>()
    let mutable blank = false
    for line in lines do
        match line.Code, line.Comment with
        | [], Some comment ->
            above.Add((blank, comment))
            blank <- false
        | [], None -> blank <- true
        | code, comment ->
            for i, t in List.indexed code do
                result.Add
                    { Token = t
                      Break = (i = 0)
                      Blank = (i = 0 && blank)
                      Above = (if i = 0 then List.ofSeq above else [])
                      After = (if i = code.Length - 1 then comment else None) }
            above.Clear()
            blank <- false
    result, List.ofSeq above, blank

let private linesOf (nodes: List<Node>, tail: (bool * Token) list, blankEnd: bool) : Line list =
    let result = List<Line>()
    let code = List<Token>()
    let mutable comment = None
    let flush () =
        if code.Count > 0 then
            result.Add(lineOf (List.ofSeq code) comment None)
            code.Clear()
            comment <- None
    let comments (above: (bool * Token) list) =
        for blank, c in above do
            if blank then result.Add(lineOf [] None None)
            result.Add(lineOf [] (Some c) None)
    for node in nodes do
        if node.Break || not node.Above.IsEmpty || comment.IsSome then
            flush ()
            comments node.Above
            if node.Blank then result.Add(lineOf [] None None)
        code.Add node.Token
        comment <- node.After
    flush ()
    comments tail
    if blankEnd then result.Add(lineOf [] None None)
    List.ofSeq result

let private tokensOf (nodes: List<Node>) = [| for n in nodes -> n.Token |]

/// The tokens directly in a group: those between its brackets that are in no inner group, and the brackets of the
/// inner groups.
let private direct (partner: int[]) (opener: int) (closer: int) : int list =
    let result = List<int>()
    let mutable i = opener + 1
    while i < closer do
        result.Add i
        if partner[i] > i then
            result.Add partner[i]
            i <- partner[i] + 1
        else
            i <- i + 1
    List.ofSeq result

/// Puts a blank line before a token and the comments above it, unless one is there.
let private separate (node: Node) =
    if not (node.Blank || List.exists fst node.Above) then
        match node.Above with
        | (_, comment) :: rest -> node.Above <- (true, comment) :: rest
        | [] -> node.Blank <- true
    node.Break <- true

/// Writes each statement on its own line. A ';' is kept only where a line break would not end the statement [3.4].
let private statementsOnLines (nodes: List<Node>) =
    let brackets = Stack<string>()
    let mutable i = 0
    while i < nodes.Count do
        let node = nodes[i]
        let t = node.Token
        if opens t then brackets.Push t.Text
        elif closes t then brackets.Pop() |> ignore
        if t.Text = ";" && (brackets.Count = 0 || brackets.Peek() = "{") then
            let previous = if i > 0 then Some nodes[i - 1] else None
            let next = if i + 1 < nodes.Count then Some nodes[i + 1] else None
            let between =
                match previous, next with
                | Some p, Some n ->
                    p.Token.Text <> "{" && p.Token.Text <> ";" && n.Token.Text <> "}" && n.Token.Text <> ";"
                | _ -> false
            next |> Option.iter (fun n -> if between || node.Break || node.After.IsSome then n.Break <- true)
            if between && not (separates previous.Value.Token next.Value.Token) then
                i <- i + 1
            else
                // The comments of the ';' stay where they are.
                match node.After, previous, next with
                | Some comment, Some p, _ when p.After.IsNone -> p.After <- Some comment
                | Some comment, _, Some n -> n.Above <- (false, comment) :: n.Above
                | _ -> ()
                next |> Option.iter (fun n -> n.Above <- node.Above @ n.Above)
                nodes.RemoveAt i
        else
            i <- i + 1

let private comma () : Node =
    { Token = { Kind = Symbol; Text = "," }
      Break = false
      Blank = false
      Above = []
      After = None }

/// An item of an imports or exports group, and the ',' that ends it.
type private Item = { Body: Node list; Comma: Node }

let private itemsOf (inner: Node list) : Item list =
    let result = List<Item>()
    let body = List<Node>()
    let mutable depth = 0
    let add (ending: Node) =
        result.Add { Body = List.ofSeq body; Comma = ending }
        body.Clear()
    for node in inner do
        if opens node.Token then depth <- depth + 1
        elif closes node.Token then depth <- depth - 1
        if depth = 0 && node.Token.Text = "," then add node
        else body.Add node
    if body.Count > 0 then
        let ending = comma ()
        let last = body[body.Count - 1]
        ending.After <- last.After
        last.After <- None
        add ending
    List.ofSeq result

/// The path of the module that an import names: the names and '/' at its end.
let private modulePath (item: Item) : string =
    item.Body
    |> List.map (fun n -> n.Token)
    |> List.rev
    |> List.takeWhile (fun t -> t.Kind = Word || t.Text = "/")
    |> List.rev
    |> List.map (fun t -> t.Text)
    |> String.concat ""

/// Sorts the names that an import lists in '( )'. Where a line starts is a matter of the place, not of the name.
let private sortNames (item: Item) : Item =
    let body = Array.ofList item.Body
    match body |> Array.tryFindIndex (fun n -> n.Token.Text = ")") with
    | None -> item
    | Some closer ->
        let opener = body |> Array.findIndex (fun n -> n.Token.Text = "(")
        let places = [ for i in opener + 1 .. closer - 1 do if body[i].Token.Kind = Word then yield i ]
        let sorted =
            places
            |> List.map (fun i -> body[i])
            |> List.sortWith (fun a b -> String.CompareOrdinal(a.Token.Text, b.Token.Text))
        let flags = places |> List.map (fun i -> body[i].Break, body[i].Blank)
        for place, node, (starts, blank) in List.zip3 places sorted flags do
            node.Break <- starts
            node.Blank <- blank
            body[place] <- node
        { item with Body = List.ofArray body }

/// Sorts imports by the path of their module. Blank lines group them, and each group is sorted by itself.
let private sortImports (items: Item list) : Item list =
    let groups = List<List<Item>>()
    for item in items do
        let head = item.Body.Head
        if groups.Count = 0 || head.Blank || List.exists fst head.Above then groups.Add(List<Item>())
        groups[groups.Count - 1].Add(sortNames item)
    [ for index, group in Seq.indexed groups do
          let sorted =
              group |> List.ofSeq |> List.sortWith (fun a b -> String.CompareOrdinal(modulePath a, modulePath b))
          for item in sorted do
              let head = item.Body.Head
              head.Blank <- false
              head.Above <- [ for _, comment in head.Above -> false, comment ]
          if index > 0 then separate sorted.Head.Body.Head
          yield! sorted ]

/// Writes the imports and the exports one item to a line, with a blank line after each of the two. Returns the index of
/// the first token after them.
let private header (imports: bool) (exports: bool) (nodes: List<Node>) : int =
    let mutable start = 0
    for isImports in [ if imports then true
                       if exports then false ] do
        let closer = (partners (tokensOf nodes))[start]
        let found = itemsOf [ for i in start + 1 .. closer - 1 -> nodes[i] ]
        let written =
            [ for item in (if isImports then sortImports found else found) do
                  item.Body.Head.Break <- true
                  item.Comma.Break <- false
                  item.Comma.Blank <- false
                  yield! item.Body
                  yield item.Comma ]
        nodes[closer].Break <- true
        nodes.RemoveRange(start + 1, closer - start - 1)
        nodes.InsertRange(start + 1, written)
        start <- start + written.Length + 2
        if start < nodes.Count then separate nodes[start]
    start

/// Lays out pipelines and chains of branches. The steps of a pipeline all start lines, or none does, and so do the '&'
/// of a chain. The first branch of a chain whose '&' start lines follows its '|>' on the same line, and starts a line
/// after '=', so that a long definition does not push the branches to the right.
let private chains (nodes: List<Node>) =
    let tokens = tokensOf nodes
    let partner = partners tokens
    let groups =
        [ yield "", -1, nodes.Count
          for i in 0 .. nodes.Count - 1 do
              if opens tokens[i] then yield tokens[i].Text, i, partner[i] ]
    for bracket, opener, closer in groups do
        // The parts of the group that hold one expression or type each.
        let segments = List<List<int>>([ List<int>() ])
        for i in direct partner opener closer do
            match tokens[i].Text with
            | "," | "=" | ";" | "?" -> segments.Add(List<int>())
            | _ ->
                let segment = segments[segments.Count - 1]
                if (bracket = "{" || bracket = "") && segment.Count > 0 && nodes[i].Break
                   && separates tokens[i - 1] tokens[i] then
                    segments.Add(List<int>([ i ]))
                else
                    segment.Add i
        for segment in segments do
            let pipes = [ for i in segment do if tokens[i].Text = "|>" then yield i ]
            // The chains of a segment stand between its '|>'.
            let chains = List<List<int>>([ List<int>() ])
            for i in segment do
                if tokens[i].Text = "|>" then chains.Add(List<int>())
                else chains[chains.Count - 1].Add i
            for chain in chains do
                let branches = [ for i in chain do if tokens[i].Text = "&" then yield i ]
                if branches |> List.exists (fun i -> nodes[i].Break) then
                    for i in branches do nodes[i].Break <- true
                    let first = chain[0]
                    if first > 0 && tokens[first - 1].Text = "|>" then nodes[first - 1].Break <- true
                    elif first > 0 && tokens[first - 1].Text = "=" then nodes[first].Break <- true
            if pipes |> List.exists (fun i -> nodes[i].Break) then
                for i in pipes do nodes[i].Break <- true

/// A set or a list is on one line, or has one item on each line and a ',' after the last one.
let private lists (nodes: List<Node>) =
    let tokens = tokensOf nodes
    let partner = partners tokens
    // From the last closing bracket to the first, so that a ',' that is added moves no group that is still to do.
    let groups =
        [ for i in 0 .. nodes.Count - 1 do
              if tokens[i].Text = "(" || tokens[i].Text = "[" then yield i, partner[i] ]
        |> List.sortByDescending snd
    for opener, closer in groups do
        let close = nodes[closer]
        if closer = opener + 1 then
            if nodes[opener].After.IsNone && close.Above.IsEmpty then
                close.Break <- false
                close.Blank <- false
        else
            let inner = direct partner opener closer
            // The closing bracket of an inner group says how that group is laid out, not this one.
            let own = [ for i in inner do if not (closes tokens[i]) then yield nodes[i] ] @ [ close ]
            let last = nodes[closer - 1]
            if own |> List.exists (fun n -> n.Break || not n.Above.IsEmpty) then
                nodes[opener + 1].Break <- true
                for i in inner do
                    if tokens[i].Text = "," && i + 1 < closer then nodes[i + 1].Break <- true
                close.Break <- true
                // Nothing can follow a guard.
                let guarded = inner |> List.exists (fun i -> tokens[i].Text = "?")
                if not guarded && last.Token.Text <> "," then
                    let added = comma ()
                    added.After <- last.After
                    last.After <- None
                    nodes.Insert(closer, added)
            elif last.Token.Text = "," then
                nodes.RemoveAt(closer - 1)

/// A block that takes more than one line starts after '{' and ends on a line of its own.
let private blocks (nodes: List<Node>) =
    let tokens = tokensOf nodes
    let partner = partners tokens
    // Inner blocks come first: their lines count for the blocks around them.
    for closer in 0 .. nodes.Count - 1 do
        if tokens[closer].Text = "}" then
            let opener = partner[closer]
            let broken =
                nodes[opener].After.IsSome
                || seq { opener + 1 .. closer } |> Seq.exists (fun i -> nodes[i].Break || not nodes[i].Above.IsEmpty)
            if broken then
                nodes[opener + 1].Break <- true
                nodes[closer].Break <- true

/// A top-level definition that takes more than one line stands apart from its neighbors.
let private spacing (from: int) (nodes: List<Node>) =
    let tokens = tokensOf nodes
    let mutable depth = 0
    let starts = List<int>()
    for i in from .. nodes.Count - 1 do
        if depth = 0 && (i = from || nodes[i].Break && separates tokens[i - 1] tokens[i]) then starts.Add i
        if opens tokens[i] then depth <- depth + 1
        elif closes tokens[i] then depth <- depth - 1
    let multiline (index: int) =
        let last = if index + 1 < starts.Count then starts[index + 1] - 1 else nodes.Count - 1
        seq { starts[index] + 1 .. last } |> Seq.exists (fun i -> nodes[i].Break || not nodes[i].Above.IsEmpty)
    for index in 1 .. starts.Count - 1 do
        if multiline (index - 1) || multiline index then separate nodes[starts[index]]

/// Decides which tokens start a line.
let private reflow (imports: bool) (exports: bool) (lines: Line[]) : Line[] =
    let result = List<Line>()
    let code = List<Line>()
    let mutable first = true
    let flush () =
        let found, tail, blankEnd = nodes code
        if found.Count > 0 then
            statementsOnLines found
            let start = if first then header imports exports found else 0
            first <- false
            chains found
            lists found
            blocks found
            spacing start found
        result.AddRange(linesOf (found, tail, blankEnd))
        code.Clear()
    for line in lines do
        if line.Verbatim.IsSome then
            flush ()
            result.Add line
        else
            code.Add line
    flush ()
    result.ToArray()

// ---- where each line stands ----

/// Where the lines at one depth of brackets stand.
type private Level =
    { Bracket: string
      /// The indentation of the lines inside.
      Base: int
      /// The indentation of the line that opened the bracket, and that line.
      Opened: int
      Line: int
      /// The indentation of the first line of the current statement or item.
      mutable Statement: int
      /// The line that a following '|>' or '&' continues: its indentation, and whether it is a definition on one
      /// line, such as 'x = xs'.
      mutable Anchor: int
      mutable Defines: bool
      /// The '(' of the first branch of the current chain: its line and its token.
      mutable Head: (int * int) option }

let private level (bracket: string) (line: int) (opened: int) (inner: int) : Level =
    { Bracket = bracket
      Base = inner
      Opened = opened
      Line = line
      Statement = inner
      Anchor = inner
      Defines = false
      Head = None }

/// Whether the line has a '=' outside its own brackets, with more after it.
let private defines (code: Token list) : bool =
    let rec scan depth (rest: Token list) =
        match rest with
        | [] -> false
        | t :: after when t.Text = "=" && depth = 0 -> not after.IsEmpty
        | t :: after -> scan (if opens t then depth + 1 elif closes t then depth - 1 else depth) after
    scan 0 code

/// The '(' of each branch, by its line and token: '{', '->', or '<-' follows its ')'.
let private branchStarts (lines: Line[]) : HashSet<struct (int * int)> =
    let code = [| for i, line in Array.indexed lines do for k, t in List.indexed line.Code -> i, k, t |]
    let partner = partners [| for _, _, t in code -> t |]
    let result = HashSet<struct (int * int)>()
    for n in 0 .. code.Length - 1 do
        let i, k, t = code[n]
        if t.Text = "(" && partner[n] + 1 < code.Length then
            let _, _, next = code[partner[n] + 1]
            if next.Text = "{" || next.Text = "->" || next.Text = "<-" then result.Add(struct (i, k)) |> ignore
    result

/// Gives every line of code its indentation.
let private indent (lines: Line[]) =
    let branches = branchStarts lines
    let stack = Stack<Level>()
    stack.Push(level "" 0 0 0)
    let mutable previous : Token option = None
    for number, line in Array.indexed lines do
        if line.Verbatim.IsSome then
            // A region ends every statement.
            previous <- None
        match line.Code with
        | [] -> ()
        | first :: _ ->
            // A line that starts with closing brackets has the indentation of the line that opened the innermost one.
            let popped = (List.takeWhile closes line.Code).Length
            let closedAt = if popped = 0 then 0 else stack.Peek().Opened
            if popped > 0 then line.Closes <- Some(stack.Peek().Line)
            for _ in 1 .. popped do stack.Pop() |> ignore
            let current = stack.Peek()
            line.Inside <- current.Bracket
            let startsStatement =
                match previous with
                | None -> true
                | Some p when opens p || p.Text = "," || p.Text = ";" -> true
                // The line break ends the statement [3.4].
                | Some p -> (current.Bracket = "{" || current.Bracket = "") && separates p first
            if popped > 0 then
                line.Indent <- closedAt
                current.Anchor <- closedAt
                current.Defines <- false
            elif startsStatement then
                current.Head <- None
                line.Indent <- current.Base
                current.Statement <- current.Base
                current.Anchor <- current.Base
                current.Defines <- defines line.Code
            // The '(' of each branch stands below that of the first one.
            elif first.Text = "&" && current.Head.IsSome then
                line.Align <- current.Head
                line.Indent <- lines[fst current.Head.Value].Indent
                current.Anchor <- line.Indent
                current.Defines <- false
            // The steps of a pipeline that starts within a definition are indented.
            elif first.Text = "&" || first.Text = "|>" then
                line.Indent <- max current.Base (current.Anchor + (if current.Defines && first.Text = "|>" then 1 else 0))
                current.Anchor <- line.Indent
                current.Defines <- false
            elif previous |> Option.exists (endsValue >> not) then
                // The previous line ends with an operator.
                line.Indent <- max current.Base (current.Statement + 1)
                current.Anchor <- line.Indent
                current.Defines <- defines line.Code
            else
                line.Indent <- max current.Base (current.Anchor + 1)
            let depth = stack.Count
            // A body whose header goes on over several lines is indented from where the header starts. Brackets that
            // one line opens indent once, also after it closes others, as in '} & (_) {'.
            let mutable opened = if first.Text = "<-" || first.Text = "->" then current.Anchor else line.Indent
            let rest = List.skip popped line.Code
            for i, t in List.indexed rest do
                let top = stack.Peek()
                match t.Text with
                | "," | "=" | ";" | "?" | "|>" -> top.Head <- None
                | _ when top.Head.IsNone && branches.Contains(struct (number, popped + i)) ->
                    top.Head <- Some(number, popped + i)
                | _ -> ()
                if opens t then
                    let inner = level t.Text number opened (opened + 1)
                    // When the first item starts on this line, its continuation lines are indented once.
                    if i < rest.Length - 1 then
                        inner.Statement <- opened
                        inner.Anchor <- opened
                    stack.Push inner
                elif closes t && stack.Count > 1 then
                    opened <- min opened (stack.Pop()).Opened
            line.Complete <- stack.Count = depth
            previous <- Some(List.last line.Code)

/// The space that stands before 'next'. 'before' is the token before 'previous', and 'path' states that the two are
/// in the path of an imported module.
let private space (before: Token option) (previous: Token) (next: Token) (path: bool) : string =
    let unary () = previous.Text = "-" && not (before |> Option.exists endsValue)
    match previous.Text, next.Text with
    | _ when next.Kind = Comment -> " "
    | ("(" | "[" | "." | "@" | "`" | "~" | ".."), _ -> ""
    | "{", "}" -> ""
    | _, (")" | "]" | "," | ";" | ".") -> ""
    // A call or type arguments.
    | _, ("(" | "[") when endsValue previous -> ""
    | _ when path && (previous.Text = "/" || next.Text = "/") -> ""
    | _ when unary () -> ""
    | _ -> " "

/// Writes the spaces between the tokens of each line.
let private join (lines: Line[]) =
    // The group at the start of a file that '=' does not follow imports modules, whose paths have '/'.
    let code = [| for line in lines do yield! line.Code |]
    let header =
        if code.Length = 0 || code[0].Text <> "(" then 0
        else
            let closer = (partners code)[0]
            if closer + 1 < code.Length && code[closer + 1].Text = "=" then 0 else closer
    let mutable index = 0
    for line in lines do
        let text = StringBuilder()
        for token in line.Code do
            if text.Length > 0 then
                // The token before the previous one can be on an earlier line.
                let before = if index >= 2 then Some code[index - 2] else None
                text.Append(space before code[index - 1] token (index < header)) |> ignore
            text.Append token.Text |> ignore
            index <- index + 1
        line.Text <- text.ToString()

let private width (text: string) =
    let mutable n = 0
    for _ in text.EnumerateRunes() do n <- n + 1
    n

/// Pads the text before a split point in each run of neighboring lines, so that what follows stands in one column.
let private alignColumn (lines: Line[]) (split: Line -> (string * string) option) (put: Line -> string -> string -> unit) =
    let mutable start = 0
    while start < lines.Length do
        match split lines[start] with
        | None -> start <- start + 1
        | Some _ ->
            let mutable stop = start + 1
            while stop < lines.Length && lines[stop].Indent = lines[start].Indent && (split lines[stop]).IsSome do
                stop <- stop + 1
            let parts = [ for i in start .. stop - 1 -> lines[i], (split lines[i]).Value ]
            let column = parts |> List.map (fun (line, (head, _)) -> line.Pad + width head) |> List.max
            for line, (head, tail) in parts do
                put line (head + String(' ', column - line.Pad - width head)) tail
            start <- stop

/// Aligns what follows the names of a set or of a list that is written one item to a line: '=' and ':'.
let private alignNames (lines: Line[]) =
    for symbol in [ "="; ":" ] do
        let named (line: Line) =
            match line.Code with
            | name :: found :: _ :: _ when
                line.Inside = "(" && line.Complete && name.Kind = Word && found.Text = symbol
                ->
                Some(name.Text, line.Text.Substring(name.Text.Length + 1))
            | _ -> None
        alignColumn lines named (fun line head tail -> line.Text <- head + " " + tail)

let private alignComments (lines: Line[]) =
    let comment (line: Line) =
        match line.Comment with
        | Some c when not line.Code.IsEmpty -> Some(line.Text, c.Text)
        | _ -> None
    alignColumn lines comment (fun line head tail -> line.Text <- head + " " + tail)

/// The column of a token of a line, counted after the tabs.
let private column (line: Line) (token: int) =
    let mutable at = 0
    for i, t in List.indexed line.Code do
        if i <= token then
            at <- line.Text.IndexOf(t.Text, at, StringComparison.Ordinal) + (if i < token then t.Text.Length else 0)
    line.Pad + width (line.Text.Substring(0, at))

/// Gives a line that starts with '&' the spaces that put its '(' below that of the first branch.
let private pad (lines: Line[]) =
    // A first branch that starts its line moves to the right, to make room for '&'.
    let moved = HashSet<int>()
    for line in lines do
        match line.Align with
        | Some(first, 0) -> moved.Add first |> ignore
        | _ -> ()
    for i, line in Array.indexed lines do
        line.Pad <-
            match line.Closes, line.Align with
            | Some opener, _ -> lines[opener].Pad
            | None, Some(first, token) -> max 0 (column lines[first] token - 2)
            | None, None -> if moved.Contains i then 2 else 0

/// A comment on a line of its own stands where the code that follows it does.
let private indentComments (lines: Line[]) =
    let mutable indentation = 0
    let mutable padding = 0
    for i in lines.Length - 1 .. -1 .. 0 do
        let line = lines[i]
        match line.Code with
        | first :: _ ->
            indentation <- if closes first then line.Indent + 1 else line.Indent
            padding <- if closes first then 0 else line.Pad
        | [] when line.Comment.IsSome ->
            line.Indent <- indentation
            line.Pad <- padding
            line.Text <- line.Comment.Value.Text
        | [] when line.Verbatim.IsSome ->
            indentation <- 0
            padding <- 0
        | [] -> ()

/// Removes the blank lines at the ends of the file and of each bracket, and keeps one of each run.
let private withoutBlankRuns (lines: Line[]) : Line list =
    let result = List<Line>()
    let mutable blank : Line option = None
    for line in lines do
        if line.Blank then
            blank <- Some line
        else
            match blank with
            | Some b when result.Count > 0 ->
                let last = result[result.Count - 1]
                let opened = last.Code |> List.tryLast |> Option.exists opens
                let closing = line.Code |> List.tryHead |> Option.exists closes
                if not (opened || closing) then result.Add b
            | _ -> ()
            blank <- None
            result.Add line
    List.ofSeq result

// ---- what must not change ----

/// The tokens of a file whose imports are in one order, to compare what the formatter wrote with what it read.
let private importsInOrder (tokens: string list) : string list =
    let rec split (depth: int) (item: string list) (items: string list list) (rest: string list) =
        match rest with
        | ")" :: after when depth = 0 -> (if item.IsEmpty then items else List.rev item :: items), after
        | "," :: after when depth = 0 -> split 0 [] (List.rev item :: items) after
        | t :: after ->
            let depth = if t = "(" then depth + 1 elif t = ")" then depth - 1 else depth
            split depth (t :: item) items after
        | [] -> items, []
    let names (item: string list) =
        match List.tryFindIndex ((=) "(") item, List.tryFindIndex ((=) ")") item with
        | Some opener, Some closer ->
            let listed = item[opener + 1 .. closer - 1] |> List.filter ((<>) ",") |> List.sort
            item[.. opener] @ listed @ item[closer ..]
        | _ -> item
    match tokens with
    | "(" :: inner ->
        let items, after = split 0 [] [] inner
        "(" :: (items |> List.map names |> List.sort |> List.collect (fun item -> item @ [ "," ])) @ ")" :: after
    | _ -> tokens

/// What the formatter must not change: the tokens and where statements end, apart from the ',' that ends a list and the
/// order of imports, the comments, and the lines of foreign regions.
let private meaning (imports: bool) (lines: Line[]) =
    let tokens = List<string>()
    let comments = List<string>()
    let foreign = List<string>()
    let brackets = Stack<string>()
    let mutable previous : Token option = None
    let last () = if tokens.Count = 0 then "" else tokens[tokens.Count - 1]
    let endStatement () =
        if tokens.Count > 0 && last () <> ";" && last () <> "{" then tokens.Add ";"
    for line in lines do
        match line.Verbatim with
        | Some text ->
            foreign.Add text
            endStatement ()
            previous <- None
        | None -> ()
        line.Comment |> Option.iter (fun c -> comments.Add c.Text)
        for i, t in List.indexed line.Code do
            match previous with
            | Some p when i = 0 && (brackets.Count = 0 || brackets.Peek() = "{") && separates p t -> endStatement ()
            | _ -> ()
            if closes t then
                brackets.Pop() |> ignore
                while last () = "," || last () = ";" do tokens.RemoveAt(tokens.Count - 1)
            if t.Text = ";" then endStatement () else tokens.Add t.Text
            if opens t then brackets.Push t.Text
            previous <- Some t
    while last () = ";" do tokens.RemoveAt(tokens.Count - 1)
    let tokens = List.ofSeq tokens
    (if imports then importsInOrder tokens else tokens), List.sort (List.ofSeq comments), List.ofSeq foreign

/// Returns the source in its one layout. A source that does not parse is reported as the compiler reports it.
let format (fileNumber: int) (path: string) (source: string) : string =
    let source = source.TrimStart '\uFEFF'
    let parse (text: string) = Parser.parseModule fileNumber (fst (Regions.split path text))
    let parsed = parse source
    let imports = not parsed.Imports.IsEmpty
    let lines = reflow imports (not parsed.Exports.IsEmpty) (read source)
    indent lines
    join lines
    alignNames lines
    pad lines
    indentComments lines
    alignComments lines
    let result = StringBuilder()
    for line in withoutBlankRuns lines do
        match line.Verbatim with
        | Some text -> result.Append(text) |> ignore
        | None when line.Blank -> ()
        // A comment of a line of code is in the text after alignment.
        | None -> result.Append('\t', line.Indent).Append(' ', line.Pad).Append(line.Text) |> ignore
        result.Append '\n' |> ignore
    let result = result.ToString()
    let unchanged =
        try
            parse result |> ignore
            meaning imports (read result) = meaning imports (read source)
        with CompileError _ ->
            false
    if not unchanged then
        invalidOp $"The formatter would change the meaning of '{path}'. This is a defect of the formatter."
    result
