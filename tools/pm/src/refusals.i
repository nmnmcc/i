// SPDX-License-Identifier: GPL-3.0-or-later

// Why the package manager refuses to do what it was asked, in a sentence for the person who asked.

(
	(show) = std/core,
	(catch, raise) = std/failures,
	(#Error, #Ok) = std/results,
	(FileError) = std/system/files,
)

(
	#Refused(..),
	refuse,
	of_files,
)

#Refused = (message = String)

refuse = (message : String) <- (_ : #Fail[#Refused]) -> Never { raise(#Refused(message = message)) }

// The result of 'body', whose failures to use files are refusals.
of_files = [A, N](body : () <- (..N, #Fail[FileError]) -> A) <- (_ : #Fail[#Refused]) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(error)) { refuse(show(error)) }
}
