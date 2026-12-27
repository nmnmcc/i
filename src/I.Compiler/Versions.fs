// SPDX-License-Identifier: GPL-3.0-or-later

/// Ranges of versions, as npm writes them, such as '^1.2.0', '~1.2', '>=1.0.0 <1.5.0', or '1.x || 2.x'. The package
/// manager reads them with the same rules; 'tests/ranges.txt' holds the cases that both pass.
module I.Compiler.Versions

open System
open System.Text.RegularExpressions
open NuGet.Versioning

/// A version such as '1.2.0' or '1.2.0-rc.1'.
let tryVersion (text: string) : NuGetVersion option =
    let mutable parsed: NuGetVersion | null = null
    if Regex.IsMatch(text, @"^\d+\.\d+\.\d+(\.\d+)?(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$")
       && NuGetVersion.TryParse(text, &parsed)
    then Some(nonNull parsed)
    else None

/// The versions between two bounds, each with whether it is one of them. A missing bound takes every version.
type Interval =
    { Lower: (NuGetVersion * bool) option
      Upper: (NuGetVersion * bool) option
      /// The versions, without a pre-release, whose pre-releases the range names, and therefore takes.
      Prereleases: (int * int * int) list }

/// A range is the union of intervals, which '||' separates.
type Range = Interval list

let private every = { Lower = None; Upper = None; Prereleases = [] }

/// The higher of two lower bounds, or with 'sign' -1 the lower of two upper bounds.
let private tighter (sign: int) (left: (NuGetVersion * bool) option) (right: (NuGetVersion * bool) option) =
    match left, right with
    | None, other
    | other, None -> other
    | Some(a, inclusiveA), Some(b, inclusiveB) ->
        let order = sign * VersionComparer.Default.Compare(a, b)
        if order > 0 then left
        elif order < 0 then right
        else Some(a, inclusiveA && inclusiveB)

/// What both intervals take.
let intersect (left: Interval) (right: Interval) : Interval =
    { Lower = tighter 1 left.Lower right.Lower
      Upper = tighter -1 left.Upper right.Upper
      Prereleases = List.distinct (left.Prereleases @ right.Prereleases) }

/// Whether no version is between the bounds.
let isEmpty (interval: Interval) =
    match interval.Lower, interval.Upper with
    | Some(low, lowInclusive), Some(high, highInclusive) ->
        let order = VersionComparer.Default.Compare(low, high)
        order > 0 || order = 0 && not (lowInclusive && highInclusive)
    | _ -> false

/// The parts of a version in a comparator, such as '1.2' or '1.x'. A missing part takes every number.
type private Partial =
    { Major: int option
      Minor: int option
      Patch: int option
      Written: NuGetVersion option }

let private number = @"(\*|x|X|\d+)"

let private comparator =
    Regex($@"^(\^|~|>=|<=|>|<|=)?v?{number}(\.{number}(\.{number}(\.\d+)?(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?)?)?$")

let private partialOf (text: string) (groups: GroupCollection) : Partial option =
    let part (group: Group) =
        match group.Value with
        | ""
        | "*"
        | "x"
        | "X" -> Some None
        | digits ->
            match Int32.TryParse digits with
            | true, value -> Some(Some value)
            | _ -> None
    match part groups[2], part groups[4], part groups[6] with
    | Some major, Some minor, Some patch ->
        let minor = if major.IsNone then None else minor
        let patch = if minor.IsNone then None else patch
        // Only a whole version has a pre-release or a build.
        if patch.IsNone && (groups[8].Success || groups[9].Success) then None
        elif patch.IsSome then
            let written = Regex.Replace(text, @"^(\^|~|>=|<=|>|<|=)?v?", "")
            tryVersion written |> Option.map (fun v -> { Major = major; Minor = minor; Patch = patch; Written = Some v })
        else Some { Major = major; Minor = minor; Patch = patch; Written = None }
    | _ -> None

let private version (major: int) (minor: int) (patch: int) = NuGetVersion(major, minor, patch)

/// The lowest version of a partial one.
let private floor (p: Partial) =
    defaultArg p.Written (version (defaultArg p.Major 0) (defaultArg p.Minor 0) (defaultArg p.Patch 0))

/// The first version after those of a partial one, or None if every version is one of them.
let private above (p: Partial) =
    match p.Major, p.Minor with
    | None, _ -> None
    | Some major, None -> Some(version (major + 1) 0 0)
    | Some major, Some minor -> Some(version major (minor + 1) 0)

let private interval (op: string) (p: Partial) : Interval =
    let from = if p.Major.IsNone then None else Some(floor p, true)
    let below (bound: NuGetVersion option) = bound |> Option.map (fun v -> v, false)
    let bounds =
        match op with
        | "^" ->
            match p.Major, p.Minor, p.Patch with
            | None, _, _ -> every
            | Some major, minor, patch ->
                let next =
                    match minor, patch with
                    | _ when major > 0 -> version (major + 1) 0 0
                    | None, _ -> version 1 0 0
                    | Some minor, _ when minor > 0 -> version 0 (minor + 1) 0
                    | Some _, None -> version 0 1 0
                    | Some _, Some patch -> version 0 0 (patch + 1)
                { every with Lower = from; Upper = Some(next, false) }
        | "~" ->
            match p.Major, p.Minor with
            | None, _ -> every
            | Some major, None -> { every with Lower = from; Upper = Some(version (major + 1) 0 0, false) }
            | Some major, Some minor -> { every with Lower = from; Upper = Some(version major (minor + 1) 0, false) }
        | ">=" -> { every with Lower = from }
        | ">" ->
            match p.Patch, above p with
            | Some _, _ -> { every with Lower = Some(floor p, false) }
            | None, Some next -> { every with Lower = Some(next, true) }
            // '>*' takes nothing, as in npm: no version is after every version.
            | None, None -> { every with Lower = Some(floor p, false); Upper = Some(floor p, false) }
        | "<" -> { every with Upper = Some(floor p, false) }
        | "<=" ->
            match p.Patch with
            | Some _ -> { every with Upper = Some(floor p, true) }
            | None -> { every with Upper = below (above p) }
        | _ ->
            match p.Patch with
            | Some _ -> { every with Lower = from; Upper = Some(floor p, true) }
            | None -> { every with Lower = from; Upper = below (above p) }
    match p.Written with
    | Some v when v.IsPrerelease -> { bounds with Prereleases = [ v.Major, v.Minor, v.Patch ] }
    | _ -> bounds

/// The range that a text writes, or None if it writes none.
let parse (text: string) : Range option =
    let sets = text.Split "||"
    let parsed =
        [ for set in sets do
              // An operator can stand apart from its version, as in '>= 1.2.0'.
              let tokens =
                  Regex.Replace(set.Trim(), @"(\^|~|>=|<=|>|<|=)\s+", "$1").Split([| ' '; '\t' |], StringSplitOptions.RemoveEmptyEntries)
              yield
                  tokens
                  |> Array.fold
                      (fun (found: Interval option) token ->
                          match found, comparator.Match token with
                          | Some found, m when m.Success ->
                              partialOf token m.Groups |> Option.map (fun p -> intersect found (interval m.Groups[1].Value p))
                          | _ -> None)
                      (Some every) ]
    if List.forall Option.isSome parsed then Some(List.map Option.get parsed) else None

/// The order of semantic versioning. The parts of a pre-release compare as numbers, or as text with its case, as npm and
/// the package manager compare them; NuGet ignores the case.
let private order (left: NuGetVersion) (right: NuGetVersion) : int =
    let core = compare (left.Major, left.Minor, left.Patch, left.Revision) (right.Major, right.Minor, right.Patch, right.Revision)
    let part (a: string) (b: string) =
        let isNumber (text: string) = text.Length > 0 && Seq.forall Char.IsAsciiDigit text
        match isNumber a, isNumber b with
        // Without leading zeros, which a version does not have, the longer number is the greater one.
        | true, true -> if a.Length <> b.Length then compare a.Length b.Length else String.CompareOrdinal(a, b)
        | true, false -> -1
        | false, true -> 1
        | false, false -> String.CompareOrdinal(a, b)
    if core <> 0 then sign core
    else
        match List.ofSeq left.ReleaseLabels, List.ofSeq right.ReleaseLabels with
        | [], [] -> 0
        | [], _ -> 1
        | _, [] -> -1
        | a, b ->
            match Seq.map2 part a b |> Seq.tryFind ((<>) 0) with
            | Some difference -> sign difference
            | None -> sign (compare a.Length b.Length)

/// Whether a range takes a version. A pre-release is one of those only if the range names a pre-release of it.
let matches (range: Range) (v: NuGetVersion) =
    range
    |> List.exists (fun interval ->
        let low =
            match interval.Lower with
            | Some(bound, inclusive) ->
                let difference = order v bound
                difference > 0 || inclusive && difference = 0
            | None -> true
        let high =
            match interval.Upper with
            | Some(bound, inclusive) ->
                let difference = order v bound
                difference < 0 || inclusive && difference = 0
            | None -> true
        low && high && (not v.IsPrerelease || List.contains (v.Major, v.Minor, v.Patch) interval.Prereleases))

/// The range of NuGet that takes what an interval takes.
let toNuGet (interval: Interval) : string =
    match interval.Lower, interval.Upper with
    | None, None -> "*"
    | Some(low, true), None -> low.ToNormalizedString()
    | Some(low, true), Some(high, true) when VersionComparer.Default.Compare(low, high) = 0 -> $"[{low.ToNormalizedString()}]"
    | lower, upper ->
        let lower, opening =
            match lower with
            | Some(v, inclusive) -> v.ToNormalizedString(), (if inclusive then "[" else "(")
            | None -> "", "("
        let upper, closing =
            match upper with
            | Some(v, inclusive) -> v.ToNormalizedString(), (if inclusive then "]" else ")")
            | None -> "", ")"
        $"{opening}{lower},{upper}{closing}"
