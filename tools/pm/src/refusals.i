// SPDX-License-Identifier: GPL-3.0-or-later

// Why the package manager refuses to do what it was asked, in a sentence for the person who asked.

(
	(FileError) = std/system/files,
)

(
	#Refused(..),
	refuse,
	or_refuse,
	explained,
)

// A #Refused says why the package manager does not do what it was asked.
#Refused = (message = String)

// refuse raises '#Refused' with the message.
refuse = (message : String) <- (_ : #Fail[#Refused]) -> Never { raise(#Refused(message = message)) }

// or_refuse returns the result of 'body'. A failure of 'body' to use a file is a refusal, which says what failed.
or_refuse = [A, N](body : () <- (..N, #Fail[FileError]) -> A) <- (_ : #Fail[#Refused]) -> A {
	catch(body) |> (#Ok(value)) { value } & (#Error(error)) { refuse(explained(error)) }
}

// explained returns a failure to use a file as a sentence.
explained : (FileError) -> String =
	  (files.#NotFound(path)) { "There is no '" <> path <> "'." }
	& (files.#Denied(path)) { "Access to '" <> path <> "' is denied." }
	& (files.#IoFailed(path, message)) { "Using '" <> path <> "' failed: " <> message }
