// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Procedures as the methods of a service: their definitions, and how their data becomes messages.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	definitions = (#Definitions, #Method, #Service) = std/data/protobuf/definitions,
	std/data/protobuf/derived,
	(#Format, format_of) = std/data/protobuf/formats,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Failed) = std/rpc,
	(#Detail, #Status, code_of, name_of) = std/rpc/grpc/statuses,
)

(
	#Wire(..),
	derived_from,
	wire_of,
	status_for,
	failed_for,
)

// How the calls of a procedure are written: the path of its method, and the formats of its messages.
#Wire = (path = String, input = #Format, output = #Format, refusals = Array[#Refusal])

// An error of a procedure: the name of its case and its status, and the message that carries it. 'is_case' says whether it
// is one of several.
#Refusal = (name = String, status = Int, is_case = Bool, type = String, format = #Format)

// An error before it has a message.
Case = (name = String, status = Int, is_case = Bool, shape = schemas.Shape)

cases_of = (about : #About) -> Array[Case] {
	arrays.flat_map(about.errors, ((status : Int, shape : schemas.Shape)) -> Array[Case] {
		schemas.plain(shape)
		|> (schemas.#Union(cases)) {
			arrays.map(cases, ((name : String, shape : schemas.Shape)) -> Case { (name = name, status = status, is_case = #True(), shape = shape) })
		}
		 & (_) {
			name = schemas.shape_name(shape)
			own = @if(name == "", method_name(about) <> "Error", definitions.pascal_case(name))
			arrays.of((name = own, status = status, is_case = #False(), shape = shape))
		 }
	})
}

method_name = (about : #About) -> String { definitions.pascal_case(about.name) }

// The definitions of a service with these procedures. A message that has no name of its own has that of the method, such
// as 'FindBookRequest'.
derived_from = (service : String, abouts : Array[#About]) -> #Definitions {
	(found, methods) = derived.making(definitions.owner_of(service), (making : derived.#Making) -> Array[#Method] {
		arrays.map(abouts, (about : #About) -> #Method {
			name = method_name(about)
			input = derived.message_of(making, about.input, name <> "Request")
			output = derived.message_of(making, about.output, name <> "Response")
			errors = arrays.map(cases_of(about), (case : Case) -> String {
				_ = derived.message_of(making, case.shape, case.name)
				case.name <> " (" <> name_of(code_of(case.status)) <> ")"
			})
			listed = @if(arrays.is_empty(errors), "", "Errors: " <> strings.join(errors, ", ") <> ".")
			#Method(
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
	services = maps.from_array(arrays.of((service, #Service(name = service, comment = "", order = 0, methods = methods))))
	#Definitions(..found, services = services)
}

// How a procedure is called that is a method of a service. If its definition is not what the procedure needs, the program
// stops.
wire_of = (known : #Definitions, service : String, about : #About) -> #Wire {
	wrong = (message : String) -> Never { panic("grpc: " <> message) }
	found = maps.get(known.services, service)
		|> (#Some(found)) { found }
		 & (#None()) { wrong("the definitions have no service '" <> service <> "'.") }
	method = arrays.find(found.methods, (method : #Method) -> Bool { definitions.is_same(method.name, about.name) })
		|> (#Some(method)) { method }
		 & (#None()) { wrong("the service '" <> service <> "' has no method for '" <> about.name <> "'.") }
	@if(method.sends_several, wrong("the method '" <> method.name <> "' takes several messages, which no procedure does."), ())
	@if(
		method.answers_several == { about.kind == "subscription" },
		(),
		wrong("'" <> about.name <> "' is a " <> about.kind <> ", which does not fit how many messages '" <> method.name <> "' answers with."),
	)
	package = definitions.package_of(known, service)
	refusals = arrays.choose(cases_of(about), (case : Case) -> Option[#Refusal] {
		whole = definitions.within(package, case.name)
		// Definitions of others do not say what is raised. Then an error is only its code.
		@if(
			maps.contains_key(known.messages, whole),
			#Some(#Refusal(name = case.name, status = case.status, is_case = case.is_case, type = whole, format = format_of(known, case.shape, whole))),
			#None(),
		)
	})
	#Wire(
		path     = "/" <> service <> "/" <> method.name,
		input    = format_of(known, about.input, method.input),
		output   = format_of(known, about.output, method.output),
		refusals = refusals,
	)
}

// An error of the procedure as the end of a call.
status_for = (wire : #Wire, #Failed(error, status, message)) -> #Status {
	name = error |> (name : String) { #Some(name) } & (_) { json.get(error, "$type") |> (#Some(name : String)) { #Some(name) } & (_) { #None() } }
	details = arrays.find(wire.refusals, (refusal : #Refusal) -> Bool { not(refusal.is_case) || name == #Some(refusal.name) })
		|> (#Some(refusal)) { arrays.of(#Detail(type = refusal.type, value = or_panic(() { refusal.format.write(error) }))) }
		 & (#None()) { arrays.of() }
	#Status(code = code_of(status), message = message, details = details)
}

// The error of the procedure that ended a call, if it was one.
failed_for = (wire : #Wire, status : #Status) -> Option[#Failed] {
	arrays.choose(status.details, (detail : #Detail) -> Option[#Failed] {
		arrays.find(wire.refusals, (refusal : #Refusal) -> Bool { refusal.type == detail.type })
		|> options.flat_map((refusal : #Refusal) -> Option[#Failed] {
			catch(() { refusal.format.read(detail.value) })
			|> (#Ok(error)) { #Some(#Failed(error = as_case(refusal, error), status = refusal.status, message = status.message)) }
			 & (#Error(_)) { #None() }
		})
	})
	|> arrays.first
}

// One of several errors is written with its name, or as its name if it has no members.
as_case = (refusal : #Refusal, error : Json) -> Json {
	error
	|> (members : #Map[String, Json] ? refusal.is_case) { @if(maps.is_empty(members), refusal.name, maps.insert(members, "$type", refusal.name)) }
	 & (_) { error }
}
