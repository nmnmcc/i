// SPDX-License-Identifier: GPL-3.0-or-later

// The source language: an expression is a tree.

(
	#Number(..),
	#Name(..),
	#Binary(..),
	#Let(..),
	#IfZero(..),
	#Print(..),
	Expression,
	#Add(..),
	#Subtract(..),
	#Multiply(..),
	#Divide(..),
	Operator,
)

#Number = (Int)
#Name = (String)
#Binary = (Operator, Expression, Expression)
#Let = (String, Expression, Expression)
#IfZero = (Expression, Expression, Expression)
#Print = (Expression, Expression) // prints the first value and continues with the second
Expression = #Number | #Name | #Binary | #Let | #IfZero | #Print

#Add = ()
#Subtract = ()
#Multiply = ()
#Divide = ()
Operator = #Add | #Subtract | #Multiply | #Divide
