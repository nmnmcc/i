(
	Codec
	size
	one
)

Codec(D, E) = (decode = (String) -> D, encode = (E) -> String)

make = <D, E>(d : (String) -> D, e : (E) -> String) {
	Codec(decode = d, encode = e)
}

id = (x) { x }

size : Codec(Int, Int) = id(
	make((s : String) -> Int { 1 }, (n : Int) -> String { "" }),
)

decode = size.decode

LocalSize = decode

one = size.decode("1")
