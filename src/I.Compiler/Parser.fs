// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 3 of SPEC.md: tokens, automatic statement separators, and the grammar.
module I.Compiler.Parser

open System
open System.Globalization
open System.Text

type private Kind =
    | Name
    | UpName
    | Wild
    | Int
    | Float
    | Str
    | Sym
    | Eof

type private Token =
    { Kind: Kind
      Text: string
      Value: Lit
      Pos: Pos
      /// A newline precedes the token.
      NewLine: bool }

// Longest first, so that the first match is the longest [3.2].
let private symbols =
    "= : ; , . .. -> <- ? | |> & @ ` ~ ( ) { } [ ] + - * / % < <= > >= == != && || <>".Split ' '
    |> Array.sortByDescending String.length

// [3.4]
let private continuations =
    set ("= : ; , . .. -> <- ? | |> & ) } ] + - * / % < <= > >= == != && || <>".Split ' ')

let private endsStatement (t: Token) =
    match t.Kind with
    | Name | UpName | Wild | Int | Float | Str -> true
    | Sym -> t.Text = ")" || t.Text = "}" || t.Text = "]"
    | Eof -> false

let private lex (file: int) (source: string) : Token[] =
    let tokens = ResizeArray<Token>()
    let mutable i = 0
    let mutable line = 1
    let mutable lineStart = 0
    let mutable newLine = false
    let at j = if j < source.Length then source[j] else '\000'
    let here () = { File = file; Line = line; Column = i - lineStart + 1 }
    let isDigit c = Char.IsAsciiDigit c
    let isWord c = Char.IsAsciiLetterOrDigit c || c = '_'
    let skipDigits j =
        let mutable j = j
        while isDigit (at j) do j <- j + 1
        j
    while i < source.Length do
        let c = source[i]
        if c = '\n' then
            i <- i + 1
            line <- line + 1
            lineStart <- i
            newLine <- true
        elif c = ' ' || c = '\t' || (c = '\r' && at (i + 1) = '\n') then i <- i + 1
        elif c = '/' && at (i + 1) = '/' then                                        // [3.1]
            while i < source.Length && source[i] <> '\n' do i <- i + 1
        else
            let pos = here ()
            let add kind (text: string) value next =
                tokens.Add { Kind = kind; Text = text; Value = value; Pos = pos; NewLine = newLine }
                newLine <- false
                i <- next
            let none = LInt 0L
            if Char.IsAsciiLetter c || c = '_' then                                   // [3.2]
                let mutable j = i
                while isWord (at j) do j <- j + 1
                let word = source.Substring(i, j - i)
                if c = '_' && word <> "_" then fail "3.2" pos "A name cannot start with '_'."
                add (if c = '_' then Wild elif Char.IsAsciiLetterLower c then Name else UpName) word none j
            elif isDigit c then
                let mutable j = skipDigits i
                let mutable isFloat = false
                // The digits after '.' are always an integer, so that t.0.1 is (t.0).1.
                let afterDot = tokens.Count > 0 && tokens[tokens.Count - 1].Text = "."
                if not afterDot && at j = '.' && isDigit (at (j + 1)) then
                    isFloat <- true
                    j <- skipDigits (j + 1)
                    if at j = 'e' then
                        j <- j + 1
                        if at j = '-' then j <- j + 1
                        if not (isDigit (at j)) then fail "3.2" pos "The exponent has no digits."
                        j <- skipDigits j
                if isWord (at j) then fail "3.2" pos "A letter, digit, or '_' cannot immediately follow a number."
                let text = source.Substring(i, j - i)
                if isFloat then
                    let value = Double.Parse(text, CultureInfo.InvariantCulture)
                    if Double.IsInfinity value then fail "3.2" pos "The floating-point literal is out of range."
                    add Float text (LFloat value) j
                else
                    match Int64.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture) with
                    | true, value -> add Int text (LInt value) j
                    | _ -> fail "3.2" pos "The integer literal is out of the range of a 64-bit integer."
            elif c = '"' then                                                        // [3.3]
                let value = StringBuilder()
                let mutable j = i + 1
                let mutable closed = false
                while not closed do
                    let d = at j
                    if j >= source.Length || d = '\n' || d = '\r' then fail "3.3" pos "The string literal is not terminated."
                    elif d = '"' then
                        j <- j + 1
                        closed <- true
                    elif d = '\\' then
                        let simple =
                            match at (j + 1) with
                            | 'n' -> Some '\n'
                            | 't' -> Some '\t'
                            | 'r' -> Some '\r'
                            | '"' -> Some '"'
                            | '\\' -> Some '\\'
                            | _ -> None
                        match simple with
                        | Some ch ->
                            value.Append ch |> ignore
                            j <- j + 2
                        | None ->
                            let close = source.IndexOf('}', j)
                            let digits =
                                if at (j + 1) = 'u' && at (j + 2) = '{' && close > 0 then source.Substring(j + 3, close - j - 3)
                                else ""
                            let valid = digits.Length >= 1 && digits.Length <= 6 && Seq.forall Char.IsAsciiHexDigit digits
                            let scalar = if valid then Int32.Parse(digits, NumberStyles.HexNumber) else -1
                            if not (valid && Rune.IsValid scalar) then fail "3.3" pos "The escape sequence is not valid."
                            value.Append((Rune scalar).ToString()) |> ignore
                            j <- close + 1
                    else
                        value.Append d |> ignore
                        j <- j + 1
                add Str (source.Substring(i, j - i)) (LStr(value.ToString())) j
            else
                match symbols |> Array.tryFind (fun s -> String.CompareOrdinal(source, i, s, 0, s.Length) = 0) with
                | Some s -> add Sym s none (i + s.Length)
                | None -> fail "3.1" pos $"Unexpected character U+{int c:X4}."
    // Automatic statement separators [3.4].
    let result = ResizeArray<Token>()
    let brackets = Collections.Generic.Stack<string>()
    for t in tokens do
        if t.NewLine && result.Count > 0 && (brackets.Count = 0 || brackets.Peek() = "{")
           && endsStatement result[result.Count - 1] && not (t.Kind = Sym && continuations.Contains t.Text) then
            result.Add { t with Kind = Sym; Text = ";"; NewLine = false }
        match t.Kind, t.Text with
        | Sym, ("(" | "[" | "{") -> brackets.Push t.Text
        | Sym, (")" | "]" | "}") ->
            let matches =
                brackets.Count > 0
                && (match brackets.Pop(), t.Text with
                    | "(", ")" | "[", "]" | "{", "}" -> true
                    | _ -> false)
            if not matches then fail "3.5" t.Pos "The brackets do not match."
        | _ -> ()
        result.Add t
    if brackets.Count > 0 then fail "3.5" tokens[tokens.Count - 1].Pos "A bracket is not closed."
    let last = if tokens.Count > 0 then tokens[tokens.Count - 1].Pos else { File = file; Line = 1; Column = 1 }
    result.Add { Kind = Eof; Text = ""; Value = LInt 0L; Pos = last; NewLine = true }
    result.ToArray()

// Binary operators by precedence, lowest first [3.5].
let private levels =
    [| [ "||" ]; [ "&&" ]; [ "=="; "!="; "<"; "<="; ">"; ">=" ]; [ "<>" ]; [ "+"; "-" ]; [ "*"; "/"; "%" ] |]

[<Literal>]
let private Comparison = 2

type private Parser(tokens: Token[]) =
    let mutable i = 0
    let mutable quoteDepth = 0

    let peek k = tokens[min (i + k) (tokens.Length - 1)]
    let isSym k s = (peek k).Kind = Sym && (peek k).Text = s
    let at s = isSym 0 s
    let pos () = tokens[i].Pos
    let next () =
        let t = tokens[i]
        i <- i + 1
        t
    let found () = if tokens[i].Kind = Eof then "the end of the file" else $"'{tokens[i].Text}'"
    let eat s =
        if not (at s) then fail "3.5" (pos ()) $"Expected '{s}', but found {found ()}."
        next ()

    /// Returns the index of the bracket that matches the bracket at j.
    let matching j =
        let mutable depth = 0
        let mutable k = j
        let mutable result = -1
        while result < 0 do
            let t = tokens[k]
            if t.Kind = Sym then
                match t.Text with
                | "(" | "[" | "{" -> depth <- depth + 1
                | ")" | "]" | "}" -> depth <- depth - 1
                | _ -> ()
            if depth = 0 then result <- k
            k <- k + 1
        result

    /// Parses items separated by ',', with an optional trailing ','.
    let items (close: string) (one: unit -> 'a) =
        let result = ResizeArray<'a>()
        let mutable go = true
        while go && not (at close) do
            result.Add(one ())
            if at "," then next () |> ignore else go <- false
        eat close |> ignore
        List.ofSeq result

    /// Parses &lt;A, B&gt;: at least one name, without duplicates.
    member private _.TypeParameters() =
        let p = (eat "<").Pos
        let names =
            items ">" (fun () ->
                if (peek 0).Kind <> UpName then fail "3.5" (pos ()) "Expected a type parameter name."
                (next ()).Text)
        if names.IsEmpty then fail "3.5" p "A type parameter list cannot be empty."
        if (List.distinct names).Length < names.Length then fail "3.10" p "A type parameter is declared more than once."
        names

    // ---- blocks and statements ----

    member x.File() =
        let statements = x.Statements None
        for s in statements do
            match s with
            | Do(p, _) -> fail "3.12" p "Only definitions can appear at the top level of a file."
            | _ -> ()
        statements

    member private x.Statements(close: string option) : Stmt list =
        let result = ResizeArray<Stmt>()
        let isClose () =
            match close with
            | Some c -> at c
            | None -> (peek 0).Kind = Eof
        let skip () = while at ";" do next () |> ignore
        skip ()
        while not (isClose ()) do
            result.Add(x.Statement())
            if not (isClose ()) then eat ";" |> ignore
            skip ()
        next () |> ignore
        List.ofSeq result

    member private x.Block() : Expr =
        let p = (eat "{").Pos
        let statements = x.Statements(Some "}")
        match List.rev statements with
        | Do(_, last) :: rest -> Expr(p, Block(List.rev rest, last))
        | _ -> fail "3.12" p "A block must end with an expression."

    member private x.Statement() : Stmt =                                             // [3.7]
        let p = pos ()
        let start = i
        let typeDefinition =
            if (peek 0).Kind <> UpName then None
            else
                let mutable j = 1
                let parameters = ResizeArray<string>()
                let mutable ok = true
                if isSym 1 "(" && not (isSym 2 ")") then
                    let close = matching (i + 1)
                    let inner = tokens[i + 2 .. close - 1]
                    ok <-
                        inner.Length % 2 = 1
                        && inner |> Array.indexed |> Array.forall (fun (n, t) ->
                            if n % 2 = 0 then t.Kind = UpName else t.Kind = Sym && t.Text = ",")
                    for t in inner do
                        if t.Kind = UpName then parameters.Add t.Text
                    j <- close - i + 1
                if ok && isSym j "=" then
                    let name = (next ()).Text
                    i <- start + j + 1
                    if (Seq.distinct parameters |> Seq.length) < parameters.Count then
                        fail "3.10" p "A type parameter is declared more than once."
                    let body =
                        if (peek 0).Kind = Str then
                            let t = next ()
                            match t.Value with
                            | LStr s -> TypeX(t.Pos, TForeign s)
                            | _ -> failwith "A string token has no string value."
                        else x.Type false
                    Some(TypeDef(p, name, List.ofSeq parameters, body))
                else None
        match typeDefinition with
        | Some t -> t
        | None ->
            let pattern =
                try
                    let q = x.Pattern()
                    if at "=" then Some q else None
                with CompileError _ -> None
            match pattern with
            | Some q ->
                next () |> ignore
                Let(p, q, x.Expression())
            | None ->
                i <- start
                // A statement that starts with `name :` is a binding, so report its errors.
                if ((peek 0).Kind = Name || (peek 0).Kind = Wild) && isSym 1 ":" then
                    x.Pattern() |> ignore
                    eat "=" |> ignore
                Do(p, x.Expression())

    // ---- expressions ----

    member private x.Expression() : Expr =
        let mutable e = x.Pipe()
        while at "<-" do
            let p = (next ()).Pos
            e <- Expr(p, Give(e, x.Postfix()))
        e

    member private x.Pipe() : Expr =
        let mutable e = x.Binary 0
        while at "|>" do                                                              // [3.9]
            let p = (next ()).Pos
            let right = x.Postfix()
            e <-
                match right with
                | Expr(_, Call(f, Expr(_, Data arguments))) -> Expr(p, Call(f, x.Data(p, Elem e :: arguments)))
                | _ -> Expr(p, Call(right, Expr(p, Data [ Elem e ])))
        e

    member private x.Binary(level: int) : Expr =                                      // [3.9]
        if level = levels.Length then x.Unary()
        else
            let mutable a = x.Binary(level + 1)
            while (peek 0).Kind = Sym && List.contains (peek 0).Text levels[level] do
                let t = next ()
                let b = x.Binary(level + 1)
                let p = t.Pos
                a <-
                    match t.Text with
                    | "&&" | "||" ->
                        // A leading '%' marks the built-in True and False, which user definitions cannot hide.
                        let test name =
                            Pattern(p, PData([ KPos 0, Pattern(p, PCon(name, Pattern(p, PData([], false)))) ], false))
                        let constant name = Expr(p, Call(Expr(p, Var name), Expr(p, Data [])))
                        let branch pattern body =
                            { BPos = p; Pat = pattern; Guard = None; Services = []; Result = None; Body = body }
                        let branches =
                            if t.Text = "&&" then [ branch (test "%True") b; branch (test "%False") (constant "%False") ]
                            else [ branch (test "%True") (constant "%True"); branch (test "%False") b ]
                        Expr(p, Call(Expr(p, Fn([], branches)), Expr(p, Data [ Elem a ])))
                    | op -> Expr(p, Call(Expr(p, Var op), Expr(p, Data [ Elem a; Elem b ])))
                if level = Comparison && (peek 0).Kind = Sym && List.contains (peek 0).Text levels[Comparison] then
                    fail "3.5" (pos ()) "Comparison operators cannot be chained."
            a

    member private x.Unary() : Expr =
        if at "-" then
            let p = (next ()).Pos
            Expr(p, Call(Expr(p, Var "%neg"), Expr(p, Data [ Elem(x.Unary()) ])))
        else x.Postfix()

    member private x.Postfix() : Expr =
        let mutable e = x.Primary()
        let mutable go = true
        while go do
            if at "(" && not (peek 0).NewLine then
                let p = pos ()
                e <- Expr(p, Call(e, x.DataLiteral()))
            elif at "." then
                let p = (next ()).Pos
                let key =
                    match (peek 0).Kind, (peek 0).Value with
                    | Name, _ -> KLab (peek 0).Text
                    | Int, LInt n when n <= int64 Int32.MaxValue -> KPos(int n)
                    | _ -> fail "3.5" (pos ()) "Expected a key after '.'."
                next () |> ignore
                e <- Expr(p, Get(e, key))
            else go <- false
        e

    /// Determines whether the '(' at the current token starts a function [3.6].
    member private _.IsFunction() =
        let mutable j = matching i + 1
        if tokens[j].Text = "<-" && tokens[j + 1].Text = "(" then j <- matching (j + 1) + 1
        tokens[j].Kind = Sym && (tokens[j].Text = "{" || tokens[j].Text = "->")

    member private x.Primary() : Expr =
        let p = pos ()
        match (peek 0).Kind with
        | Int | Float | Str -> Expr(p, Lit (next ()).Value)
        | Name | UpName -> Expr(p, Var (next ()).Text)
        | _ when at "{" -> x.Block()
        | _ when at "[" ->
            next () |> ignore
            Expr(p, Arr(items "]" x.Expression))
        | _ when at "<" || (at "(" && x.IsFunction()) ->
            let parameters = if at "<" then x.TypeParameters() else []
            let branches = ResizeArray [ x.Branch() ]
            while at "&" do
                next () |> ignore
                branches.Add(x.Branch())
            Expr(p, Fn(parameters, List.ofSeq branches))
        | _ when at "(" -> x.DataLiteral()
        | _ when at "@" -> x.Invocation()
        | _ when at "`" ->                                                            // [7.2]
            next () |> ignore
            quoteDepth <- quoteDepth + 1
            let template = x.Primary()
            quoteDepth <- quoteDepth - 1
            Expr(p, Quote template)
        | _ when at "~" ->
            next () |> ignore
            if quoteDepth = 0 then fail "7.2" p "'~' is valid only inside a template."
            quoteDepth <- quoteDepth - 1
            let inserted = x.Postfix()
            quoteDepth <- quoteDepth + 1
            Expr(p, Unquote inserted)
        | _ -> fail "3.5" p $"Expected an expression, but found {found ()}."

    member private x.Invocation() : Expr =                                            // [7.1] [6.1]
        let p = (next ()).Pos
        if (peek 0).Kind <> Name then fail "7.1" (pos ()) "Expected a macro name after '@'."
        let name = (next ()).Text
        if not (at "(") then fail "7.1" (pos ()) "A macro invocation requires '('."
        next () |> ignore
        let arguments = items ")" x.Expression
        match name, arguments with
        | "extern", [ Expr(_, Lit(LStr target)) ] -> Expr(p, Extern target)
        | "extern", _ -> fail "6.1" p "'@extern' requires one string literal."
        | _ -> Expr(p, Macro(name, arguments))

    member private x.Branch() : Branch =
        let p = (eat "(").Pos
        let pattern, guard = x.DataPattern(p, true)
        let services =
            if at "<-" then
                next () |> ignore
                eat "(" |> ignore
                items ")" (fun () ->
                    if (peek 0).Kind <> Name then fail "3.5" (pos ()) "Expected a service name."
                    let name = (next ()).Text
                    eat ":" |> ignore
                    name, x.Type false)
            else []
        let result =
            if at "->" then
                next () |> ignore
                Some(x.Type true)
            else None
        let names = Ast.patNames pattern @ List.map fst services
        if (List.distinct names).Length < names.Length then fail "3.10" p "A parameter name is declared more than once."
        { BPos = p; Pat = pattern; Guard = guard; Services = services; Result = result; Body = x.Block() }

    member private x.DataLiteral() : Expr =
        let p = (eat "(").Pos
        let elements =
            items ")" (fun () ->
                if at ".." then
                    next () |> ignore
                    Spread(x.Expression())
                elif (peek 0).Kind = Name && isSym 1 "=" then
                    let name = (next ()).Text
                    next () |> ignore
                    Field(name, x.Expression())
                else Elem(x.Expression()))
        x.Data(p, elements)

    member private _.Data(p: Pos, elements: Item list) : Expr =                       // [3.8]
        let labels = elements |> List.choose (function Field(l, _) -> Some l | _ -> None)
        if not labels.IsEmpty && elements |> List.exists (function Elem _ -> true | _ -> false) then
            fail "3.8" p "A data value cannot have both positional and labeled elements."
        if (List.distinct labels).Length < labels.Length then fail "3.8" p "A label is used more than once."
        Expr(p, Data elements)

    // ---- patterns ----

    member private x.Pattern() : Pattern =
        let p = pos ()
        let kind = (peek 0).Kind
        let number = (peek 1).Kind = Int || (peek 1).Kind = Float
        match kind with
        | Int | Float | Str -> Pattern(p, PLit (next ()).Value)
        | _ when at "-" && number ->
            next () |> ignore
            let value =
                match (next ()).Value with
                | LInt n -> LInt -n
                | LFloat f -> LFloat -f
                | other -> other
            Pattern(p, PLit value)
        | Name | Wild ->
            let t = next ()
            let name = if t.Kind = Name then Some t.Text else None
            if at ":" then
                next () |> ignore
                Pattern(p, PAnn(name, x.Type false))
            else
                match name with
                | Some n -> Pattern(p, PName n)
                | None -> Pattern(p, PWild)
        | UpName ->
            let name = (next ()).Text
            let open' = (eat "(").Pos
            Pattern(p, PCon(name, fst (x.DataPattern(open', false))))
        | _ when at "(" ->
            next () |> ignore
            fst (x.DataPattern(p, false))
        | _ -> fail "3.5" p "Expected a pattern."

    member private x.DataPattern(p: Pos, allowGuard: bool) : Pattern * Expr option =
        let subpatterns = ResizeArray<Key * Pattern>()
        let mutable more = false
        let mutable labeled = false
        let mutable positional = false
        let mutable go = true
        while go && not (at ")") do
            if at ".." then
                next () |> ignore
                more <- true
                go <- false
            else
                let key =
                    if (peek 0).Kind = Name && isSym 1 "=" then
                        let name = (next ()).Text
                        next () |> ignore
                        labeled <- true
                        KLab name
                    else
                        positional <- true
                        KPos subpatterns.Count
                subpatterns.Add((key, x.Pattern()))
                if at "," then next () |> ignore else go <- false
        let guard =
            if allowGuard && at "?" then
                next () |> ignore
                Some(x.Expression())
            else None
        eat ")" |> ignore
        if labeled && positional then fail "3.8" p "A data value cannot have both positional and labeled elements."
        let keys = [ for k, _ in subpatterns -> k ]
        if (List.distinct keys).Length < keys.Length then fail "3.8" p "A label is used more than once."
        let result = Pattern(p, PData(List.ofSeq subpatterns, more))
        let names = Ast.patNames result
        if (List.distinct names).Length < names.Length then fail "3.10" p "A name is bound more than once in a pattern."
        result, guard

    // ---- type syntax ----

    member x.Type(isResult: bool) : TypeX =
        let p = pos ()
        let parameters = if at "<" then x.TypeParameters() else []
        let startsArrow () =
            at "(" && (let t = tokens[matching i + 1] in t.Text = "->" || t.Text = "<-")
        if not parameters.IsEmpty || startsArrow () then
            let arrows = ResizeArray [ x.Arrow() ]
            while at "&" && not isResult do
                next () |> ignore
                arrows.Add(x.Arrow())
            TypeX(p, TFn(parameters, List.ofSeq arrows))
        else x.Union()

    member private x.Arrow() : Arrow =
        let input = x.DataType()
        let needs = ResizeArray<TypeX>()
        let variables = ResizeArray<string>()
        if at "<-" then
            next () |> ignore
            eat "(" |> ignore
            items ")" (fun () ->
                if at ".." then
                    next () |> ignore
                    if (peek 0).Kind <> UpName then fail "3.5" (pos ()) "Expected a type parameter name after '..'."
                    variables.Add (next ()).Text
                else needs.Add(x.Type false))
            |> ignore
        eat "->" |> ignore
        let output =
            if at "(" && (let t = tokens[matching i + 1] in t.Text = "->" || t.Text = "<-") then
                let p = pos ()
                TypeX(p, TFn([], [ x.Arrow() ]))
            else x.Union()
        { Input = input
          Needs = List.ofSeq needs
          NeedVars = List.ofSeq variables
          Output = output }

    member private x.Union() : TypeX =
        let p = pos ()
        let members = ResizeArray [ x.PrimaryType() ]
        while at "|" do
            next () |> ignore
            members.Add(x.PrimaryType())
        if members.Count = 1 then members[0] else TypeX(p, TOr(List.ofSeq members))

    member private x.PrimaryType() : TypeX =
        let p = pos ()
        if (peek 0).Kind = UpName then
            let name = (next ()).Text
            let arguments =
                if at "(" && not (peek 0).NewLine then
                    next () |> ignore
                    items ")" (fun () -> x.Type false)
                else []
            TypeX(p, TName(name, arguments))
        elif at "{" then
            next () |> ignore
            let t = x.Type false
            eat "}" |> ignore
            TypeX(p, TGroup t)
        elif at "(" then x.DataType()
        else fail "3.5" p "Expected a type."

    member private x.DataType() : TypeX =
        let p = (eat "(").Pos
        let elements =
            items ")" (fun () ->
                if (peek 0).Kind = Name then
                    let name = (next ()).Text
                    eat "=" |> ignore
                    Some name, x.Type false
                else None, x.Type false)
        let labels = elements |> List.choose fst
        if not labels.IsEmpty && labels.Length < elements.Length then
            fail "3.8" p "A data type cannot have both positional and labeled elements."
        if (List.distinct labels).Length < labels.Length then fail "3.8" p "A label is used more than once."
        let keyed =
            elements |> List.mapi (fun n (label, t) -> (match label with Some l -> KLab l | None -> KPos n), t)
        TypeX(p, TData keyed)

/// Parses a source file, which contains only definitions.
let parseFile (file: int) (source: string) : Stmt list = Parser(lex file source).File()

/// Parses a type, as written in a test expectation.
let parseType (source: string) : TypeX = Parser(lex 0 source).Type false
