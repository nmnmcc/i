// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Procedures as the methods of a service: their definitions, and how their data becomes messages.
//
// Not for other packages: import 'std/rpc/grpc'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/protobuf,
	std/data/protobuf/definitions,
	std/data/protobuf/derived,
	std/data/protobuf/formats,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/grpc/statuses,
)

(
	#Wire(..),
	derived_from,
	wire_of,
	status_for,
	failed_for,
)

// A #Wire is how the calls of a procedure are written: the path of its method, and the formats of its messages.
#Wire = (path = String, input = formats.#Format, output = formats.#Format, refusals = Array[#Refusal])

// A #Refusal is an error of a procedure: the name of its case and its status, and the message that carries it.
// 'is_case' says whether it is one of several.
#Refusal = (name = String, status = Int, is_case = Bool, type = String, format = formats.#Format)

// Case is an error before it has a message.
Case = (name = String, status = Int, is_case = Bool, shape = schemas.Shape)

cases_of = (about : rpc.#About) -> Array[Case] {
	arrays.flat_map(about.errors, ((status : Int, shape : schemas.Shape)) -> Array[Case] {
		schemas.plain(shape)
		|> (schemas.#Union(cases)) {
			arrays.map(cases, ((name : String, case_shape : schemas.Shape)) -> Case {
				(name = name, status = status, is_case = #True(), shape = case_shape)
			})
		}
		 & (_) {
			name = schemas.shape_name(shape)
				|> options.map(definitions.to_pascal_case)
				|> options.default_value(method_name(about) <> "Error")
			arrays.of((name = name, status = status, is_case = #False(), shape = shape))
		 }
	})
}

method_name = (about : rpc.#About) -> String { definitions.to_pascal_case(about.name) }

// derived_from returns the definitions of a service with these procedures. A message that has no name of its own has
// that of the method, such as 'FindBookRequest'.
derived_from = (service : String, abouts : Array[rpc.#About]) -> definitions.#Registry {
	(derived_definitions, methods) = derived.making(definitions.owner_of(service), (making : derived.#Making) -> Array[definitions.#Method] {
		arrays.map(abouts, (about : rpc.#About) -> definitions.#Method {
			name = method_name(about)
			input = derived.message_of(making, about.input, name <> "Request")
			output = derived.message_of(making, about.output, name <> "Response")
			errors = arrays.map(cases_of(about), (case : Case) -> String {
				_ = derived.message_of(making, case.shape, case.name)
				case.name <> " (" <> statuses.name_of(statuses.code_of(case.status)) <> ")"
			})
			listed = @if(arrays.is_empty(errors), "", "Errors: " <> strings.join(errors, ", ") <> ".")
			definitions.#Method(
				name            = name,
				comment         = strings.join(arrays.filter(arrays.of(about.summary, listed), (line : String) -> Bool { line != "" }), "\n"),
				input           = input,
				output          = output,
				sends_several   = #False(),
				answers_several = about.kind == "subscription",
				is_query        = about.kind == "query",
			)
		})
	})
	services = maps.from_array(arrays.of((service, definitions.#Service(name = service, comment = "", order = 0, methods = methods))))
	definitions.#Registry(..derived_definitions, services = services)
}

// wire_of returns how a procedure is called that is a method of a service. It panics if the definition of the method is
// not what the procedure needs; 'function' is what the panic names.
wire_of = (registry : definitions.#Registry, service : String, about : rpc.#About, function : String) -> #Wire {
	wrong = (message : String) -> Never { panic(function <> ": " <> message) }
	declared = options.default_with(maps.get(registry.services, service), () {
		wrong("the definitions have no service '" <> service <> "'.")
	})
	found = arrays.find(declared.methods, (method : definitions.#Method) -> Bool { definitions.is_same(method.name, about.name) })
	method = options.default_with(found, () { wrong("the service '" <> service <> "' has no method for '" <> about.name <> "'.") })
	@if(method.sends_several, wrong("the method '" <> method.name <> "' takes several messages, which no procedure does."), ())
	@if(
		method.answers_several == { about.kind == "subscription" },
		(),
		wrong("'" <> about.name <> "' is a " <> about.kind <> ", which does not fit how many messages '" <> method.name <> "' answers with."),
	)
	package = definitions.package_of(registry, service)
	refusals = arrays.choose(cases_of(about), (case : Case) -> Option[#Refusal] {
		full_name = definitions.within(package, case.name)
		// Definitions of others do not say what is raised. Then an error is only its code.
		@if(
			maps.contains_key(registry.messages, full_name),
			#Some(#Refusal(
				name    = case.name,
				status  = case.status,
				is_case = case.is_case,
				type    = full_name,
				format  = formats.format_of(registry, case.shape, full_name),
			)),
			#None(),
		)
	})
	#Wire(
		path     = "/" <> service <> "/" <> method.name,
		input    = formats.format_of(registry, about.input, method.input),
		output   = formats.format_of(registry, about.output, method.output),
		refusals = refusals,
	)
}

// status_for returns an error of the procedure as the end of a call.
status_for = (wire : #Wire, rpc.#Failed(error, status, message)) -> statuses.#Status {
	name = error |> (name : String) { #Some(name) } & (_) { json.get(error, "$type") |> (#Some(name : String)) { #Some(name) } & (_) { #None() } }
	details = arrays.find(wire.refusals, (refusal : #Refusal) -> Bool { not(refusal.is_case) || name == #Some(refusal.name) })
		|> (#Some(refusal)) { arrays.of(statuses.#Detail(type = refusal.type, value = or_panic(() { refusal.format.write(error) }))) }
		 & (#None()) { arrays.of() }
	statuses.#Status(code = statuses.code_of(status), message = message, details = details)
}

// failed_for returns the error of the procedure that ended a call, if it was one.
failed_for = (wire : #Wire, status : statuses.#Status) -> Option[rpc.#Failed] {
	arrays.choose(status.details, (detail : statuses.#Detail) -> Option[rpc.#Failed] {
		arrays.find(wire.refusals, (refusal : #Refusal) -> Bool { refusal.type == detail.type })
		|> options.flat_map((refusal : #Refusal) -> Option[rpc.#Failed] {
			catch(() { refusal.format.read(detail.value) })
			|> (#Ok(error)) { #Some(rpc.#Failed(error = as_case(refusal, error), status = refusal.status, message = status.message)) }
			 & (#Error(protobuf.#InvalidEncoding(..))) { #None() }
		})
	})
	|> arrays.first
}

// as_case returns one of several errors as it is written: with its name, or as its name if it has no members.
as_case = (refusal : #Refusal, error : Json) -> Json {
	error
	|> (members : #Map[String, Json] ? refusal.is_case) { @if(maps.is_empty(members), refusal.name, maps.insert(members, "$type", refusal.name)) }
	 & (_) { error }
}
