// SPDX-License-Identifier: GPL-3.0-or-later

/// The one layout of i source text, which 'i fmt' writes. As in Go, there is nothing to configure: tabs indent, and
/// spaces align.
///
/// A line break can end a statement, so the formatter keeps the line breaks of the author and changes only white
/// space: indentation, the space between tokens, alignment, and runs of blank lines. It works on tokens, not on the
/// syntax tree, which has no comments and no longer shows how an operator was written. Foreign regions are kept as
/// they are.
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

type private Line =
    { /// The code, without the comment that ends the line.
      Code: Token list
      Comment: Token option
      /// The line of a foreign region or a divider, as it is written.
      Verbatim: string option
      mutable Indent: int
      /// The text of the code with its spaces, without indentation.
      mutable Text: string
      /// The innermost bracket at the start of the line, and whether the line ends at the depth where it starts.
      mutable Inside: string
      mutable Complete: bool }

    member x.Blank = x.Code.IsEmpty && x.Comment.IsNone && x.Verbatim.IsNone

/// Where the lines at one depth of brackets stand.
type private Level =
    { Bracket: string
      /// The indentation of the lines inside.
      Base: int
      /// The indentation of the line that opened the bracket.
      Opened: int
      /// The indentation of the first line of the current statement or item.
      mutable Statement: int
      /// The line that a following '|>' or '&' continues: its indentation, and whether it is a definition on one
      /// line, such as 'x = xs'.
      mutable Anchor: int
      mutable Defines: bool }

let private level (bracket: string) (opened: int) (inner: int) : Level =
    { Bracket = bracket; Base = inner; Opened = opened; Statement = inner; Anchor = inner; Defines = false }

/// Whether the line has a '=' outside its own brackets, with more after it.
let private defines (code: Token list) : bool =
    let rec scan depth (rest: Token list) =
        match rest with
        | [] -> false
        | t :: after when t.Text = "=" && depth = 0 -> not after.IsEmpty
        | t :: after -> scan (if opens t then depth + 1 elif closes t then depth - 1 else depth) after
    scan 0 code

/// Gives every line of code its indentation.
let private indent (lines: Line[]) =
    let stack = Stack<Level>()
    stack.Push(level "" 0 0)
    let mutable previous : Token option = None
    for line in lines do
        if line.Verbatim.IsSome then
            // A region ends every statement.
            previous <- None
        match line.Code with
        | [] -> ()
        | first :: _ ->
            // A line that starts with closing brackets has the indentation of the line that opened the innermost one.
            let popped = (List.takeWhile closes line.Code).Length
            let closedAt = if popped = 0 then 0 else stack.Peek().Opened
            for _ in 1 .. popped do stack.Pop() |> ignore
            let current = stack.Peek()
            line.Inside <- current.Bracket
            let startsStatement =
                match previous with
                | None -> true
                | Some p when opens p || p.Text = "," || p.Text = ";" -> true
                // The line break ends the statement [3.4].
                | Some p ->
                    (current.Bracket = "{" || current.Bracket = "")
                    && endsValue p
                    && not (Parser.continuations.Contains first.Text)
            if popped > 0 then
                line.Indent <- closedAt
                current.Anchor <- closedAt
                current.Defines <- false
            elif startsStatement then
                line.Indent <- current.Base
                current.Statement <- current.Base
                current.Anchor <- current.Base
                current.Defines <- defines line.Code
            // Branches align with what they continue, as cases do with 'switch'. The steps of a pipeline that starts
            // within a definition are indented.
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
                if opens t then
                    let inner = level t.Text opened (opened + 1)
                    // When the first item starts on this line, its continuation lines are indented once.
                    if i < rest.Length - 1 then
                        inner.Statement <- opened
                        inner.Anchor <- opened
                    stack.Push inner
                elif closes t && stack.Count > 1 then
                    opened <- min opened (stack.Pop()).Opened
            line.Complete <- stack.Count = depth
            previous <- Some(List.last line.Code)

/// Writes the spaces between the tokens of each line.
let private join (lines: Line[]) =
    // The group at the start of a file that '=' does not follow imports modules, whose paths have '/'.
    let code = [| for line in lines do yield! line.Code |]
    let header =
        if code.Length = 0 || code[0].Text <> "(" then 0
        else
            let mutable depth = 0
            let mutable i = 0
            while i < code.Length && (depth > 0 || i = 0) do
                if opens code[i] then depth <- depth + 1 elif closes code[i] then depth <- depth - 1
                i <- i + 1
            if i < code.Length && code[i].Text = "=" then 0 else i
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
            let column = parts |> List.map (fun (_, (head, _)) -> width head) |> List.max
            for line, (head, tail) in parts do
                put line (head + String(' ', column - width head)) tail
            start <- stop

/// Aligns the '=' of the labels of a set that is written one item to a line, and the comments that end lines.
let private alignText (lines: Line[]) =
    let label (line: Line) =
        match line.Code with
        | name :: equals :: _ :: _ when line.Inside = "(" && line.Complete && name.Kind = Word && equals.Text = "=" ->
            Some(name.Text, line.Text.Substring(name.Text.Length + 1))
        | _ -> None
    alignColumn lines label (fun line head tail -> line.Text <- head + " " + tail)
    let comment (line: Line) =
        match line.Comment with
        | Some c when not line.Code.IsEmpty -> Some(line.Text, c.Text)
        | _ -> None
    alignColumn lines comment (fun line head tail -> line.Text <- head + " " + tail)

/// A comment on a line of its own has the indentation of the code that follows it.
let private indentComments (lines: Line[]) =
    let mutable following = 0
    for i in lines.Length - 1 .. -1 .. 0 do
        let line = lines[i]
        match line.Code with
        | first :: _ -> following <- if closes first then line.Indent + 1 else line.Indent
        | [] when line.Comment.IsSome ->
            line.Indent <- following
            line.Text <- line.Comment.Value.Text
        | [] -> if line.Verbatim.IsSome then following <- 0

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
               { Code = (if comment.IsSome then List.truncate (all.Length - 1) all else all)
                 Comment = comment |> Option.map (fun c -> { c with Text = c.Text.TrimEnd() })
                 Verbatim = verbatim
                 Indent = 0
                 Text = ""
                 Inside = ""
                 Complete = false } |]

/// What the formatter must not change: the tokens, the comments, the foreign lines, and which tokens share a line.
let private content (lines: Line[]) =
    [ for line in lines do
          if not line.Blank then
              yield line.Code, line.Comment, line.Verbatim ]

/// Returns the source in its one layout. A source that does not parse is reported as the compiler reports it.
let format (fileNumber: int) (path: string) (source: string) : string =
    let source = source.TrimStart '\uFEFF'
    Parser.parseModule fileNumber (fst (Regions.split path source)) |> ignore
    let lines = read source
    indent lines
    join lines
    indentComments lines
    alignText lines
    let result = StringBuilder()
    for line in withoutBlankRuns lines do
        match line.Verbatim with
        | Some text -> result.Append(text) |> ignore
        | None when line.Blank -> ()
        | None ->
            result.Append('\t', line.Indent) |> ignore
            result.Append(line.Text) |> ignore
            // A comment of a line of code is in the text after alignment.
        result.Append '\n' |> ignore
    let result = result.ToString()
    if content (read result) <> content lines then
        invalidOp $"The formatter would change the meaning of '{path}'. This is a defect of the formatter."
    result
