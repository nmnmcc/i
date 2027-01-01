// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The predefined names of Section 4.15.

#True = ()
#False = ()
Bool = #True | #False
#Syntax = (String, String, Array[#Syntax])
#Foreign = ()

#Compiler = (
	parse   = (text : String, line : Int, column : Int) -> #Syntax,
	at      = (syntax : #Syntax, line : Int, column : Int) -> #Syntax,
	compile = (language : String, options : String, text : String) -> #Syntax,
)

#Fail = [E](raise = (E) -> Never)

--- c pure
panic : (String) -> Never = i_p_panic
