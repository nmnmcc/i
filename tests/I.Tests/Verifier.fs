// SPDX-License-Identifier: GPL-3.0-or-later

/// Verifies generated IL with ILVerify.
module I.Tests.Verifier

open System
open System.Collections.Generic
open System.IO
open System.Reflection
open System.Reflection.Emit
open System.Reflection.Metadata
open System.Reflection.PortableExecutable
open Xunit

/// The name with which all test programs are compiled.
[<Literal>]
let AssemblyName = "test"

type private Resolver(assembly: byte[]) =
    let readers = Dictionary<string, PEReader | null>()
    let framework = string (Path.GetDirectoryName typeof<obj>.Assembly.Location)

    let load name : PEReader | null =
        if name = AssemblyName then new PEReader(new MemoryStream(assembly))
        elif (I.Compiler.Languages.TryImage name).IsSome then
            new PEReader(new MemoryStream((I.Compiler.Languages.TryImage name).Value))
        else
            let path =
                if name = "I.Runtime" then typeof<I.Runtime.SetValue>.Assembly.Location
                elif name = "FSharp.Core" then typeof<list<int>>.Assembly.Location
                else Path.Combine(framework, name + ".dll")
            if File.Exists path then new PEReader(File.OpenRead path) else null

    member _.Resolve(name: string) =
        match readers.TryGetValue name with
        | true, reader -> reader
        | _ ->
            let reader = load name
            readers[name] <- reader
            reader

    interface ILVerify.IResolver with
        member this.ResolveAssembly name = this.Resolve(string name.Name)
        member _.ResolveModule(_, _) = null

    interface IDisposable with
        member _.Dispose() =
            for reader in readers.Values do
                match reader with
                | null -> ()
                | reader -> reader.Dispose()

/// Returns the errors in an assembly.
let verify (assembly: byte[]) : string list =
    use resolver = new Resolver(assembly)
    let verifier =
        ILVerify.Verifier(resolver, ILVerify.VerifierOptions(IncludeMetadataTokensInErrorMessages = false, SanityChecks = true))
    verifier.SetSystemModuleName(AssemblyNameInfo "System.Private.CoreLib")
    let pe = nonNull (resolver.Resolve AssemblyName)
    let metadata = pe.GetMetadataReader()
    [ for error in verifier.Verify pe do
          let where =
              if error.Method.IsNil then ""
              else
                  let m = metadata.GetMethodDefinition error.Method
                  let t = metadata.GetTypeDefinition(m.GetDeclaringType())
                  $"{metadata.GetString t.Name}.{metadata.GetString m.Name}"
          let arguments =
              match error.ErrorArguments with
              | null -> ""
              | a -> a |> Array.map (fun x -> $"{x.Name}={x.Value}") |> String.concat ", "
          $"{where}: {error.Code} {error.Message} {arguments}" ]

/// Checks that there are none.
let check (assembly: byte[]) =
    let errors = verify assembly
    if not errors.IsEmpty then Assert.Fail(String.Join("\n", errors))

/// The other tests depend on the verifier, so confirm that it detects invalid IL.
[<Fact>]
let ``The verifier rejects invalid IL`` () =
    let builder = PersistedAssemblyBuilder(Reflection.AssemblyName AssemblyName, typeof<obj>.Assembly)
    let t = builder.DefineDynamicModule(AssemblyName).DefineType("T", TypeAttributes.Public)
    let m = t.DefineMethod("Bad", MethodAttributes.Public ||| MethodAttributes.Static, typeof<string>, Type.EmptyTypes)
    let il = m.GetILGenerator()
    il.Emit(OpCodes.Newobj, nonNull (typeof<obj>.GetConstructor Type.EmptyTypes))
    il.Emit OpCodes.Ret
    t.CreateType() |> ignore
    use stream = new MemoryStream()
    builder.Save stream
    let error = Assert.Single(verify (stream.ToArray()))
    Assert.Contains("StackUnexpected", error)
