// SPDX-License-Identifier: GPL-3.0-or-later

// Why the package manager refuses to do what it was asked, in a sentence for the person who asked.

(
	(catch, raise) = std/failures,
	(#Error, #Ok) = std/results,
	(#Denied, #IoFailed, #NotFound, FileError) = std/system/files,
)

(
	#Refused(..),
	refuse,
	of_files,
	explained,
)

#Refused = (message = String)

refuse = (message : String) <- (_ : #Fail[#Refused]) -> Never { raise(#Refused(message = message)) }

// The result of 'body', whose failures to use files are refusals.
of_files = [A, N](body : () <- (..N, #Fail[FileError]) -> A) <- (_ : #Fail[#Refused]) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(error)) { refuse(explained(error)) }
}

// A failure to use a file, in a sentence.
explained = (error : FileError) -> String {
	error
	|> (#NotFound(path)) { "There is no " <> path <> "." }
	 & (#Denied(path)) { "Access to " <> path <> " is denied." }
	 & (#IoFailed(path, message)) { path <> ": " <> message }
}
