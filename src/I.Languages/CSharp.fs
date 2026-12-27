// SPDX-License-Identifier: GPL-3.0-or-later

/// A C# region holds the members of a static class. Leading 'using' directives are outside the class.
namespace I.Languages

open System
open System.Collections.Generic
open System.IO
open System.Text
open Microsoft.CodeAnalysis
open Microsoft.CodeAnalysis.CSharp
open Microsoft.CodeAnalysis.CSharp.Syntax
open Microsoft.CodeAnalysis.Completion
open Microsoft.CodeAnalysis.FindSymbols
open Microsoft.CodeAnalysis.QuickInfo
open Microsoft.CodeAnalysis.Text
open I.Compiler

module private CSharpSource =
    /// The namespace of the class of a region.
    [<Literal>]
    let scope = "Regions"

    let private listed (generics: string seq) = if Seq.isEmpty generics then "" else $"""<{String.Join(", ", generics)}>"""

    let private applied (generic': Type) (arguments: string seq) : string =
        $"global::{(nonNull generic'.FullName).Split('`')[0]}{listed arguments}"

    let rec typeName (t: Type) : string =
        if t = typeof<Void> then "void"
        elif t.IsArray then typeName (nonNull (t.GetElementType())) + "[]"
        elif t.IsGenericType then applied t (Seq.map typeName (t.GetGenericArguments()))
        else "global::" + (nonNull t.FullName).Replace('+', '.')

    let rec written (t: ForeignType) : string =
        match t with
        | Value t -> typeName t
        | Generic name -> name
        | Applied(generic', arguments) -> applied generic' (List.map written arguments)

    let conversions () =
        let switch target value (cases: string list) = $"""{value} switch {{ {String.Join(", ", cases)}, _ => default({written target}) }}"""
        Generics.Conversions
            { Type = written
              Box = fun value -> $"(object){value}"
              Unbox = fun t value -> $"({written t})global::I.Runtime.Conversions.ToClr({value}, typeof({written t}))"
              Elements = fun count body -> body [ for i in 1 .. count -> $"x.Item{i}" ]
              New = fun t arguments -> $"""new {written t}({String.Join(", ", arguments)})"""
              Function =
                fun t count body ->
                    let names = [ for i in 0 .. count - 1 -> $"p{i}" ]
                    $"""new {written t}(({String.Join(", ", names)}) => {body names})"""
              Cases = fun target value cases -> switch target value [ for t, result in cases -> $"""{written t} c => {result "c"}""" ]
              Named = fun _ _ -> invalidOp "C# has no unions of its own."
              Call = fun name generics value -> $"{name}{listed generics}({value})"
              Define =
                fun name generics from upTo body -> $"private static {written upTo} {name}{listed generics}({written from} x) => {body};" }

    /// Returns the source, and the number of the generated line, from 0, of each line of the region. Editors ask for
    /// the source without '#line' directives.
    let generate (directives: bool) (region: Region) (imports: ImportedFunction list) (className: string) : string * int[] =
        let source = StringBuilder()
        let mutable count = 0
        let placed = Collections.Generic.List<int>()
        let line (text: string) =
            source.Append(text).Append('\n') |> ignore
            count <- count + 1
        let user (text: string) =
            placed.Add count
            line text
        let lines = region.Text.Split '\n'
        let isHeader (l: string) =
            let l = l.Trim()
            l = "" || l.StartsWith("//", StringComparison.Ordinal)
            || (l.StartsWith("using ", StringComparison.Ordinal) && l.EndsWith(';') && not (l.Contains '('))
        let header = lines |> Array.takeWhile isHeader
        let at (number: int) = if directives then line $"#line {number} \"{region.Path}\""
        let back () = if directives then line "#line default"
        // With this name, the attribute is also clear to a region that uses the whole namespace.
        line "using NeedAttribute = global::I.Runtime.NeedAttribute;"
        // What the region uses is nearer than the types of i, which have no namespace, so they hide no name of .NET.
        line $"namespace {scope}"
        line "{"
        at region.Line
        for l in header do user l
        back ()
        line $"public static class {className}"
        line "{"
        let delegateType (i: ImportedFunction) =
            let types = [ for t in i.Parameters -> typeName (ForeignTypes.erased t) ]
            if i.Result <> Value typeof<Void> then
                $"""global::System.Func<{String.Join(", ", types @ [ typeName (ForeignTypes.erased i.Result) ])}>"""
            elif types.IsEmpty then "global::System.Action"
            else $"""global::System.Action<{String.Join(", ", types)}>"""
        // The i functions are members of 'I', so their names cannot hide the types of .NET.
        if not imports.IsEmpty then
            let conversions = conversions ()
            line "    private static class I"
            line "    {"
            for n, i in List.indexed imports do
                let declared = String.Join(", ", [ for m, t in List.indexed i.Parameters -> $"{written t} a{m}" ])
                let passed = String.Join(", ", [ for m, t in List.indexed i.Parameters -> conversions.Convert true t $"a{m}" ])
                let result = conversions.Convert false i.Result $"iImport{n}({passed})"
                line $"        internal static {delegateType i} iImport{n};"
                line $"        public static {written i.Result} @{Names.pascal i.Name}{listed i.Generics}({declared}) => {result};"
            for conversion in conversions.Functions do line $"        {conversion}"
            line "    }"
            let declared = String.Join(", ", [ for n, i in List.indexed imports -> $"{delegateType i} a{n}" ])
            let assignments = String.Join(" ", [ for n in 0 .. imports.Length - 1 -> $"I.iImport{n} = a{n};" ])
            line $"    public static void iBind({declared}) {{ {assignments} }}"
        at (region.Line + header.Length)
        for l in Array.skip header.Length lines do user l
        back ()
        line "}"
        line "}"
        source.ToString(), placed.ToArray()

type CSharp() =
    interface ILanguage with
        member _.Name = "C#"

        member _.Frameworks region = Host.frameworks region

        member _.Spelling name = Names.pascal name

        member _.Unions = []

        member _.Compile(region, imports, references) =
            if imports |> List.exists (fun i -> Names.pascal i.Name = "I") then
                failHere "6.4" "An i function named 'i' cannot be called from C#, because 'I' is the class of the i functions."
            let id = Host.identifier region imports references
            let className = "Region" + id
            let image = Host.image ("i.csharp." + id) (fun () -> CSharp.Emit(region, imports, references, id, className))
            Host.compiled region image $"{CSharpSource.scope}.{className}" (not imports.IsEmpty)

    static member private Emit
        (region: Region, imports: ImportedFunction list, references: string list, id: string, className: string)
        : byte[] =
        let text, _ = CSharpSource.generate true region imports className
        let metadata =
            [ for path in Host.references references (Host.frameworks region) -> MetadataReference.CreateFromFile path :> MetadataReference ]
        let compilation =
            CSharpCompilation.Create(
                "i.csharp." + id,
                // A method that waits is one of the runtime, as those of i are, instead of a class that the compiler makes.
                [ CSharpSyntaxTree.ParseText(text, CSharpParseOptions.Default.WithFeatures [ KeyValuePair("runtime-async", "on") ]) ],
                metadata,
                CSharpCompilationOptions(OutputKind.DynamicallyLinkedLibrary, optimizationLevel = OptimizationLevel.Release)
                    // A 'switch' expression that leaves a value out would only fail when it gets that value.
                    .WithSpecificDiagnosticOptions [ KeyValuePair("CS8509", ReportDiagnostic.Error) ])
        use stream = new MemoryStream()
        let result = compilation.Emit stream
        /// An error at a place of the compilation, or at the start of the region if the place is in the generated code.
        let failure (location: Location) (message: string) =
            let span = location.GetMappedLineSpan()
            let at = span.StartLinePosition
            let inside = span.Path = region.Path
            { Rule = "6.4"
              Message = message
              Line = (if inside then at.Line + 1 else region.Line)
              Column = (if inside then at.Character + 1 else 1) }
        if not result.Success then
            raise (
                RegionError
                    [ for error in result.Diagnostics do
                          if error.Severity = DiagnosticSeverity.Error then
                              let message = error.GetMessage Globalization.CultureInfo.InvariantCulture
                              failure error.Location $"{error.Id}: {message}" ]
            )
        // An i name stands for one function, so an exported function cannot be overloaded.
        let exported =
            (nonNull (compilation.GetTypeByMetadataName $"{CSharpSource.scope}.{className}")).GetMembers()
            |> Seq.choose (function
                | :? IMethodSymbol as m when
                    m.MethodKind = MethodKind.Ordinary && m.IsStatic && m.DeclaredAccessibility = Accessibility.Public
                    ->
                    Some m
                | _ -> None)
        match
            [ for name, methods in exported |> Seq.groupBy (fun m -> m.Name) do
                  match Seq.tryItem 1 methods with
                  | Some second ->
                      failure second.Locations[0] $"'{name}' is overloaded, and an exported function cannot be."
                  | None -> () ]
        with
        | [] -> stream.ToArray()
        | errors -> raise (RegionError errors)

    /// Opens the source of a region as a document of a workspace, and passes it with the position of the cursor.
    member private _.Edit
        (region: Region, imports, references, line: int, column: int, ask: Document -> int -> 'a)
        : 'a option =
        let text, placed = CSharpSource.generate false region imports "Region"
        let index = line - region.Line
        if index < 0 || index >= placed.Length then None
        else
            use workspace = new AdhocWorkspace()
            let metadata =
                [ for path in Host.references references (Host.frameworks region) -> MetadataReference.CreateFromFile path :> MetadataReference ]
            let project =
                workspace
                    .AddProject("region", LanguageNames.CSharp)
                    .WithMetadataReferences(metadata)
                    .WithCompilationOptions(CSharpCompilationOptions OutputKind.DynamicallyLinkedLibrary)
            let document = project.AddDocument("region.cs", SourceText.From text)
            let lines = (SourceText.From text).Lines
            let target = lines[placed[index]]
            Some(ask document (min (target.Start + column - 1) target.End))

    interface ILanguageService with
        member _.Definitions(region) =
            let text, placed = CSharpSource.generate false region [] "Region"
            let members =
                (CSharpSyntaxTree.ParseText text).GetRoot().DescendantNodes()
                |> Seq.choose (function :? ClassDeclarationSyntax as c when c.Identifier.Text = "Region" -> Some c.Members | _ -> None)
                |> Seq.concat
            [ for m in members do
                  match m with
                  | :? MethodDeclarationSyntax as m when m.Modifiers.Any SyntaxKind.PublicKeyword && m.Modifiers.Any SyntaxKind.StaticKeyword ->
                      let at = m.Identifier.GetLocation().GetLineSpan().StartLinePosition
                      match Array.IndexOf(placed, at.Line) with
                      | -1 -> ()
                      | index -> yield m.Identifier.Text, region.Line + index, at.Character + 1
                  | _ -> () ]

        member _.Types(region, isType) =
            let text, placed = CSharpSource.generate false region [] "Region"
            let nodes = List.ofSeq ((CSharpSyntaxTree.ParseText text).GetRoot().DescendantNodes())
            let opened = [ for node in nodes do match node with :? UsingDirectiveSyntax as opened -> string opened.Name | _ -> () ]
            /// The types that the region declares, and its type parameters, by their names and how many type parameters
            /// each has. A name of one of them is not one of i.
            let declared =
                let parameters (list: TypeParameterListSyntax | null) =
                    match list with null -> 0 | list -> list.Parameters.Count
                set
                    [ for node in nodes do
                          match node with
                          | :? TypeDeclarationSyntax as t -> yield t.Identifier.Text, parameters t.TypeParameterList
                          | :? DelegateDeclarationSyntax as d -> yield d.Identifier.Text, parameters d.TypeParameterList
                          | :? EnumDeclarationSyntax as e -> yield e.Identifier.Text, 0
                          | :? TypeParameterSyntax as p -> yield p.Identifier.Text, 0
                          | _ -> () ]
            /// Whether a name can be one of i. The parts of 'global::Name' are an alias and a name.
            let isOwn (name: SimpleNameSyntax) =
                let arity = match name with :? GenericNameSyntax as generic -> generic.Arity | _ -> 0
                not (declared.Contains(name.Identifier.Text, arity)) &&
                match name.Parent with
                | :? MemberAccessExpressionSyntax as access when obj.ReferenceEquals(access.Name, name) -> false
                | :? QualifiedNameSyntax as qualified when obj.ReferenceEquals(qualified.Right, name) -> false
                | :? AliasQualifiedNameSyntax as qualified -> obj.ReferenceEquals(qualified.Name, name)
                | _ -> not (Interop.isOpened opened [ arity ] name.Identifier.Text)
            [ for node in nodes do
                  match node with
                  | :? SimpleNameSyntax as name when isType name.Identifier.Text && isOwn name ->
                      let at = name.Identifier.GetLocation().GetLineSpan().StartLinePosition
                      match Array.IndexOf(placed, at.Line) with
                      | -1 -> ()
                      | index -> yield name.Identifier.Text, region.Line + index, at.Character + 1
                  | _ -> () ]

        member _.Fields(region, imports, references) =
            Host.fields region imports references (fun () ->
                let text, placed = CSharpSource.generate false region imports "Region"
                let tree = CSharpSyntaxTree.ParseText(text, CSharpParseOptions.Default.WithFeatures [ KeyValuePair("runtime-async", "on") ])
                let metadata =
                    [ for path in Host.references references (Host.frameworks region) -> MetadataReference.CreateFromFile path :> MetadataReference ]
                let options = CSharpCompilationOptions OutputKind.DynamicallyLinkedLibrary
                let model = CSharpCompilation.Create("fields", [ tree ], metadata, options).GetSemanticModel(tree, false)
                [ for node in tree.GetRoot().DescendantNodes() do
                      match node with
                      | :? SimpleNameSyntax as name ->
                          match model.GetSymbolInfo(name).Symbol with
                          | :? IFieldSymbol as field when field.ContainingAssembly.Name.StartsWith("i.types.", StringComparison.Ordinal) ->
                              let at = name.Identifier.GetLocation().GetLineSpan().StartLinePosition
                              match Array.IndexOf(placed, at.Line) with
                              | -1 -> ()
                              | index -> yield name.Identifier.Text, field.ContainingType.Name, region.Line + index, at.Character + 1
                          | _ -> ()
                      | _ -> () ])

        member this.Complete(region, imports, references, line, column) =
            this.Edit(region, imports, references, line, column, fun document position ->
                let service = nonNull (CompletionService.GetService document)
                let found = service.GetCompletionsAsync(document, position).Result
                if isNull (box found) then []
                else
                    [ for item in found.ItemsList ->
                        { Label = item.DisplayText
                          Kind =
                            (if item.Tags.Contains "Method" then "function"
                             elif item.Tags.Contains "Keyword" then "keyword"
                             elif item.Tags.Contains "Class" || item.Tags.Contains "Structure" then "type"
                             else "member") } ])
            |> Option.defaultValue []

        member this.Hover(region, imports, references, line, column) =
            this.Edit(region, imports, references, line, column, fun document position ->
                let service = nonNull (QuickInfoService.GetService document)
                match service.GetQuickInfoAsync(document, position).Result with
                | null -> None
                | info -> Some(String.Join("\n", [ for section in info.Sections -> section.Text ])))
            |> Option.flatten

        member this.Definition(region, imports, references, line, column) =
            let _, placed = CSharpSource.generate false region imports "Region"
            this.Edit(region, imports, references, line, column, fun document position ->
                let symbol = SymbolFinder.FindSymbolAtPositionAsync(document, position).Result
                if isNull (box symbol) then None
                else
                    match symbol.Locations |> Seq.tryFind (fun l -> l.IsInSource) with
                    | None -> None
                    | Some location ->
                        let at = location.GetLineSpan().StartLinePosition
                        match Array.IndexOf(placed, at.Line) with
                        | -1 ->
                            imports
                            |> List.tryFind (fun i -> Names.pascal i.Name = symbol.Name)
                            |> Option.map (fun i -> Imported i.Name)
                        | index -> Some(InRegion(region.Line + index, at.Character + 1)))
            |> Option.flatten

        member this.References(region, imports, references, line, column) =
            let _, placed = CSharpSource.generate false region imports "Region"
            this.Edit(region, imports, references, line, column, fun document position ->
                let symbol = SymbolFinder.FindSymbolAtPositionAsync(document, position).Result
                if isNull (box symbol) then []
                else
                    [ for found in SymbolFinder.FindReferencesAsync(symbol, document.Project.Solution).Result do
                          for location in found.Definition.Locations do
                              if location.IsInSource then yield location
                          for reference in found.Locations -> reference.Location ]
                    |> List.choose (fun location ->
                        let at = location.GetLineSpan().StartLinePosition
                        match Array.IndexOf(placed, at.Line) with
                        | -1 -> None
                        | index -> Some(region.Line + index, at.Character + 1))
                    |> List.distinct)
            |> Option.defaultValue []
