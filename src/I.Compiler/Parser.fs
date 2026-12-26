// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 3 of SPEC.md: tokens, automatic statement separators, and the grammar, written with FParsec.
/// There is no separate lexer. Each token parser also consumes the white space and comments that follow it.
module I.Compiler.Parser

open System
open System.Collections.Generic
open System.Globalization
open System.Text
open System.Text.RegularExpressions
open FParsec

type private State =
    {
        /// A line break precedes the next token.
        NewLine: bool
        /// The previous token can end a statement.
        Ends: bool
        /// The brackets that are open, innermost first.
        Open: char list
        /// The number of templates that enclose the position [7.2].
        Quote: int
        File: int
    }

type private P<'a> = Parser<'a, State>

// ---- white space and the separator rule ----

/// Skips white space and comments [3.1], and records whether a line break was among them.
let private trivia: P<unit> =
    fun stream ->
        let mutable newLine = false
        let mutable more = true
        while more do
            match stream.Peek() with
            | ' '
            | '\t' -> stream.Skip()
            | '\n' -> newLine <- stream.SkipNewline()
            | '\r' when stream.Match "\r\n" -> newLine <- stream.SkipNewline()
            | '/' when stream.Match "//" ->
                while not stream.IsEndOfStream && stream.Peek() <> '\n' do
                    stream.Skip()
            | _ -> more <- false
        stream.UserState <- { stream.UserState with NewLine = newLine }
        Reply(())

// Longest first, so that the first match is the longest [3.2].
let internal symbols =
    "= : ; , . .. -> <- ? | |> & @ ` ~ ( ) { } [ ] + - * / % < <= > >= == != && || <>".Split ' '
    |> Array.sortByDescending String.length

// [3.4]
let internal continuations =
    set ("= : ; , . .. -> <- ? | |> & ) } ] + - * / % < <= > >= == != && || <>".Split ' ')

let private symbolAt (stream: CharStream<State>) =
    symbols |> Array.tryFind (fun s -> stream.Match s)

/// A line break ends a statement here, unless the next token continues it [3.4].
let private lineEnds (s: State) =
    s.NewLine
    && s.Ends
    && match s.Open with
       | []
       | '{' :: _ -> true
       | _ -> false

/// A token. 'continues' states that the token never starts a new statement, and 'ends' that it can end one.
let private token (continues: bool) (ends: bool) (read: P<'a>) : P<'a> =
    fun stream ->
        if not continues && lineEnds stream.UserState then
            Reply(ReplyStatus.Error, messageError "The statement ends at the end of the previous line.")
        else
            let reply = read stream
            if reply.Status = ReplyStatus.Ok then
                trivia stream |> ignore
                stream.UserState <- { stream.UserState with Ends = ends }
            reply

/// The symbol s, and not a longer symbol that starts with s.
let private exactly (s: string) : P<unit> =
    let longer = symbols |> Array.filter (fun l -> l.Length > s.Length && l.StartsWith(s, StringComparison.Ordinal))
    let error = expected $"'{s}'"
    fun stream ->
        if stream.Match s && not (longer |> Array.exists (fun l -> stream.Match l)) then
            stream.Skip s.Length
            Reply(())
        else
            Reply(ReplyStatus.Error, error)

let private symbolParsers =
    let build (s: string) =
        let read =
            match s with
            | "("
            | "{"
            | "[" -> exactly s >>. updateUserState (fun u -> { u with Open = s[0] :: u.Open })
            | ")"
            | "}"
            | "]" -> exactly s >>. updateUserState (fun u -> { u with Open = List.tail u.Open })
            | _ -> exactly s
        token (continuations.Contains s) (s = ")" || s = "}" || s = "]") read
    dict [ for s in symbols -> s, build s ]

let private sym (s: string) : P<unit> = symbolParsers[s]

/// The position of the next token.
let private position: P<Pos> =
    fun stream ->
        Reply({ File = stream.UserState.File; Line = int stream.Line; Column = int stream.Column })

/// The next token is on the same line as the previous one.
let private sameLine: P<unit> =
    fun stream ->
        if stream.UserState.NewLine then Reply(ReplyStatus.Error, expected "a token on the same line")
        else Reply(())

// ---- names and literals ----

let private isWord c = isAsciiLetter c || isDigit c || c = '_'

/// A name, or '_' [3.2]. A name that starts with '_' is read only by 'ignoredName'.
let private word (accept: char -> bool) (label: string) : P<string> =
    let read =
        position .>>. many1Satisfy2L (fun c -> isAsciiLetter c || c = '_') isWord label
        >>= fun (p, w) ->
            if w[0] = '_' && w <> "_" then FParsec.Primitives.fail label
            elif accept w[0] && isAsciiLower w[0] && Seq.exists isAsciiUpper w then
                let written = Text.Json.JsonNamingPolicy.SnakeCaseLower.ConvertName w
                Errors.fail "3.2" p $"A value name has no uppercase letters. Write '{written}'."
            elif accept w[0] && isAsciiUpper w[0] && w.Contains '_' then
                Errors.fail "3.2" p "A type name is written in Pascal case, without '_'."
            elif accept w[0] then preturn w
            else FParsec.Primitives.fail label
    token false true (attempt read <?> label)

let private lowerName = word isAsciiLower "a name"
/// The name of a type parameter or an alias.
let private upperName = word isAsciiUpper "a type name"

/// The name of a nominal type and its constructor, which starts with '#' [3.2].
let private nominalName: P<string> =
    let read =
        position .>> skipChar '#' .>>. opt (many1Satisfy2L isAsciiUpper isWord "an uppercase letter")
        >>= fun (p, w) ->
            match w with
            | Some w when w.Contains '_' -> Errors.fail "3.2" p "A type name is written in Pascal case, without '_'."
            | Some w -> preturn ("#" + w)
            | None -> Errors.fail "3.2" p "An uppercase letter must follow '#'."
    token false true (read <?> "a type name")

/// A name that a type definition can introduce: nominal, or an alias.
let private typeName = nominalName <|> upperName
let private wildcard = word ((=) '_') "'_'"

/// '_name', which says what a value is and that it is not used [3.10].
let private ignoredName: P<string> =
    let read =
        position .>>. attempt (pchar '_' >>. many1Satisfy2L isAsciiLetter isWord "a name")
        >>= fun (p, w) ->
            if Seq.exists isAsciiUpper w then
                let written = Text.Json.JsonNamingPolicy.SnakeCaseLower.ConvertName w
                Errors.fail "3.2" p $"A value name has no uppercase letters. Write '_{written}'."
            else preturn ("_" + w)
    token false true (read <?> "a name")

/// A name where one is bound: in a pattern, or in a list of services.
let private binderName = lowerName <|> ignoredName

let private noLetterFollows (p: Pos) : P<unit> =
    fun stream ->
        if isWord (stream.Peek()) then Errors.fail "3.2" p "A letter, digit, or '_' cannot immediately follow a number."
        else Reply(())

let private digits = many1Satisfy isDigit

/// An integer or floating-point literal [3.2].
let private magnitude: P<Lit> =
    let exponent p =
        skipChar 'e' >>. optional (skipChar '-') >>. (digits <|> fun _ -> Errors.fail "3.2" p "The exponent has no digits.")
    let fraction p =
        attempt (skipChar '.' >>. digits) >>. optional (exponent p)
    let literal p =
        digits >>. opt (fraction p) |> withSkippedString (fun text fraction -> text, fraction.IsSome)
        .>> noLetterFollows p
        |>> fun (text, isFloat) ->
            if isFloat then
                let value = Double.Parse(text, CultureInfo.InvariantCulture)
                if Double.IsInfinity value then Errors.fail "3.2" p "The floating-point literal is out of range."
                LFloat value
            else
                // 2^63 becomes the least integer, which is the same with '-' before it.
                match UInt64.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture) with
                | true, value when value <= 1UL + uint64 Int64.MaxValue -> LInt(int64 value)
                | _ -> Errors.fail "3.2" p "The integer literal is out of the range of a 64-bit integer."
    token false true (position >>= literal <?> "a number")

let private number: P<Lit> =
    position .>>. magnitude
    |>> fun (p, l) ->
        if l = LInt Int64.MinValue then Errors.fail "3.2" p "The integer literal is out of the range of a 64-bit integer."
        l

/// A number after '-'.
let private negative: P<Lit> =
    magnitude
    |>> function
        | LInt n -> LInt -n
        | LFloat f -> LFloat -f
        | other -> other

/// A string literal [3.3].
let private stringLiteral: P<string> =
    let escape p : P<string> =
        let invalid: P<string> = fun _ -> Errors.fail "3.3" p "The escape sequence is not valid."
        let simple =
            anyOf "ntr\"\\"
            |>> function
                | 'n' -> "\n"
                | 't' -> "\t"
                | 'r' -> "\r"
                | c -> string c
        let codePoint =
            skipString "u{" >>. manyMinMaxSatisfy 1 6 isHex .>> skipChar '}'
            >>= fun hex ->
                let value = Int32.Parse(hex, NumberStyles.HexNumber)
                // Half of a surrogate pair is an element of a string like any other.
                if value <= 0xFFFF then preturn (string (char value))
                elif Rune.IsValid value then preturn ((Rune value).ToString())
                else invalid
        skipChar '\\' >>. (simple <|> attempt codePoint <|> invalid)
    let body p =
        // FParsec reports every kind of line break as '\n'.
        manyStrings (many1Satisfy (fun c -> c <> '"' && c <> '\\' && c <> '\n') <|> escape p)
        .>> (skipChar '"' <|> fun _ -> Errors.fail "3.3" p "The string literal is not terminated.")
    token false true (position >>= fun p -> skipChar '"' >>. body p)

let private literal: P<Lit> = number <|> (stringLiteral |>> LStr)

// ---- lookahead ----

/// Skips a bracket and everything up to the matching bracket. It only counts brackets, and skips the strings and
/// comments that could contain them. The parsers that read the text afterwards report its errors.
let private skipGroup: P<unit> =
    fun stream ->
        if stream.Peek() <> '(' then
            Reply(ReplyStatus.Error, expected "'('")
        else
            let mutable depth = 0
            let mutable first = true
            while (first || depth > 0) && not stream.IsEndOfStream do
                first <- false
                trivia stream |> ignore
                match stream.Read() with
                | '('
                | '['
                | '{' -> depth <- depth + 1
                | ')'
                | ']'
                | '}' -> depth <- depth - 1
                | '"' ->
                    while not stream.IsEndOfStream && stream.Peek() <> '"' && stream.Peek() <> '\n' && stream.Peek() <> '\r' do
                        if stream.Read() = '\\' then stream.Skip()
                    stream.Skip()
                | _ -> ()
            if depth = 0 then Reply(())
            else Reply(ReplyStatus.Error, expected "a closing bracket")

let private group: P<unit> = token true true skipGroup

/// Determines whether the '(' at the current position starts a function [3.6].
let private startsFunction: P<unit> =
    let header = group >>. optional (attempt (sym "<-" >>. followedBy (exactly "(") >>. group))
    // A '{' on a new line starts a new statement [3.4], so this uses the token parser that applies that rule.
    lookAhead (header >>. (sym "{" <|> sym "->"))

/// Determines whether the '(' at the current position starts a function type.
let private startsArrow: P<unit> = lookAhead (group >>. (sym "->" <|> sym "<-"))

/// Runs a parser, and backtracks if it fails or if its input violates a rule.
let private speculate (parser: P<'a>) : P<'a> =
    fun stream ->
        let mutable start = stream.State
        let failed () =
            stream.BacktrackTo(&start)
            Reply(ReplyStatus.Error, NoErrorMessages)
        try
            let reply = parser stream
            if reply.Status = ReplyStatus.Ok then reply else failed ()
        with CompileError _ ->
            failed ()

// ---- grammar ----

/// Omits the expectation of an optional continuation, such as an operator, so that a diagnostic lists only what
/// is required.
let private quiet (parser: P<'a>) : P<'a> =
    fun stream ->
        let before = stream.StateTag
        let reply = parser stream
        if reply.Status = ReplyStatus.Error && stream.StateTag = before then
            Reply(ReplyStatus.Error, NoErrorMessages)
        else reply

let private reject rule pos message : P<'a> = fun _ -> Errors.fail rule pos message

/// Items separated by ',', with an optional trailing ','.
let private items (close: string) (item: P<'a>) : P<'a list> = sepEndBy item (sym ",") .>> sym close

let private hasDuplicates (names: 'a list) = (List.distinct names).Length < names.Length

/// [A, B]: at least one name, without duplicates.
let private typeParameters: P<string list> =
    position .>> sym "[" .>>. items "]" upperName
    >>= fun (p, names) ->
        if names.IsEmpty then reject "3.5" p "A type parameter list cannot be empty."
        elif hasDuplicates names then reject "3.10" p "A type parameter is declared more than once."
        else preturn names

let private expression, private expressionRef = createParserForwardedToRef<Expr, State> ()
let private pattern, private patternRef = createParserForwardedToRef<Pattern, State> ()
let private typeSyntax, private typeRef = createParserForwardedToRef<TypeX, State> ()
let private resultType, private resultTypeRef = createParserForwardedToRef<TypeX, State> ()
let private postfix, private postfixRef = createParserForwardedToRef<Expr, State> ()
let private primary, private primaryRef = createParserForwardedToRef<Expr, State> ()
/// What a template inserts, with the '~' before it [7.2].
let private insertion, private insertionRef = createParserForwardedToRef<Expr, State> ()

// ---- type syntax ----

let private keyedName = attempt (lowerName .>> sym "=")

/// Gives each element its key: its label, or its position among the elements without one [3.8].
let private keys (elements: (string option * 'a) list) : (Key * 'a) list =
    let mutable position = 0
    [ for label, element in elements do
          match label with
          | Some l -> yield KLab l, element
          | None ->
              yield KPos position, element
              position <- position + 1 ]

/// An item of a set pattern or a set type.
type private SetItem<'e, 'o> =
    | Own of label: string option * 'e
    /// '..'
    | Any
    /// '..x'
    | Positions of 'o
    /// '.. = x'
    | Labels of 'o

/// An item that starts with '..' [3.8].
let private othersItem (positions: P<'o>) (labels: P<'o>) : P<SetItem<'e, 'o>> =
    sym ".."
    >>. choice
            [ sym "=" >>. labels |>> Labels
              followedBy (sym "," <|> sym ")") >>% Any
              positions |>> Positions ]

/// What the items of a set that start with '..' say, or why they are not valid.
let private othersOf (items: SetItem<'e, 'o> list) : Result<Others<'o>, string> =
    let rec check seen items =
        match items with
        | [] -> None
        | (Any | Positions _) :: _ when seen -> Some "'..' can be used only once."
        | Any :: _ :: _ -> Some "'..' must be the last item."
        | Labels _ :: _ :: _ -> Some "'.. =' must be the last item."
        | Own(None, _) :: _ when seen -> Some "Only items with a label can follow '..'."
        | Positions _ :: rest -> check true rest
        | _ :: rest -> check seen rest
    match check false items with
    | Some message -> Result.Error message
    | None ->
        Result.Ok
            { Any = items |> List.exists (function Any -> true | _ -> false)
              Positions = items |> List.tryPick (function Positions x -> Some x | _ -> None)
              Labels = items |> List.tryPick (function Labels x -> Some x | _ -> None) }

let private setType: P<TypeX> =
    let element = othersItem typeSyntax typeSyntax <|> (opt keyedName .>>. typeSyntax |>> Own)
    position .>> sym "(" .>>. items ")" element
    >>= fun (p, found) ->
        let elements = found |> List.choose (function Own(label, t) -> Some(label, t) | _ -> None)
        // A list of needs has no labels, and '..' stands before a name, in any place and any number of times.
        let variables = found |> List.choose (function Positions(TypeX(_, TName(name, []))) -> Some name | _ -> None)
        let needs = variables.Length + (elements |> List.filter (fst >> Option.isNone)).Length = found.Length
        match othersOf found with
        | Result.Error _ when needs -> preturn (TypeX(p, TNeeds(List.map snd elements, variables)))
        | Result.Error message -> reject "3.8" p message
        | Result.Ok _ when hasDuplicates (List.choose fst elements) -> reject "3.8" p "A label is used more than once."
        | Result.Ok others -> preturn (TypeX(p, TSet(keys elements, others)))

/// The input of a function type, whose parameters can have names and can be left out [4.16].
let private inputType: P<TypeX> =
    let named = attempt (lowerName .>> sym ":")
    let omissible = opt (sym "=" >>. wildcard) |>> Option.isSome
    let parameter =
        choice
            [ pipe3 named typeSyntax omissible (fun name t optional -> (None, Some name, optional, t))
              pipe3 (opt keyedName) typeSyntax omissible (fun label t optional -> (label, None, optional, t)) ]
    let element = othersItem typeSyntax typeSyntax <|> (parameter |>> fun (label, name, optional, t) -> Own(label, (name, optional, t)))
    position .>> sym "(" .>>. items ")" element
    >>= fun (p, found) ->
        let elements = found |> List.choose (function Own(label, parameter) -> Some(label, parameter) | _ -> None)
        let names = elements |> List.choose (fun (label, (name, _, _)) -> Option.orElse name label)
        match othersOf found with
        | Result.Error message -> reject "3.8" p message
        | Result.Ok _ when hasDuplicates names -> reject "3.8" p "A name or a label is used more than once."
        | Result.Ok _ when elements |> List.exists (fun (label, (name, optional, _)) -> optional && label.IsNone && name.IsNone) ->
            reject "4.16" p "Only a parameter with a name or a label can be left out."
        | Result.Ok others ->
            let keyed = keys elements
            if keyed |> List.forall (fun (_, (name, optional, _)) -> name.IsNone && not optional) then
                preturn (TypeX(p, TSet([ for key, (_, _, t) in keyed -> key, t ], others)))
            else
                let parameters = [ for key, (name, optional, t) in keyed -> key, name, optional, t ]
                preturn (TypeX(p, TParameters(parameters, others)))

let private qualifier = attempt (lowerName .>> sym ".")

/// [T, U] after a type or a function, on the same line.
let private typeArgumentsOf (argument: P<TypeX>) : P<TypeX list> =
    position .>> sameLine .>> sym "[" .>>. items "]" argument
    >>= fun (p, arguments) ->
        if arguments.IsEmpty then reject "3.5" p "A type argument list cannot be empty."
        else preturn arguments

let private typeArguments = typeArgumentsOf typeSyntax

/// The type arguments of a function, where '_' leaves one to be determined [4.10].
let private functionArguments =
    typeArgumentsOf ((position .>> wildcard |>> fun p -> TypeX(p, THole)) <|> typeSyntax)

/// A .NET type [6.3]: a name with '.', which starts with an uppercase letter. The names of modules do not.
let private dotNetType: P<TypeX> =
    let segment = many1Satisfy2L isAsciiLetter isWord "a name"
    let name =
        attempt (
            pipe2
                (many1Satisfy2L isAsciiUpper isWord "an uppercase letter")
                (many1 (attempt (pchar '.' >>. segment)))
                (fun head tail -> String.Join(".", head :: tail)))
    position .>>. token false true name |>> fun (p, name) -> TypeX(p, TForeign name)

let private primaryType: P<TypeX> =
    let qualifiedName = (qualifier .>>. typeName |>> fun (m, n) -> m + "." + n) <|> typeName
    let named =
        pipe3 position qualifiedName (opt typeArguments) (fun p name arguments ->
            TypeX(p, TName(name, defaultArg arguments [])))
    let grouped =
        pipe3 position (sym "{" >>. typeSyntax .>> sym "}") (opt typeArguments) (fun p t arguments ->
            let group = TypeX(p, TGroup t)
            match arguments with
            | None -> group
            | Some arguments -> TypeX(p, TApply(group, arguments)))
    let single =
        position .>>. (literal <|> (sym "-" >>. negative)) |>> fun (p, l) -> TypeX(p, TLiteral l)
    let inserted = position .>>. insertion |>> fun (p, e) -> TypeX(p, TInsert e)
    choice [ dotNetType; named; grouped; setType; single; inserted ] <?> "a type"

/// The members of a union, each with `&` and `-` from left to right. After the `->` of a function type, `&` starts the
/// next branch.
let private unionOf (isResult: bool) : P<TypeX> =
    let operator =
        let without = sym "-" >>% fun p a b -> TypeX(p, TWithout(a, b))
        if isResult then without else without <|> (sym "&" >>% fun p a b -> TypeX(p, TBoth(a, b)))
    let part =
        pipe3 position primaryType (many (operator .>>. primaryType)) (fun p first others ->
            others |> List.fold (fun a (make, b) -> make p a b) first)
    position .>>. sepBy1 part (sym "|")
    |>> function
        | _, [ single ] -> single
        | p, members -> TypeX(p, TOr members)

let private arrow, private arrowRef = createParserForwardedToRef<Arrow, State> ()

arrowRef.Value <-
    let requirement =
        (sym ".." >>. upperName |>> Choice2Of2) <|> (typeSyntax |>> Choice1Of2)
    let requirements = sym "<-" >>. sym "(" >>. items ")" requirement
    let output =
        (position .>> startsArrow .>>. arrow |>> fun (p, a) -> TypeX(p, TFn [ a ])) <|> unionOf true
    pipe4 inputType (opt requirements) (sym "->") output (fun input needs () output ->
        let needs = defaultArg needs []
        { Input = input
          Needs = needs |> List.choose (function Choice1Of2 t -> Some t | _ -> None)
          NeedVars = needs |> List.choose (function Choice2Of2 v -> Some v | _ -> None)
          Output = output })

/// A function type or a union, which type parameters can precede. In the result position of a function, '&' belongs
/// to the function.
let private typeWith (isResult: bool) : P<TypeX> =
    let arrows =
        if isResult then arrow |>> List.singleton else sepBy1 arrow (sym "&")
    let plain = position .>> startsArrow .>>. arrows |>> fun (p, a) -> TypeX(p, TFn a)
    let body = plain <|> unionOf isResult
    let generic = pipe3 position typeParameters body (fun p parameters t -> TypeX(p, TGeneric(parameters, t)))
    generic <|> body

typeRef.Value <- typeWith false
resultTypeRef.Value <- typeWith true

// ---- patterns ----

/// The elements of a set pattern, after '(' and up to ')'. A branch also allows a guard.
let private setPattern (p: Pos) (guard: P<Expr option>) : P<Pattern * Expr option> =
    // A name with a type can have a default, which the pattern takes when its key is not there [4.16].
    let defaulted =
        pipe2 pattern (opt (position .>> sym "=" .>>. expression)) (fun q value ->
            match value with
            | Some(at, e) -> Pattern(at, PDefault(q, e))
            | None -> q)
    let element = opt keyedName .>>. defaulted |>> Own
    let collected =
        position
        >>= fun at ->
            let annotation = opt (sym ":" >>. typeSyntax)
            let named name (t: TypeX option) =
                match t with
                | Some t -> Pattern(at, PAnn(name, t))
                | None -> Pattern(at, defaultArg (Option.map PName name) PWild)
            choice [ binderName |>> Some; wildcard >>% None ] .>>. annotation |>> fun (name, t) -> named name t
    let rec elements found =
        choice
            [ followedBy (sym ")") >>% List.rev found
              (othersItem collected collected <|> element)
              >>= fun e -> (sym "," >>. elements (e :: found)) <|> preturn (List.rev (e :: found)) ]
    pipe3 (elements []) guard (sym ")") (fun found guard () -> found, guard)
    >>= fun (found, guard) ->
        let subpatterns = found |> List.choose (function Own(label, q) -> Some(label, q) | _ -> None)
        match othersOf found with
        | Result.Error message -> reject "3.8" p message
        | Result.Ok _ when hasDuplicates (List.choose fst subpatterns) -> reject "3.8" p "A label is used more than once."
        | Result.Ok others ->
            let result = Pattern(p, PSet(keys subpatterns, others))
            // '_x' is the parameter 'x', unused.
            if hasDuplicates (Ast.patNames result |> List.map Ast.parameterName) then
                reject "3.10" p "A name is bound more than once in a pattern."
            else preturn (result, guard)

let private noGuard: P<Expr option> = preturn None

/// Set where the expressions are defined: what follows '~' [7.2].

patternRef.Value <-
    let annotated (p: Pos) (name: string option) =
        opt (sym ":" >>. typeSyntax)
        |>> fun annotation ->
            match annotation, name with
            | Some t, _ -> Pattern(p, PAnn(name, t))
            | None, Some n -> Pattern(p, PName n)
            | None, None -> Pattern(p, PWild)
    let constructed p =
        typeName .>>. (position .>> sym "(")
        >>= fun (name, open') -> setPattern open' noGuard |>> fun (q, _) -> Pattern(p, PCon(name, q))
    let qualified p =
        qualifier .>>. typeName .>>. (position .>> sym "(")
        >>= fun ((m, name), open') ->
            setPattern open' noGuard |>> fun (q, _) -> Pattern(p, PCon(m + "." + name, q))
    position
    >>= fun p ->
        choice
            [ insertion |>> fun e -> Pattern(p, PInsert e)
              literal |>> fun l -> Pattern(p, PLit l)
              attempt (sym "-" >>. negative) |>> fun l -> Pattern(p, PLit l)
              qualified p
              binderName >>= fun n -> annotated p (Some n)
              wildcard >>= fun _ -> annotated p None
              constructed p
              sym "(" >>. (setPattern p noGuard |>> fst) ]
        <?> "a pattern"

// ---- statements and blocks ----

/// A ';', or a line break that ends a statement [3.4].
let private separator: P<unit> =
    let lineBreak: P<unit> =
        fun stream ->
            let continues = symbolAt stream |> Option.exists continuations.Contains
            if lineEnds stream.UserState && not continues then
                stream.UserState <- { stream.UserState with Ends = false }
                Reply(())
            else
                Reply(ReplyStatus.Error, expected "';'")
    sym ";" <|> lineBreak

let private statement: P<Stmt> =                                                       // [3.7]
    let header = typeName .>> sym "="
    let typeDefinition =
        position .>>. speculate header .>>. typeSyntax
        |>> fun ((p, name), body) ->
            // The name stands for what is written. The parameters of a generic type are those of the definition.
            match body with
            | TypeX(_, TGeneric(parameters, inner)) -> TypeDef(p, name, parameters, inner)
            | _ -> TypeDef(p, name, [], body)
    let binding (p: Pos) (left: P<Pattern>) = left .>>. expression |>> fun (q, e) -> Let(p, q, e)
    // A statement that starts with `name :` is a binding, so report its errors.
    let annotated = lookAhead ((binderName <|> wildcard) >>. sym ":")
    let other p =
        choice
            [ annotated >>. binding p (pattern .>> sym "=")
              binding p (speculate (pattern .>> sym "="))
              expression |>> fun e -> Do(p, e) ]
    typeDefinition <|> (position >>= other)

/// Statements up to 'close', which this parser does not consume.
let private statements (close: P<unit>) : P<Stmt list> =
    let atClose = followedBy close
    skipMany separator >>. manyTill (statement .>> (atClose <|> skipMany1 separator)) atClose

let private block: P<Expr> =
    position .>> sym "{" .>>. statements (sym "}") .>> sym "}"
    >>= fun (p, body) ->
        match List.rev body with
        | Do(_, last) :: rest -> preturn (Expr(p, Block(List.rev rest, last)))
        | statement :: _ ->
            reject "3.12" (Ast.stmtPos statement) "A block must end with an expression, and this is a definition."
        | [] -> reject "3.12" p "A block must end with an expression."

// ---- expressions ----

let private set (p: Pos) (elements: Item list) : P<Expr> =                            // [3.8]
    let labels = elements |> List.choose (function Field(l, _) -> Some l | _ -> None)
    if hasDuplicates labels then reject "3.8" p "A label is used more than once."
    else preturn (Expr(p, Set elements))

let private setElements: P<Item list> =
    let element =
        choice
            [ sym ".." >>. expression |>> Spread
              keyedName .>>. expression |>> Field
              expression |>> Elem ]
    sym "(" >>. items ")" element

let private setLiteral: P<Expr> = position .>>. setElements >>= fun (p, elements) -> set p elements

let private branch: P<Branch> =
    let service = (binderName <|> wildcard) .>> sym ":" .>>. typeSyntax
    let services = sym "<-" >>. sym "(" >>. items ")" service
    let guard = opt (sym "?" >>. expression)
    let header =
        position .>> sym "("
        >>= fun p -> pipe3 (setPattern p guard) (opt services) (opt (sym "->" >>. resultType)) (fun (q, g) s r -> p, q, g, s, r)
    header
    >>= fun (p, q, guard, services, result) ->
        let services = defaultArg services []
        let names = Ast.patNames q @ [ for name, _ in services do if name <> "_" then name ]
        if hasDuplicates (List.map Ast.parameterName names) then
            reject "3.10" p "A parameter name is declared more than once."
        else
            block
            |>> fun body ->
                { BPos = p; Pat = q; Guard = guard; Services = services; Result = result; Body = body }

let private quoted (delta: int) : P<unit> = updateUserState (fun u -> { u with Quote = u.Quote + delta })

primaryRef.Value <-
    let atom p =
        choice
            [ literal |>> fun l -> Expr(p, Lit l)
              lowerName <|> typeName |>> fun n -> Expr(p, Var n)
              ignoredName >>= fun n ->
                  reject "3.10" p $"'{n}' starts with '_', which says that it is not used. To use it, name it '{n.Substring 1}'." ]
    let fn p =
        let branches = sepBy1 branch (sym "&")
        let generic = typeParameters .>>. branches
        let plain = startsFunction >>. branches |>> fun b -> [], b
        (generic <|> plain) |>> fun (parameters, branches) -> Expr(p, Fn(parameters, branches))
    let invocation p =                                                                 // [7.1] [6.1]
        let name =
            sym "@" >>. position
            >>= fun at ->
                lowerName .>>. opt (sym "." >>. lowerName)
                |>> (function
                    | alias, Some name -> alias + "." + name
                    | name, None -> name)
                <|> reject "7.1" at "Expected a macro name after '@'."
        let types = opt functionArguments |>> Option.defaultValue []
        let arguments = setElements <|> reject "7.1" p "A macro invocation requires '('."
        tuple3 name types arguments
        >>= fun (name, types, arguments) ->
            if arguments |> List.exists _.IsSpread then reject "7.1" p "A macro argument cannot be spread."
            else preturn (Expr(p, Macro(name, types, arguments)))
    let template p =                                                                   // [7.2]
        sym "`" >>. quoted 1 >>. primary .>> quoted -1 |>> fun t -> Expr(p, Quote t)
    let unquote p = insertion |>> fun e -> Expr(p, Unquote e)
    position
    >>= fun p -> choice [ atom p; block; fn p; setLiteral; invocation p; template p; unquote p ]
    <?> "an expression"

insertionRef.Value <-
    let inside =
        position .>>. getUserState
        >>= fun (p, u) ->
            if u.Quote = 0 then reject "7.2" p "'~' is valid only inside a template." else preturn ()
    // Looks for the symbol before it asks whether it is in a template, so that other text is not rejected.
    followedBy (sym "~") >>. inside >>. sym "~" >>. quoted -1 >>. postfix .>> quoted 1

postfixRef.Value <-
    let call = position .>> sameLine .>>. setElements >>= fun (p, elements) -> set p elements |>> fun d -> p, d
    let index =
        let read =
            position >>= fun p ->
                digits .>> noLetterFollows p
                >>= fun text ->
                    match Int32.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture) with
                    | true, n -> preturn (KPos n)
                    | _ -> reject "3.5" p "Expected a key after '.'."
        token false true read
    let key = (lowerName <|> typeName |>> KLab) <|> index <?> "a key"
    let instantiate = position .>>. functionArguments
    let suffix =
        (call |>> fun (p, arguments) e -> Expr(p, Call(e, arguments)))
        <|> (instantiate |>> fun (p, arguments) e -> Expr(p, Instantiate(e, arguments)))
        <|> (position .>> sym "." .>>. key |>> fun (p, k) e -> Expr(p, Get(e, k)))
    primary .>>. many (quiet suffix) |>> fun (first, suffixes) -> List.fold (fun e f -> f e) first suffixes

let private unary, private unaryRef = createParserForwardedToRef<Expr, State> ()

unaryRef.Value <-
    let negation =
        quiet (position .>> sym "-")
        >>= fun p ->
            // A negative number is a literal, so that it has a literal type.
            (negative |>> fun l -> Expr(p, Lit l))
            <|> (unary |>> fun e -> Expr(p, Call(Expr(p, Var "%neg"), Expr(p, Set [ Elem e ]))))
    negation <|> postfix

/// Rewrites a binary operator as a call. '&&' and '||' match on their left operand, so that they short-circuit.
let private binary (op: string) (p: Pos) (a: Expr) (b: Expr) : Expr =                  // [3.9]
    match op with
    | "&&"
    | "||" ->
        // A leading '%' marks the built-in True and False, which user definitions cannot hide.
        let test name =
            Pattern(p, PSet([ KPos 0, Pattern(p, PCon(name, Pattern(p, PSet([], Others.none)))) ], Others.none))
        let constant name = Expr(p, Call(Expr(p, Var name), Expr(p, Set [])))
        let branch pattern body =
            { BPos = p; Pat = pattern; Guard = None; Services = []; Result = None; Body = body }
        let branches =
            if op = "&&" then [ branch (test "%True") b; branch (test "%False") (constant "%False") ]
            else [ branch (test "%True") (constant "%True"); branch (test "%False") b ]
        Expr(p, Call(Expr(p, Fn([], branches)), Expr(p, Set [ Elem a ])))
    | _ -> Expr(p, Call(Expr(p, Var op), Expr(p, Set [ Elem a; Elem b ])))

/// One of the operators, as a function of its operands.
let private operator (ops: string list) : P<Expr -> Expr -> Expr> =
    let error = ops |> List.map (fun op -> expected $"'{op}'") |> List.reduce (fun a b -> mergeErrors a b)
    let read: P<string> =
        fun stream ->
            match symbolAt stream with
            | Some s when List.contains s ops -> Reply(s)
            | _ -> Reply(ReplyStatus.Error, error)
    position .>>. (lookAhead read >>= fun op -> sym op >>% op) |>> fun (p, op) -> binary op p

let private leftAssociative (ops: string list) (operand: P<Expr>) = chainl1 operand (quiet (operator ops))

/// Comparison operators cannot be chained.
let private nonAssociative (ops: string list) (operand: P<Expr>) : P<Expr> =
    let chained =
        (position .>> operator ops >>= fun p -> reject "3.5" p "Comparison operators cannot be chained.")
        <|> preturn ()
    operand .>>. opt (quiet (operator ops) .>>. operand .>> chained)
    |>> function
        | a, Some(combine, b) -> combine a b
        | a, None -> a

// Binary operators by precedence, tightest first [3.5].
let private disjunction: P<Expr> =
    unary
    |> leftAssociative [ "*"; "/"; "%" ]
    |> leftAssociative [ "+"; "-" ]
    |> leftAssociative [ "<>" ]
    |> nonAssociative [ "=="; "!="; "<"; "<="; ">"; ">=" ]
    |> leftAssociative [ "&&" ]
    |> leftAssociative [ "||" ]

let private pipeline: P<Expr> =
    let step =
        position .>> sym "|>" .>>. postfix
        |>> fun (p, right) left ->                                                     // [3.9]
            match right with
            | Expr(_, Call(f, Expr(_, Set arguments))) -> p, f, Elem left :: arguments
            | _ -> p, right, [ Elem left ]
    let apply left next =
        next left |> fun (p, f, arguments) -> set p arguments |>> fun d -> Expr(p, Call(f, d))
    let rec rest left = (quiet step >>= fun next -> apply left next >>= rest) <|> preturn left
    disjunction >>= rest

expressionRef.Value <-
    let give = position .>> sym "<-" .>>. postfix |>> fun (p, to') e -> Expr(p, Give(e, to'))
    pipeline .>>. many (quiet give) |>> fun (first, gives) -> List.fold (fun e f -> f e) first gives

// ---- entry points ----

/// A group of imports or exports at the start of a file. A group that '=' follows is a binding instead.
let private headerGroup (item: P<'a>) : P<'a list> =
    let group = sym "(" >>. sepEndBy1 item (sym ",") .>> sym ")" .>> notFollowedBy (exactly "=")
    skipMany separator >>. (attempt group <|> preturn [])

let private importItem: P<Import> =
    let path =
        lowerName .>>. many1 (sym "/" >>. lowerName) |>> fun (first, rest) -> String.Join("/", first :: rest)
    let names = sym "(" >>. items ")" (position .>>. (lowerName <|> typeName)) .>> sym "="
    pipe5 position (opt (attempt (lowerName .>> sym "="))) (opt names) position path (fun p alias names at path ->
        { Pos = p; At = at; Alias = alias; Names = defaultArg names []; Path = path })

let private exportItem: P<Export> =
    let all = opt (sym "(" >>. sym ".." >>. sym ")")
    pipe3 position (lowerName <|> typeName) all (fun p name all -> { Pos = p; Name = name; Constructor = all.IsSome })

let private file: P<Stmt list> =
    statements eof
    >>= fun body ->
        // A call that the compiler makes gives definitions here [7.1].
        match body |> List.tryPick (function Do(_, Expr(_, Macro _)) -> None | Do(p, _) -> Some p | _ -> None) with
        | Some p -> reject "3.12" p "Only definitions can appear at the top level of a file."
        | None -> preturn body

let private moduleFile: P<SourceFile> =
    pipe3 (headerGroup importItem) (headerGroup exportItem) file (fun imports exports body ->
        { Imports = imports; Exports = exports; Statements = body })

/// Describes the text at an index, for a diagnostic. 'ending' is what the end of the text is.
let private found (ending: string) (source: string) (index: int) =
    if index >= source.Length then ending
    else
        let sigil = if source[index] = '#' then 1 else 0
        let length = sigil + (source |> Seq.skip (index + sigil) |> Seq.takeWhile isWord |> Seq.length)
        let symbol = symbols |> Array.tryFind (fun s -> String.CompareOrdinal(source, index, s, 0, s.Length) = 0)
        match symbol with
        | _ when length > 0 -> $"'{source.Substring(index, length)}'"
        | Some s -> $"'{s}'"
        | None -> $"'{source[index]}'"

/// Converts an FParsec failure to a diagnostic.
let private report (ending: string) (fileNumber: int) (source: string) (error: ParserError) =
    let pos = { File = fileNumber; Line = int error.Position.Line; Column = int error.Position.Column }
    let index = int error.Position.Index
    let startsToken =
        index >= source.Length
        || isWord source[index]
        || source[index] = '#'
        || source[index] = '"'
        || symbols |> Array.exists (fun s -> String.CompareOrdinal(source, index, s, 0, s.Length) = 0)
    if not startsToken then Errors.fail "3.1" pos $"Unexpected character U+{int source[index]:X4}."
    else
        let messages = ErrorMessageList.ToSortedArray error.Messages
        let wanted =
            messages
            |> Array.choose (function
                | :? ErrorMessage.Expected as e -> Some e.Label
                | _ -> None)
            |> Array.distinct
        let other =
            messages
            |> Array.tryPick (function
                | :? ErrorMessage.Message as m -> Some $" {m.String}"
                | _ -> None)
        let wanted = if wanted.Length = 0 then "other input" else String.Join(" or ", wanted)
        Errors.fail "3.5" pos $"Expected {wanted}, but found {found ending source index}.{defaultArg other String.Empty}"

let private runTo (ending: string) (parser: P<'a>) (fileNumber: int) (source: string) : 'a =
    let state = { NewLine = false; Ends = false; Open = []; Quote = 0; File = fileNumber }
    match runParserOnString (trivia >>. parser .>> eof) state "" source with
    | Success(result, _, _) -> result
    | Failure(_, error, _) -> report ending fileNumber source error

let private run (parser: P<'a>) (fileNumber: int) (source: string) : 'a = runTo "the end of the file" parser fileNumber source

/// Parses a source file, which contains only definitions.
let parseFile (fileNumber: int) (source: string) : Stmt list = run file fileNumber source

/// Parses definitions and expressions, for a call that the compiler makes [7.1].
let parseText (fileNumber: int) (source: string) : Stmt list = run (statements eof) fileNumber source

/// Parses a source file that can import and export names.
let parseModule (fileNumber: int) (source: string) : SourceFile = run moduleFile fileNumber source

/// The names on the left of a definition that does not parse.
let private leftSide = Regex(@"^(?:\((?<names>[^=]*)\)|(?<names>#?\w+))\s*(?:=|:)")

/// Parses a source file as 'parseModule' does. If it has errors, each of its definitions is parsed alone, so that an
/// error in one does not hide the others. Returns also whether a name can be missing because of such an error.
///
/// A definition starts on a line that has a name or a '(' as its first character, as every one does after 'i fmt'.
let parseParts (faults: Faults) (fileNumber: int) (source: string) : SourceFile * (string -> bool) =
    try parseModule fileNumber source, (fun _ -> false)
    with CompileError(rule, message, pos) ->
        let before = faults.Count
        let lines = source.Split '\n'
        let starts (line: string) = line <> "" && (isWord line[0] || line[0] = '#' || line[0] = '(')
        let first = [| for i in 0 .. lines.Length - 1 do if starts lines[i] then yield i |]
        /// The text from one line to another, at the place that it has in the file.
        let part (from: int) (upTo: int) = String('\n', from) + String.Join("\n", lines[from .. upTo - 1])
        let missing = HashSet<string>()
        // The groups before the first definition are the imports and the exports.
        let header =
            first |> Array.takeWhile (fun i -> lines[i][0] = '(' && not (leftSide.IsMatch lines[i])) |> Array.length
        let endOf (n: int) = if n + 1 < first.Length then first[n + 1] else lines.Length
        let endingOf (n: int) = if n + 1 < first.Length then "the next definition" else "the end of the file"
        let imports, exports, known =
            if header = 0 then [], [], true
            else
                let groups = headerGroup importItem .>>. headerGroup exportItem .>> skipMany separator
                let read () =
                    let imports, exports = runTo (endingOf (header - 1)) groups fileNumber (part first[0] (endOf (header - 1)))
                    imports, exports, true
                faults.Attempt((fun () -> [], [], false), read)
        let statements =
            [ for n in header .. first.Length - 1 do
                  let text = part first[n] (endOf n)
                  let otherwise () =
                      let names = (leftSide.Match lines[first[n]]).Groups["names"].Value
                      for name in Regex.Matches(names, @"#?\w+") do missing.Add name.Value |> ignore
                      []
                  yield! faults.Attempt(otherwise, fun () -> runTo (endingOf n) file fileNumber text) ]
        // The parts are without errors, so the error is in how they are laid out.
        if faults.Count = before then faults.Add(rule, message, pos)
        { Imports = imports; Exports = exports; Statements = statements }, (fun name -> not known || missing.Contains name)

/// Parses a type, as written in a test expectation.
let parseType (source: string) : TypeX = run typeSyntax 0 source
