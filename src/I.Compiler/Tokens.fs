// SPDX-License-Identifier: GPL-3.0-or-later

/// The tokens of i source text and their places. The parser reads characters, because what a token means can depend on
/// what surrounds it. The formatter and the index of names read tokens: the syntax tree has no comments, and it does
/// not tell where a label stands.
module I.Compiler.Tokens

open System
open System.Collections.Generic

type Kind =
    /// A name, a number, or a string.
    | Word
    | Symbol
    | Comment

type Token =
    { Kind: Kind
      Text: string
      /// The place in the line, from 1.
      Column: int }

let private isWord (c: char) = Char.IsAsciiLetterOrDigit c || c = '_'

/// Whether a token is a name. '_' alone is none.
let isName (text: string) =
    text.Length > 1 && (text[0] = '#' || text[0] = '_') || text.Length > 0 && Char.IsAsciiLetter text[0]

/// The tokens of one line. A token cannot cross a line. What is no token, such as in a text that does not parse, is left
/// out.
let ofLine (line: string) : Token list =
    let result = List<Token>()
    let mutable i = 0
    let take (kind: Kind) (length: int) =
        result.Add { Kind = kind; Text = line.Substring(i, length); Column = i + 1 }
        i <- i + length
    let run (start: int) (holds: char -> bool) =
        let mutable j = start
        while j < line.Length && holds line[j] do j <- j + 1
        j
    let digit (c: char) = Char.IsAsciiDigit c
    while i < line.Length do
        let c = line[i]
        if c = ' ' || c = '\t' then i <- i + 1
        elif c = '/' && i + 1 < line.Length && line[i + 1] = '/' then take Comment (line.Length - i)
        elif c = '"' then
            let mutable j = i + 1
            while j < line.Length && line[j] <> '"' do j <- j + (if line[j] = '\\' then 2 else 1)
            take Word (min line.Length (j + 1) - i)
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
            match Parser.symbols |> Array.tryFind (fun s -> String.CompareOrdinal(line, i, s, 0, s.Length) = 0) with
            | Some symbol -> take Symbol symbol.Length
            | None -> i <- i + 1
    List.ofSeq result

let opens (t: Token) = t.Text = "(" || t.Text = "[" || t.Text = "{"
let closes (t: Token) = t.Text = ")" || t.Text = "]" || t.Text = "}"

/// The i code of a file, in which the lines of regions are blank, with the texts in regions that are i code too. A language can
/// parse more than the file has, such as a name that it has made, so a text counts up to the first difference.
let withCode (file: string) (blank: string) (code: (Pos * string) list) : string =
    if code.IsEmpty then blank
    else
        let lines, result = file.Split '\n', blank.Split '\n'
        for from, text in code do
            let mutable same = true
            for i, part in Array.indexed (text.Split '\n') do
                let line = from.Line - 1 + i
                same <- same && line < lines.Length
                if same then
                    let start = if i = 0 then from.Column - 1 else 0
                    let written = lines[line].TrimEnd '\r'
                    let rest = written.Substring(min start written.Length)
                    let length = Seq.zip rest part |> Seq.takeWhile (fun (a, b) -> a = b) |> Seq.length
                    same <- length = part.Length
                    let old = result[line].PadRight(start + length)
                    result[line] <- old.Substring(0, start) + rest.Substring(0, length) + old.Substring(start + length)
        String.Join("\n", result)

/// The tokens of the i code of a file, without the comments.
type Layout(file: int, text: string) =
    let tokens =
        [| for number, line in Array.indexed (text.Split '\n') do
               for token in ofLine (line.TrimEnd '\r') do
                   if token.Kind <> Comment then
                       yield { File = file; Line = number + 1; Column = token.Column }, token |]
    let places = Dictionary<struct (int * int), int>()
    do tokens |> Array.iteri (fun i (at, _) -> places[struct (at.Line, at.Column)] <- i)

    member _.Tokens = tokens

    /// The index of the token at a place.
    member _.IndexOf(at: Pos) : int option =
        match places.TryGetValue(struct (at.Line, at.Column)) with
        | true, i when at.File = file -> Some i
        | _ -> None

    /// The place of the token that is 'distance' tokens after the one at a place.
    member x.Near(at: Pos, distance: int) : Pos option =
        match x.IndexOf at with
        | Some i when i + distance >= 0 && i + distance < tokens.Length -> Some(fst tokens[i + distance])
        | _ -> None

    /// The index of the bracket that closes the one at an index.
    member _.Closing(opener: int) : int =
        let mutable depth = 1
        let mutable i = opener + 1
        while i < tokens.Length && depth > 0 do
            let token = snd tokens[i]
            if opens token then depth <- depth + 1
            elif closes token then depth <- depth - 1
            i <- i + 1
        i - 1

    /// The places of the names that follow a '..' directly between the brackets that open at an index.
    member x.Rests(opener: int) : Pos list =
        let closer = x.Closing opener
        let mutable i = opener + 1
        [ while i < closer do
              if opens (snd tokens[i]) then i <- x.Closing i
              elif (snd tokens[i]).Text = ".." && isName (snd tokens[i + 1]).Text then yield fst tokens[i + 1]
              i <- i + 1 ]
