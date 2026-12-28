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
#Binary = (operator = Operator, first = Expression, second = Expression)
#Let = (name = String, value = Expression, body = Expression)
#IfZero = (condition = Expression, zero = Expression, other = Expression)

// #Print writes the value of 'value', and has the value of 'rest'.
#Print = (value = Expression, rest = Expression)

// Expression is an expression of the language: a number, a name, an operation on two expressions, a 'let' that gives a
// value a name in 'body', a choice by whether 'condition' is 0, or a print.
Expression = #Number | #Name | #Binary | #Let | #IfZero | #Print

#Add = ()
#Subtract = ()
#Multiply = ()
#Divide = ()

// Operator is an operation of arithmetic on two numbers.
Operator = #Add | #Subtract | #Multiply | #Divide
