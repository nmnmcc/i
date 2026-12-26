// SPDX-License-Identifier: GPL-3.0-or-later

/// The .NET structs that stand for nominal set types in foreign regions [6.4]. A struct is a value, as the set is: who has it
/// can change it, and changes nothing that anybody else has. Every region of a program refers to the same struct, so each is
/// in a generated assembly of its own.
module I.Compiler.Records

open System
open System.Collections.Generic
open System.IO
open System.Reflection
open System.Reflection.Emit
open System.Security.Cryptography
open System.Text

type Record =
    { Type: Type
      /// The internal name of the nominal type.
      Name: string
      /// The assembly on disk, for the compilers of regions.
      Path: string }

let private records = Dictionary<Type, Record>()

let tryFind (t: Type) : Record option =
    lock records (fun () ->
        match records.TryGetValue t with
        | true, r -> Some r
        | _ -> None)

/// The name of the struct of a nominal type.
let structName (name: string) = (Modules.display name).TrimStart '#'

/// Returns the struct of a nominal type whose fields have these names and .NET types.
let declare (name: string) (fields: (string * Type) list) : Record =
    let signature = String.Join(";", [ for n, t in fields -> $"{n}:{t.AssemblyQualifiedName}" ])
    let hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes $"struct {name}|{signature}"), 0, 8)
    let assemblyName = "i.types." + hash
    let builder = PersistedAssemblyBuilder(AssemblyName assemblyName, typeof<obj>.Assembly)
    let t =
        builder
            .DefineDynamicModule(assemblyName)
            .DefineType(
                structName name,
                TypeAttributes.Public ||| TypeAttributes.Sealed ||| TypeAttributes.SequentialLayout,
                typeof<ValueType>)
    let defined = [ for n, fieldType in fields -> t.DefineField(n, fieldType, FieldAttributes.Public) ]
    let constructor =
        t.DefineConstructor(MethodAttributes.Public, CallingConventions.Standard, Array.ofList (List.map snd fields))
    fields |> List.iteri (fun i (n, _) -> constructor.DefineParameter(i + 1, ParameterAttributes.None, n) |> ignore)
    let il = constructor.GetILGenerator()
    defined |> List.iteri (fun i field ->
        il.Emit OpCodes.Ldarg_0
        il.Emit(OpCodes.Ldarg, int16 (i + 1))
        il.Emit(OpCodes.Stfld, field))
    il.Emit OpCodes.Ret
    t.CreateType() |> ignore
    use stream = new MemoryStream()
    builder.Save stream
    let image = stream.ToArray()
    let directory = Path.Combine(Path.GetTempPath(), "i-types")
    Directory.CreateDirectory directory |> ignore
    let path = Path.Combine(directory, assemblyName + ".dll")
    // Other compilations can write the same struct at the same time, so the file appears whole or not at all.
    if not (File.Exists path) then
        let temporary = Path.Combine(directory, Path.GetRandomFileName())
        File.WriteAllBytes(temporary, image)
        try File.Move(temporary, path)
        with :? IOException when File.Exists path -> File.Delete temporary
    let record =
        { Type = nonNull ((Languages.Load image).GetType(structName name))
          Name = name
          Path = path }
    lock records (fun () -> records[record.Type] <- record)
    record
